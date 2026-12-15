import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../auth/colab_auth_service.dart';
import 'colab_models.dart';

/// Streamable HTTP JSON-RPC 2.0 + SSE client for Google Colab's hosted MCP endpoint:
/// `https://colaboratory.googleapis.com/mcp`.
class ColabMcpClient {
  ColabMcpClient({
    required this._authProvider,
    http.Client? httpClient,
    Uri? endpoint,
    Uuid? uuid,
  }) : _ownsHttpClient = httpClient == null,
       _httpClient = httpClient ?? http.Client(),
       _endpoint = endpoint ?? Uri.parse(defaultEndpoint),
       _uuid = uuid ?? const Uuid();

  static const String defaultEndpoint = 'https://colaboratory.googleapis.com/mcp';

  final AuthTokenProvider _authProvider;
  final bool _ownsHttpClient;
  http.Client _httpClient;
  final Uri _endpoint;
  final Uuid _uuid;
  int _nextRpcId = 1;

  static bool _isTransientNetworkError(Object error) {
    return error is http.ClientException ||
        error is SocketException ||
        error is HandshakeException ||
        error is HttpException ||
        error is TimeoutException;
  }

  void _resetHttpClient() {
    if (!_ownsHttpClient) return;
    try {
      _httpClient.close();
    } catch (_) {}
    _httpClient = http.Client();
  }

  /// Lists all tools exposed by the Colab MCP endpoint (does not require auth).
  Future<List<Map<String, dynamic>>> listTools() async {
    final rpc = await _sendRpc(
      method: 'tools/list',
      params: const {},
      requireAuth: false,
    );
    final result = rpc['result'] as Map<String, dynamic>? ?? const {};
    final tools = result['tools'] as List<dynamic>? ?? const [];
    return tools.whereType<Map<String, dynamic>>().toList();
  }

  Future<ColabSubscription> getSubscription() async {
    final payload = await callTool('get_subscription', const {});
    return ColabSubscription.fromJson(payload);
  }

  Future<List<RuntimeSpec>> listRuntimeSpecs() async {
    final payload = await callTool('list_runtime_specs', const {});
    final list =
        payload['runtimeSpecs'] as List<dynamic>? ??
        payload['specs'] as List<dynamic>? ??
        const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(RuntimeSpec.fromJson)
        .toList();
  }

  Future<List<ColabRuntime>> listRuntimes() async {
    final payload = await callTool('list_runtimes', const {});
    final list = payload['runtimes'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ColabRuntime.fromJson)
        .toList();
  }

  Future<ColabRuntime> getRuntime(String name) async {
    final payload = await callTool('get_runtime', {'name': name});
    return ColabRuntime.fromJson(payload);
  }

  Future<ColabRuntime> createRuntime(
    RuntimeSpec spec, {
    String? requestId,
  }) async {
    final reqId = requestId ?? _uuid.v4();
    final payload = await callToolReattaching('create_runtime', {
      'requestId': reqId,
      'runtime': {'runtimeSpec': spec.toRequestJson()},
    });
    return ColabRuntime.fromJson(payload);
  }

  Future<void> deleteRuntime(String name, {bool allowMissing = true}) async {
    await callTool('delete_runtime', {
      'name': name,
      'allowMissing': allowMissing,
    });
  }

  Future<List<String>> listSessions(String runtimeName) async {
    final payload = await callTool('list_sessions', {'parent': runtimeName});
    final list = payload['sessions'] as List<dynamic>? ?? const [];
    return list
        .map((e) => e is Map<String, dynamic> ? e['name'] as String? : '$e')
        .whereType<String>()
        .toList();
  }

  Future<String> createSession(String runtimeName, String sessionId) async {
    final payload = await callTool('create_session', {
      'parent': runtimeName,
      'sessionId': sessionId,
    });
    return payload['name'] as String? ?? '$runtimeName/sessions/$sessionId';
  }

  Future<void> deleteSession(String sessionName) async {
    await callTool('delete_session', {'name': sessionName});
  }

  /// Executes Python inside a persistent Jupyter kernel session (`runtimes/{id}/sessions/{sid}`).
  /// Automatically attaches an `executionId` and reattaches on `DEADLINE_EXCEEDED` / `UNAVAILABLE`.
  Future<ExecuteCodeResult> executeCode({
    required String session,
    required String code,
    String? executionId,
    int maxReattachAttempts = 20,
  }) async {
    final execId = executionId ?? _uuid.v4();
    final payload = await callToolReattaching(
      'execute_code',
      {
        'session': session,
        'code': code,
        'executionId': execId,
      },
      maxAttempts: maxReattachAttempts,
    );
    return ExecuteCodeResult.fromJson(payload);
  }

