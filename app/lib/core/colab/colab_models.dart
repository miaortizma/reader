import 'dart:convert';

const String kJsonMarkerStart = '<<<READER_JSON_START>>>';
const String kJsonMarkerEnd = '<<<READER_JSON_END>>>';

class ColabMcpException implements Exception {
  ColabMcpException(
    this.message, {
    this.statusCode,
    this.errorCode,
    this.rawBody,
  });

  final String message;
  final int? statusCode;
  final String? errorCode;
  final String? rawBody;

  /// Per official Colab MCP docs, `DEADLINE_EXCEEDED` and `UNAVAILABLE` mean the
  /// remote work may still be running and the client should reattach using the
  /// identical `requestId` or (`session`, `executionId`).
  bool get isReattachable {
    final text = '${errorCode ?? ''} $message'.toUpperCase();
    return text.contains('DEADLINE_EXCEEDED') || text.contains('UNAVAILABLE');
  }

  bool get isCapacityError {
    final text = '${errorCode ?? ''} $message'.toUpperCase();
    return text.contains('FAILED_PRECONDITION');
  }

  bool get isPermissionError {
    final text = '${errorCode ?? ''} $message'.toUpperCase();
    return statusCode == 403 ||
        text.contains('PERMISSION_DENIED') ||
        text.contains('DOES NOT HAVE PERMISSION');
  }

  bool get isRateLimited {
    final text = '${errorCode ?? ''} $message'.toUpperCase();
    return statusCode == 429 || text.contains('RESOURCE_EXHAUSTED');
  }

  bool get isNotFound {
    final text = '${errorCode ?? ''} $message'.toUpperCase();
    return statusCode == 404 || text.contains('NOT_FOUND');
  }

  @override
  String toString() =>
      'ColabMcpException(status=$statusCode, code=$errorCode, message=$message)';
}

class RemoteFileNotFoundException implements Exception {
  RemoteFileNotFoundException(this.remotePath);
  final String remotePath;

  @override
  String toString() => 'RemoteFileNotFoundException: $remotePath';
}

class ColabSubscription {
  const ColabSubscription({required this.tier, this.raw = const {}});

  final String tier;
  final Map<String, dynamic> raw;

  factory ColabSubscription.fromJson(Map<String, dynamic> json) {
    final tier =
        json['subscriptionTier'] as String? ??
        json['tier'] as String? ??
        'SUBSCRIPTION_TIER_UNSPECIFIED';
    return ColabSubscription(tier: tier, raw: json);
  }

  String get displayName {
    if (tier.contains('PRO_PLUS')) return 'Colab Pro+';
    if (tier.contains('PRO')) return 'Colab Pro';
    if (tier.contains('FREE')) return 'Colab Free';
    return tier;
  }
}

class RuntimeSpec {
  const RuntimeSpec({
    required this.variant,
    required this.accelerator,
    required this.shape,
    this.eligible = true,
  });

  final String variant;
  final String accelerator;
  final String shape;
  final bool eligible;

  bool get isGpu => variant.toUpperCase().contains('GPU');

  Map<String, dynamic> toRequestJson() => {
    'variant': variant,
    'accelerator': accelerator,
    'shape': shape,
  };

  factory RuntimeSpec.fromJson(Map<String, dynamic> json) {
    // `list_runtime_specs` wraps the Key object under `"key"` (Proto3 omits
    // `"eligible": false`), whereas `get_runtime`/`list_runtimes` embed `"runtimeSpec"`.
    final isSpecEntry = json['key'] is Map<String, dynamic>;
    final spec = isSpecEntry
        ? json['key'] as Map<String, dynamic>
        : (json['runtimeSpec'] is Map<String, dynamic>
              ? json['runtimeSpec'] as Map<String, dynamic>
              : json);
    return RuntimeSpec(
      variant: spec['variant'] as String? ?? 'VARIANT_UNSPECIFIED',
      accelerator: spec['accelerator'] as String? ?? 'NONE',
      shape: spec['shape'] as String? ?? 'SHAPE_STANDARD',
      eligible: isSpecEntry
          ? (json['eligible'] as bool? ?? false)
          : (json['eligible'] as bool? ?? true),
    );
  }

