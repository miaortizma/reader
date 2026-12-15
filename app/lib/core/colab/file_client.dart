import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'colab_models.dart';

typedef ConnectionInfoRefresher = Future<ConnectionInfo> Function();

/// Transfers binary and text files directly to/from a Colab runtime using the official
/// `ConnectionInfo` HTTP endpoints documented by `get_runtime`:
/// - Upload:   `PUT {url}/api/contents/{path}` (with `X-Colab-Runtime-Proxy-Token`)
/// - Download: `GET {url}/files/{path}` (raw bytes, supports `Range`)
///
/// Handles:
/// - `content/` path normalization (absolute path without leading slash)
/// - Level-by-level parent directory creation (`{"type": "directory"}`)
/// - Streaming 6 MB raw chunks (~8 MB Base64, avoiding Android OOM and Colab's 50 MB cap)
/// - Proactive token refresh (< 5 min before expiry) and single retry on HTTP 404
class ColabFileClient {
  ColabFileClient({
    required ConnectionInfo initialConnectionInfo,
    required this._onRefreshConnectionInfo,
    http.Client? httpClient,
    this.chunkSizeBytes = 6 * 1024 * 1024,
    this.retryDelay = const Duration(seconds: 2),
  }) : _connectionInfo = initialConnectionInfo,
       _ownsHttpClient = httpClient == null,
       _httpClient = httpClient ?? http.Client();

  ConnectionInfo _connectionInfo;
  final ConnectionInfoRefresher _onRefreshConnectionInfo;
  final bool _ownsHttpClient;
  http.Client _httpClient;
  final Duration retryDelay;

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