  /// Calls an MCP tool and retries with identical arguments when Colab signals
  /// a reattachable state (`DEADLINE_EXCEEDED` / `UNAVAILABLE`), transient rate limit,
  /// or mobile TCP socket abort (e.g. Android `Software caused connection abort`).
  Future<Map<String, dynamic>> callToolReattaching(
    String name,
    Map<String, dynamic> arguments, {
    int maxAttempts = 20,
    Duration initialBackoff = const Duration(seconds: 2),
    Duration requestTimeout = const Duration(seconds: 90),
  }) async {
    var backoff = initialBackoff;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await callTool(
          name,
          arguments,
          retryTransientNetwork: false,
          requestTimeout: requestTimeout,
        );
      } on ColabMcpException catch (e) {
        if (attempt == maxAttempts) rethrow;
        if (e.isReattachable) {
          continue;
        }
        if (e.isRateLimited) {
          await Future<void>.delayed(backoff);
          backoff = _capBackoff(backoff * 2);
          continue;
        }
        rethrow;
      } catch (e) {
        if (attempt == maxAttempts || !_isTransientNetworkError(e)) rethrow;
        _resetHttpClient();
        await Future<void>.delayed(backoff);
        backoff = _capBackoff(backoff * 2);
      }
    }
    throw ColabMcpException('Max reattach attempts reached for $name');
  }

  static Duration _capBackoff(Duration d) =>
      d > const Duration(seconds: 10) ? const Duration(seconds: 10) : d;

  Future<Map<String, dynamic>> callTool(
    String name,
    Map<String, dynamic> arguments, {
    bool retryTransientNetwork = true,
    Duration requestTimeout = const Duration(seconds: 30),
  }) async {
    final rpc = await _sendRpc(
      method: 'tools/call',
      params: {'name': name, 'arguments': arguments},
      requireAuth: true,
      maxNetworkAttempts: retryTransientNetwork ? 3 : 1,
      requestTimeout: requestTimeout,
    );

    if (rpc.containsKey('error') && rpc['error'] != null) {
      final err = rpc['error'];
      if (err is Map<String, dynamic>) {
        throw ColabMcpException(
          err['message'] as String? ?? err.toString(),
          errorCode: err['code']?.toString(),
          rawBody: jsonEncode(rpc),
        );
      }
      throw ColabMcpException(err.toString(), rawBody: jsonEncode(rpc));
    }

    final result = rpc['result'];
    if (result is! Map<String, dynamic>) {
      return const {};
    }

    if (result['isError'] == true) {
      final text = _extractContentText(result);
      throw ColabMcpException(
        text.isNotEmpty ? '[$name] $text' : 'MCP tool $name returned an error',
        errorCode: _extractStatusKeyword(text),
        rawBody: jsonEncode(result),
      );
    }

    if (result['structuredContent'] is Map<String, dynamic>) {
      return result['structuredContent'] as Map<String, dynamic>;
    }

    final text = _extractContentText(result).trim();
    if (text.isEmpty) return const {};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
      return {'value': decoded};
    } catch (_) {
      return {'text': text};
    }
  }

  Future<Map<String, dynamic>> _sendRpc({
    required String method,
    required Map<String, dynamic> params,
    required bool requireAuth,
    int maxNetworkAttempts = 3,
    Duration requestTimeout = const Duration(seconds: 30),
  }) async {
    final rpcId = _nextRpcId++;
    final body = jsonEncode({
      'jsonrpc': '2.0',
      'id': rpcId,
      'method': method,
      'params': params,
    });

    late http.Response response;
    for (var attempt = 1; attempt <= maxNetworkAttempts; attempt++) {
      final headers = <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json, text/event-stream',
      };
      if (requireAuth) {
        headers.addAll(await _authProvider.getAuthHeaders());
      }
      try {
        response = await _httpClient
            .post(
              _endpoint,
              headers: headers,
              body: body,
            )
            .timeout(requestTimeout);
        break;
      } catch (e) {
        if (attempt == maxNetworkAttempts || !_isTransientNetworkError(e)) {
          rethrow;
        }
        _resetHttpClient();
        await Future<void>.delayed(Duration(seconds: attempt * 2));
      }
    }

    final bodyText = utf8.decode(response.bodyBytes, allowMalformed: true);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ColabMcpException(
        'HTTP ${response.statusCode} calling $method: $bodyText',
        statusCode: response.statusCode,
        errorCode: _extractStatusKeyword(bodyText),
        rawBody: bodyText,
      );
    }

    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    if (contentType.startsWith('text/event-stream')) {
      return parseSseResponse(bodyText);
    }

    final decoded = jsonDecode(bodyText);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw ColabMcpException(
      'Unexpected JSON-RPC payload for $method',
      rawBody: bodyText,
    );
  }

  /// Parses Streamable HTTP `text/event-stream` responses by returning the last
  /// SSE `data:` event carrying a JSON-RPC `result` or `error`.
  static Map<String, dynamic> parseSseResponse(String sseBody) {
    Map<String, dynamic>? lastMessage;
    for (final rawLine in const LineSplitter().convert(sseBody)) {
      final line = rawLine.trim();
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data.isEmpty || data == '[DONE]') continue;
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map<String, dynamic> &&
            (decoded.containsKey('result') || decoded.containsKey('error'))) {
          lastMessage = decoded;
        }
      } catch (_) {
        // Ignore partial/non-JSON keep-alive events.
      }
    }
    if (lastMessage == null) {
      throw ColabMcpException(
        'SSE response contained no JSON-RPC result or error event',
        rawBody: sseBody,
      );
    }
    return lastMessage;
  }

  static String _extractContentText(Map<String, dynamic> result) {
    final content = result['content'];
    if (content is! List) return '';
    final buffer = StringBuffer();
    for (final item in content) {
      if (item is Map<String, dynamic> && item['text'] is String) {
        if (buffer.isNotEmpty) buffer.writeln();
        buffer.write(item['text'] as String);
      }
    }
    return buffer.toString();
  }

  static String? _extractStatusKeyword(String text) {
    const keywords = [
      'DEADLINE_EXCEEDED',
      'UNAVAILABLE',
      'FAILED_PRECONDITION',
      'RESOURCE_EXHAUSTED',
      'PERMISSION_DENIED',
      'UNAUTHENTICATED',
      'NOT_FOUND',
    ];
    final upper = text.toUpperCase();
    for (final kw in keywords) {
      if (upper.contains(kw)) return kw;
    }
    return null;
  }
}