  String get label => '$accelerator ($shape)';
}

class ConnectionInfo {
  const ConnectionInfo({
    required this.url,
    required this.token,
    this.expireTime,
  });

  final String url;
  final String token;
  final DateTime? expireTime;

  /// Returns true if the ~1h proxy token is already expired or will expire in < 5 minutes.
  bool get isExpiringSoon {
    if (expireTime == null) return false;
    return DateTime.now().toUtc().isAfter(
      expireTime!.toUtc().subtract(const Duration(minutes: 5)),
    );
  }

  String get normalizedBaseUrl =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  factory ConnectionInfo.fromJson(Map<String, dynamic> json) {
    return ConnectionInfo(
      url: json['url'] as String? ?? '',
      token: json['token'] as String? ?? '',
      expireTime: json['expireTime'] != null
          ? DateTime.tryParse(json['expireTime'] as String)
          : null,
    );
  }
}

class ColabRuntime {
  const ColabRuntime({
    required this.name,
    this.runtimeSpec,
    this.connectionInfo,
    this.state,
  });

  final String name;
  final RuntimeSpec? runtimeSpec;
  final ConnectionInfo? connectionInfo;
  final String? state;

  factory ColabRuntime.fromJson(Map<String, dynamic> json) {
    return ColabRuntime(
      name: json['name'] as String? ?? '',
      runtimeSpec: json['runtimeSpec'] is Map<String, dynamic>
          ? RuntimeSpec.fromJson(json['runtimeSpec'] as Map<String, dynamic>)
          : null,
      connectionInfo: json['connectionInfo'] is Map<String, dynamic>
          ? ConnectionInfo.fromJson(
              json['connectionInfo'] as Map<String, dynamic>,
            )
          : null,
      state: json['state'] as String?,
    );
  }
}

class ExecuteCodeResult {
  const ExecuteCodeResult({
    this.session,
    this.executionId,
    this.executionCount,
    this.stdout = '',
    this.stderr = '',
    this.result = '',
    this.executionError,
    this.outputTruncated = false,
  });

  final String? session;
  final String? executionId;
  final int? executionCount;
  final String stdout;
  final String stderr;
  final String result;
  final Map<String, dynamic>? executionError;
  final bool outputTruncated;

  bool get hasError => executionError != null && executionError!.isNotEmpty;

  String? get errorMessage {
    if (!hasError) return null;
    final err = executionError!;
    final name = err['name'] ?? err['ename'] ?? err['code'] ?? 'Error';
    final value = err['value'] ?? err['evalue'] ?? err['message'] ?? '';
    final tb = err['traceback'];
    final lastFrame = (tb is List && tb.isNotEmpty) ? '\n${tb.last}' : '';
    return '$name: $value$lastFrame'.trim();
  }

  /// Extracts a structured JSON payload wrapped between [kJsonMarkerStart] and
  /// [kJsonMarkerEnd] inside stdout, safely ignoring pip/PyTorch/HF progress logs.
  Map<String, dynamic>? extractMarkedJson() {
    final startIdx = stdout.lastIndexOf(kJsonMarkerStart);
    if (startIdx == -1) return null;
    final afterStart = startIdx + kJsonMarkerStart.length;
    final endIdx = stdout.indexOf(kJsonMarkerEnd, afterStart);
    if (endIdx == -1) return null;
    final payload = stdout.substring(afterStart, endIdx).trim();
    if (payload.isEmpty) return null;
    final decoded = jsonDecode(payload);
    if (decoded is Map<String, dynamic>) return decoded;
    return null;
  }

  factory ExecuteCodeResult.fromJson(Map<String, dynamic> json) {
    return ExecuteCodeResult(
      session: json['session'] as String?,
      executionId: json['executionId'] as String?,
      executionCount: json['executionCount'] as int?,
      stdout: json['stdout'] as String? ?? '',
      stderr: json['stderr'] as String? ?? '',
      result: json['result'] as String? ?? '',
      executionError: json['executionError'] is Map<String, dynamic>
          ? json['executionError'] as Map<String, dynamic>
          : null,
      outputTruncated: json['outputTruncated'] as bool? ?? false,
    );
  }
}