  Future<T> _withNetworkRetry<T>(
    Future<T> Function() action, {
    int maxAttempts = 3,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await action().timeout(timeout);
      } catch (e) {
        if (attempt == maxAttempts || !_isTransientNetworkError(e)) rethrow;
        _resetHttpClient();
        await Future<void>.delayed(retryDelay * attempt);
      }
    }
    throw StateError('Unreachable');
  }

  /// Raw chunk size before Base64 encoding (6 MB raw -> ~8 MB base64, well under 50 MB).
  final int chunkSizeBytes;

  ConnectionInfo get connectionInfo => _connectionInfo;

  /// Normalizes a remote path to Colab's format (absolute path without leading slash,
  /// defaulting under `content/` if no root segment is supplied).
  static String normalizeRemotePath(String path) {
    var cleaned = path.trim();
    while (cleaned.startsWith('/')) {
      cleaned = cleaned.substring(1);
    }
    if (cleaned.isEmpty) {
      throw ArgumentError('Remote path cannot be empty');
    }
    return cleaned;
  }

  Map<String, String> _headers({bool jsonContent = false}) => {
    'X-Colab-Runtime-Proxy-Token': _connectionInfo.token,
    if (jsonContent) 'Content-Type': 'application/json',
  };

  Future<void> _refreshIfExpiringSoon() async {
    if (_connectionInfo.isExpiringSoon) {
      _connectionInfo = await _onRefreshConnectionInfo();
    }
  }

  /// Executes [action], refreshing `ConnectionInfo` proactively if expiring soon,
  /// and retrying at most ONCE on HTTP 404 (since Colab returns 404 for expired tokens).
  Future<T> _withTokenRetry<T>(
    Future<T> Function() action, {
    required bool Function(T result) isTokenOrMissing404,
  }) async {
    await _refreshIfExpiringSoon();
    final first = await _withNetworkRetry(action);
    if (!isTokenOrMissing404(first)) {
      return first;
    }
    _connectionInfo = await _onRefreshConnectionInfo();
    return _withNetworkRetry(action);
  }

  /// Creates parent directories one level at a time using `PUT /api/contents/{dir}`
  /// with `{"type": "directory"}` as required by the Colab Jupyter Contents API.
  Future<void> ensureDirectory(String remoteDirPath) async {
    final normalized = normalizeRemotePath(remoteDirPath);
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return;

    var current = '';
    for (final segment in segments) {
      current = current.isEmpty ? segment : '$current/$segment';
      if (current == 'content') {
        // `/content` always exists on Colab runtimes.
        continue;
      }
      final uri = Uri.parse(
        '${_connectionInfo.normalizedBaseUrl}/api/contents/$current',
      );
      final response = await _withTokenRetry<http.Response>(
        () => _httpClient.put(
          uri,
          headers: _headers(jsonContent: true),
          body: jsonEncode({'type': 'directory'}),
        ),
        isTokenOrMissing404: (r) => r.statusCode == 404,
      );
      if (response.statusCode != 200 &&
          response.statusCode != 201 &&
          response.statusCode != 409) {
        throw ColabMcpException(
          'Failed to create remote directory $current: HTTP ${response.statusCode} ${response.body}',
          statusCode: response.statusCode,
          rawBody: response.body,
        );
      }
    }
  }

  /// Uploads a UTF-8 text file (such as Python worker scripts or JSON manifests).
  Future<void> uploadTextFile(String remotePath, String content) async {
    final normalized = normalizeRemotePath(remotePath);
    await _ensureParentDirectory(normalized);

    final response = await _withTokenRetry<http.Response>(
      () {
        final uri = Uri.parse(
          '${_connectionInfo.normalizedBaseUrl}/api/contents/$normalized',
        );
        return _httpClient.put(
          uri,
          headers: _headers(jsonContent: true),
          body: jsonEncode({
            'type': 'file',
            'format': 'text',
            'content': content,
          }),
        );
      },
      isTokenOrMissing404: (r) => r.statusCode == 404,
    );

    if (response.statusCode != 200 && response.statusCode != 201) {
      throw ColabMcpException(
        'Failed to upload text file $normalized: HTTP ${response.statusCode} ${response.body}',
        statusCode: response.statusCode,
        rawBody: response.body,
      );
    }
  }

  /// Streams a binary file (e.g. PDF) from disk in chunks (`chunkSizeBytes`, default 6 MB)
  /// so memory stays low on Android and each Base64 payload remains safely under 50 MB.
  Future<void> uploadBinaryFile(
    String remotePath,
    File localFile, {
    void Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    final normalized = normalizeRemotePath(remotePath);
    await _ensureParentDirectory(normalized);

    final totalBytes = await localFile.length();
    final raf = await localFile.open(mode: FileMode.read);
    try {
      if (totalBytes <= chunkSizeBytes) {
        final bytes = await raf.read(totalBytes);
        await _putBinaryChunk(normalized, bytes, chunkNumber: null);
        onProgress?.call(totalBytes, totalBytes);
        return;
      }

      var offset = 0;
      var chunkIndex = 1;
      while (offset < totalBytes) {
        final remaining = totalBytes - offset;
        final toRead = remaining < chunkSizeBytes ? remaining : chunkSizeBytes;
        final bytes = await raf.read(toRead);
        offset += bytes.length;
        final isLast = offset >= totalBytes;
        await _putBinaryChunk(
          normalized,
          bytes,
          chunkNumber: isLast ? -1 : chunkIndex,
        );
        onProgress?.call(offset, totalBytes);
        chunkIndex++;
      }
    } finally {
      await raf.close();
    }
  }

  Future<void> _putBinaryChunk(
    String normalizedPath,
    List<int> bytes, {
    required int? chunkNumber,
  }) async {
    final payload = <String, dynamic>{
      'type': 'file',
      'format': 'base64',
      'content': base64Encode(bytes),
      'chunk': ?chunkNumber,
    };
    final encoded = jsonEncode(payload);

    final response = await _withTokenRetry<http.Response>(
      () {
        final uri = Uri.parse(
          '${_connectionInfo.normalizedBaseUrl}/api/contents/$normalizedPath',
        );
        return _httpClient.put(
          uri,
          headers: _headers(jsonContent: true),
          body: encoded,
        );
      },
      isTokenOrMissing404: (r) => r.statusCode == 404,
    );

    if (response.statusCode != 200 && response.statusCode != 201) {
      throw ColabMcpException(
        'Failed to upload binary chunk ($chunkNumber) to $normalizedPath: '
        'HTTP ${response.statusCode} ${response.body}',
        statusCode: response.statusCode,
        rawBody: response.body,
      );
    }
  }

  /// Downloads raw binary bytes via `GET {url}/files/{path}` directly to [destinationFile].
  /// Retries once after refreshing `ConnectionInfo` on HTTP 404; throws
  /// [RemoteFileNotFoundException] if the file is still 404 after refresh.
  Future<File> downloadBinaryFile(
    String remotePath,
    File destinationFile,
  ) async {
    final normalized = normalizeRemotePath(remotePath);
    await destinationFile.parent.create(recursive: true);

    Future<http.StreamedResponse> openStream() {
      final uri = Uri.parse(
        '${_connectionInfo.normalizedBaseUrl}/files/$normalized',
      );
      final req = http.Request('GET', uri)..headers.addAll(_headers());
      return _httpClient.send(req);
    }

    return _withNetworkRetry(() async {
      await _refreshIfExpiringSoon();
      var streamed = await openStream();
      if (streamed.statusCode == 404) {
        await streamed.stream.drain<void>();
        _connectionInfo = await _onRefreshConnectionInfo();
        streamed = await openStream();
      }

      if (streamed.statusCode == 404) {
        await streamed.stream.drain<void>();
        throw RemoteFileNotFoundException(normalized);
      }

      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        final errBody = await streamed.stream.bytesToString();
        throw ColabMcpException(
          'Failed to download $normalized: HTTP ${streamed.statusCode} $errBody',
          statusCode: streamed.statusCode,
          rawBody: errBody,
        );
      }

      final tmpFile = File('${destinationFile.path}.part');
      final sink = tmpFile.openWrite();
      try {
        await streamed.stream.pipe(sink);
      } finally {
        await sink.close();
      }
      return tmpFile.rename(destinationFile.path);
    });
  }

  Future<void> _ensureParentDirectory(String normalizedPath) async {
    final lastSlash = normalizedPath.lastIndexOf('/');
    if (lastSlash <= 0) return;
    final parent = normalizedPath.substring(0, lastSlash);
    await ensureDirectory(parent);
  }
}
