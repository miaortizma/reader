import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reader/core/auth/colab_auth_service.dart';
import 'package:reader/core/colab/colab_models.dart';
import 'package:reader/core/colab/file_client.dart';
import 'package:reader/core/colab/mcp_client.dart';
import 'package:reader/core/colab/runtime_manager.dart';

class _FakeAuthProvider implements AuthTokenProvider {
  @override
  Future<String> getValidAccessToken() async => 'fake-access-token';

  @override
  Future<Map<String, String>> getAuthHeaders() async => {
    'Authorization': 'Bearer fake-access-token',
    'x-goog-user-project': 'test-quota-project',
  };
}

void main() {
  group('ColabMcpClient', () {
    test('parses SSE stream responses and extracts marked JSON', () async {
      final mockHttp = MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer fake-access-token');
        expect(request.headers['x-goog-user-project'], 'test-quota-project');
        expect(request.headers['accept'], contains('text/event-stream'));

        const sseBody = '''
event: message
data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}

event: message
data: {"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"{\\"session\\":\\"runtimes/r1/sessions/s1\\",\\"stdout\\":\\"Installing torch...\\\\n<<<READER_JSON_START>>>{\\\\\\"ok\\\\\\":true,\\\\\\"batches\\\\\\":3}<<<READER_JSON_END>>>\\\\n\\"}"}]}}
''';
        return http.Response(
          sseBody,
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      });

      final client = ColabMcpClient(
        authProvider: _FakeAuthProvider(),
        httpClient: mockHttp,
      );

      final result = await client.executeCode(
        session: 'runtimes/r1/sessions/s1',
        code: 'print("hello")',
        executionId: 'exec-123',
      );

      final extracted = result.extractMarkedJson();
      expect(extracted, isNotNull);
      expect(extracted!['ok'], isTrue);
      expect(extracted['batches'], 3);
    });

    test('reattaches on DEADLINE_EXCEEDED using identical executionId', () async {
      final seenExecIds = <String>[];
      var callCount = 0;

      final mockHttp = MockClient((request) async {
        callCount++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final args =
            (body['params'] as Map<String, dynamic>)['arguments']
                as Map<String, dynamic>;
        seenExecIds.add(args['executionId'] as String);

        if (callCount == 1) {
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'result': {
                'isError': true,
                'content': [
                  {'type': 'text', 'text': 'DEADLINE_EXCEEDED: still running'},
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 2,
            'result': {
              'content': [
                {
                  'type': 'text',
                  'text': jsonEncode({
                    'session': 'runtimes/r1/sessions/s1',
                    'executionId': args['executionId'],
                    'stdout': 'done',
                  }),
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final client = ColabMcpClient(
        authProvider: _FakeAuthProvider(),
        httpClient: mockHttp,
      );

      final res = await client.executeCode(
        session: 'runtimes/r1/sessions/s1',
        code: 'long_task()',
        executionId: 'exec-fixed-uuid',
      );

      expect(callCount, 2);
      expect(seenExecIds, ['exec-fixed-uuid', 'exec-fixed-uuid']);
      expect(res.stdout, 'done');
    });

    test('reattaches on transient SocketException/ClientException using identical executionId', () async {
      final seenExecIds = <String>[];
      var callCount = 0;

      final mockHttp = MockClient((request) async {
        callCount++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final args =
            (body['params'] as Map<String, dynamic>)['arguments']
                as Map<String, dynamic>;
        seenExecIds.add(args['executionId'] as String);

        if (callCount == 1) {
          throw http.ClientException(
            'Software caused connection abort',
            request.url,
          );
        }

        return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 2,
            'result': {
              'content': [
                {
                  'type': 'text',
                  'text': jsonEncode({
                    'session': 'runtimes/r1/sessions/s1',
                    'executionId': args['executionId'],
                    'stdout': 'recovered-after-abort',
                  }),
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final client = ColabMcpClient(
        authProvider: _FakeAuthProvider(),
        httpClient: mockHttp,
      );

      final res = await client.callToolReattaching(
        'execute_code',
        {
          'session': 'runtimes/r1/sessions/s1',
          'code': 'long_task()',
          'executionId': 'exec-abort-uuid',
        },
        initialBackoff: const Duration(milliseconds: 10),
      );

      expect(callCount, 2);
      expect(seenExecIds, ['exec-abort-uuid', 'exec-abort-uuid']);
      expect(res['stdout'], 'recovered-after-abort');
    });

    test('reattaches on TimeoutException (half-open socket) using identical executionId', () async {
      final seenExecIds = <String>[];
      var callCount = 0;

      final mockHttp = MockClient((request) async {
        callCount++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final args =
            (body['params'] as Map<String, dynamic>)['arguments']
                as Map<String, dynamic>;
        seenExecIds.add(args['executionId'] as String);

        if (callCount == 1) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }

        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 2,
              'result': {
                'content': [
                  {
                    'type': 'text',
                    'text': jsonEncode({
                      'session': 'runtimes/r1/sessions/s1',
                      'executionId': args['executionId'],
                      'stdout': 'Capítulo con acentos: síntesis',
                    }),
                  },
                ],
              },
            }),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final client = ColabMcpClient(
        authProvider: _FakeAuthProvider(),
        httpClient: mockHttp,
      );

      final res = await client.callToolReattaching(
        'execute_code',
        {
          'session': 'runtimes/r1/sessions/s1',
          'code': 'long_task()',
          'executionId': 'exec-timeout-uuid',
        },
        initialBackoff: const Duration(milliseconds: 10),
        requestTimeout: const Duration(milliseconds: 40),
      );

      expect(callCount, 2);
      expect(seenExecIds, ['exec-timeout-uuid', 'exec-timeout-uuid']);
      expect(res['stdout'], 'Capítulo con acentos: síntesis');
    });

    test('formats live ExecuteCodeResult Error (name, value, traceback)', () {
      final res = ExecuteCodeResult.fromJson({
        'session': 'runtimes/r1/sessions/s1',
        'executionError': {
          'name': 'ModuleNotFoundError',
          'value': "No module named 'qwen_tts'",
          'traceback': [
            'Traceback (most recent call last):',
            "ModuleNotFoundError: No module named 'qwen_tts'",
          ],
        },
      });
      expect(res.hasError, isTrue);
      expect(res.errorMessage, contains('ModuleNotFoundError'));
      expect(res.errorMessage, contains("No module named 'qwen_tts'"));
    });
  });

  group('ColabFileClient', () {
    test('uploads binary in chunks (1, 2, -1) and creates parent dirs', () async {
      final tmpDir = await Directory.systemTemp.createTemp('reader_file_test_');
      addTearDown(() => tmpDir.delete(recursive: true));

      final localFile = File('${tmpDir.path}/sample.pdf');
      // 25 bytes with chunkSizeBytes = 10 -> 3 chunks: 1, 2, -1
      await localFile.writeAsBytes(List<int>.generate(25, (i) => i));

      final putPaths = <String>[];
      final chunkNumbers = <int?>[];

      final mockHttp = MockClient((request) async {
        expect(request.headers['x-colab-runtime-proxy-token'], 'tok-1');
        putPaths.add(request.url.path);
        final decoded = jsonDecode(request.body) as Map<String, dynamic>;
        if (decoded['type'] == 'file') {
          chunkNumbers.add(decoded['chunk'] as int?);
        }
        return http.Response('{}', 201);
      });

      final client = ColabFileClient(
        initialConnectionInfo: ConnectionInfo(
          url: 'https://proxy.example.com',
          token: 'tok-1',
          expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
        ),
        onRefreshConnectionInfo: () async => throw StateError('unexpected'),
        httpClient: mockHttp,
        chunkSizeBytes: 10,
      );

      await client.uploadBinaryFile('/content/reader/jobs/j1/book.pdf', localFile);

      expect(putPaths, [
        '/api/contents/content/reader',
        '/api/contents/content/reader/jobs',
        '/api/contents/content/reader/jobs/j1',
        '/api/contents/content/reader/jobs/j1/book.pdf',
        '/api/contents/content/reader/jobs/j1/book.pdf',
        '/api/contents/content/reader/jobs/j1/book.pdf',
      ]);
      expect(chunkNumbers, [1, 2, -1]);
    });

    test('refreshes ConnectionInfo once on HTTP 404 then succeeds', () async {
      final tmpDir = await Directory.systemTemp.createTemp('reader_dl_test_');
      addTearDown(() => tmpDir.delete(recursive: true));

      var refreshCount = 0;
      final mockHttp = MockClient((request) async {
        final token = request.headers['x-colab-runtime-proxy-token'];
        if (token == 'expired-tok') {
          return http.Response('Not Found', 404);
        }
        return http.Response.bytes([1, 2, 3, 4], 200);
      });

      final client = ColabFileClient(
        initialConnectionInfo: ConnectionInfo(
          url: 'https://proxy.example.com',
          token: 'expired-tok',
          expireTime: DateTime.now().toUtc().add(const Duration(minutes: 30)),
        ),
        onRefreshConnectionInfo: () async {
          refreshCount++;
          return ConnectionInfo(
            url: 'https://proxy.example.com',
            token: 'fresh-tok',
            expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
          );
        },
        httpClient: mockHttp,
      );

      final dest = File('${tmpDir.path}/batch_0000.ogg');
      await client.downloadBinaryFile('content/reader/jobs/j1/audio/batch_0000.ogg', dest);

      expect(refreshCount, 1);
      expect(await dest.readAsBytes(), [1, 2, 3, 4]);
    });

    test('throws RemoteFileNotFoundException on persistent 404 (no infinite loop)', () async {
      final tmpDir = await Directory.systemTemp.createTemp('reader_404_test_');
      addTearDown(() => tmpDir.delete(recursive: true));

      var refreshCount = 0;
      final mockHttp = MockClient((_) async => http.Response('missing', 404));

      final client = ColabFileClient(
        initialConnectionInfo: ConnectionInfo(
          url: 'https://proxy.example.com',
          token: 'tok-1',
          expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
        ),
        onRefreshConnectionInfo: () async {
          refreshCount++;
          return ConnectionInfo(
            url: 'https://proxy.example.com',
            token: 'tok-2',
            expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
          );
        },
        httpClient: mockHttp,
      );

      final dest = File('${tmpDir.path}/missing.ogg');
      await expectLater(
        () => client.downloadBinaryFile('content/reader/missing.ogg', dest),
        throwsA(isA<RemoteFileNotFoundException>()),
      );
      expect(refreshCount, 1);
    });

    test('retries downloadBinaryFile on transient ClientException (connection closed)', () async {
      final tmpDir = await Directory.systemTemp.createTemp('reader_dl_retry_');
      addTearDown(() => tmpDir.delete(recursive: true));

      var attempts = 0;
      final mockHttp = MockClient((request) async {
        attempts++;
        if (attempts == 1) {
          throw http.ClientException(
            'Connection closed while receiving data',
            request.url,
          );
        }
        return http.Response.bytes([9, 8, 7, 6], 200);
      });

      final client = ColabFileClient(
        initialConnectionInfo: ConnectionInfo(
          url: 'https://proxy.example.com',
          token: 'tok-1',
          expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
        ),
        onRefreshConnectionInfo: () async => throw StateError('unexpected'),
        httpClient: mockHttp,
        retryDelay: const Duration(milliseconds: 5),
      );

      final dest = File('${tmpDir.path}/batch_0001.ogg');
      await client.downloadBinaryFile('content/reader/jobs/j1/audio/batch_0001.ogg', dest);

      expect(attempts, 2);
      expect(await dest.readAsBytes(), [9, 8, 7, 6]);
    });
  });

  group('ColabRuntimeManager', () {
    test('never reuses or deletes foreign runtimes and falls back L4 -> T4 on capacity error', () async {
      final deletedNames = <String>[];
      final createdAccelerators = <String>[];

      final mockHttp = MockClient((request) async {
        final rpc = jsonDecode(request.body) as Map<String, dynamic>;
        final params = rpc['params'] as Map<String, dynamic>;
        final tool = params['name'] as String;
        final args = params['arguments'] as Map<String, dynamic>;

        Map<String, dynamic> payload;
        switch (tool) {
          case 'list_runtimes':
            payload = {
              'runtimes': [
                {
                  'name': 'runtimes/foreign-user-notebook',
                  'runtimeSpec': {
                    'variant': 'VARIANT_GPU',
                    'accelerator': 'T4',
                    'shape': 'SHAPE_STANDARD',
                  },
                },
              ],
            };
          case 'list_runtime_specs':
            // Exact live schema returned by colaboratory.googleapis.com/mcp:
            // each RuntimeSpec wraps the Key under `"key"`, not `"runtimeSpec"`.
            payload = {
              'runtimeSpecs': [
                {
                  'eligible': true,
                  'key': {
                    'variant': 'VARIANT_GPU',
                    'accelerator': 'L4',
                    'shape': 'SHAPE_STANDARD',
                  },
                },
                {
                  'eligible': true,
                  'key': {
                    'variant': 'VARIANT_GPU',
                    'accelerator': 'T4',
                    'shape': 'SHAPE_STANDARD',
                  },
                },
              ],
            };
          case 'create_runtime':
            final spec =
                (args['runtime'] as Map<String, dynamic>)['runtimeSpec']
                    as Map<String, dynamic>;
            final accel = spec['accelerator'] as String;
            createdAccelerators.add(accel);
            if (accel == 'L4') {
              return http.Response(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': rpc['id'],
                  'result': {
                    'isError': true,
                    'content': [
                      {'type': 'text', 'text': 'FAILED_PRECONDITION: No L4 capacity'},
                    ],
                  },
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            payload = {
              'name': 'runtimes/reader-owned-t4',
              'runtimeSpec': spec,
              'connectionInfo': {
                'url': 'https://t4.proxy',
                'token': 't4-tok',
              },
            };
          case 'delete_runtime':
            deletedNames.add(args['name'] as String);
            payload = {};
          default:
            payload = {};
        }

        return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': rpc['id'],
            'result': {
              'content': [
                {'type': 'text', 'text': jsonEncode(payload)},
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final mcp = ColabMcpClient(
        authProvider: _FakeAuthProvider(),
        httpClient: mockHttp,
      );
      final ownedStore = InMemoryOwnedRuntimeStore();
      final mgr = ColabRuntimeManager(mcpClient: mcp, ownedStore: ownedStore);

      // Should NOT reuse `runtimes/foreign-user-notebook`, should try L4 then fall back to T4.
      final rt = await mgr.acquireGpuRuntime();
      expect(rt.name, 'runtimes/reader-owned-t4');
      expect(createdAccelerators, ['L4', 'T4']);

      // Trying to delete foreign runtime MUST be blocked.
      final deletedForeign = await mgr.releaseOwnedRuntime(
        'runtimes/foreign-user-notebook',
      );
      expect(deletedForeign, isFalse);
      expect(deletedNames, isEmpty);

      // Deleting owned runtime succeeds.
      final deletedOwned = await mgr.releaseOwnedRuntime(
        'runtimes/reader-owned-t4',
      );
      expect(deletedOwned, isTrue);
      expect(deletedNames, ['runtimes/reader-owned-t4']);
    });

    test('treats Proto3 omitted eligible field in list_runtime_specs as false', () {
      final l4Ineligible = RuntimeSpec.fromJson({
        'key': {
          'variant': 'VARIANT_GPU',
          'accelerator': 'L4',
          'shape': 'SHAPE_STANDARD',
        },
      });
      final t4Eligible = RuntimeSpec.fromJson({
        'eligible': true,
        'key': {
          'variant': 'VARIANT_GPU',
          'accelerator': 'T4',
          'shape': 'SHAPE_STANDARD',
        },
      });

      expect(l4Ineligible.eligible, isFalse);
      expect(t4Eligible.eligible, isTrue);

      final selected = ColabRuntimeManager.selectOrderedCandidateSpecs([
        l4Ineligible,
        t4Eligible,
      ]);
      expect(selected.map((s) => s.accelerator).toList(), ['T4']);
    });
  });
}
