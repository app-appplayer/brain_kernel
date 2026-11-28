import 'dart:io';

import 'package:brain_kernel/brain_kernel.dart';
import 'package:brain_kernel/mcp_host.dart';
import 'package:test/test.dart';

/// A tool result crosses the kernel whole: what a host tool answers —
/// structured content and `_meta` as well as content — reaches an MCP caller,
/// and what an MCP server answers reaches the kernel caller. Over a REAL
/// mcp_server (ServerBootstrap) and mcp_client (McpClientKernelHost) on a
/// local streamable HTTP port.
void main() {
  late ServerBootstrap server;
  late McpClientKernelHost clients;
  late KernelClientConnection conn;

  setUp(() async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();

    server = ServerBootstrap(name: 'fields', version: '1.0.0');
    server.addTool(
      name: 'work_run',
      description: 'answers with structured content',
      inputSchema: const {'type': 'object'},
      handler:
          (args) async => KernelToolResult(
            content: const [KernelTextContent(text: '{"status":"done"}')],
            structuredContent: const {
              'status': 'done',
              'candidates': [
                {'kind': 'measurement', 'value': 21},
              ],
            },
            meta: const {
              'arche.work': {'version': 1},
            },
          ),
    );
    server.addTool(
      name: 'plain',
      description: 'answers with text only',
      inputSchema: const {'type': 'object'},
      handler:
          (args) async =>
              KernelToolResult(content: const [KernelTextContent(text: 'ok')]),
    );
    await server.startStreamableHttp(port: port);

    clients = McpClientKernelHost();
    conn = await clients.connect(
      id: 'fields',
      transport: KernelTransportKind.streamableHttp,
      endpoint: 'http://127.0.0.1:$port/mcp',
    );
  });

  tearDown(() async {
    await conn.close();
    await server.shutdown();
  });

  test(
    'structured content and _meta of a host tool reach the caller',
    () async {
      final r = await conn.callTool('work_run', const {});
      expect(r.isError ?? false, isFalse);
      expect((r.content.single as KernelTextContent).text, '{"status":"done"}');
      expect(r.structuredContent, {
        'status': 'done',
        'candidates': [
          {'kind': 'measurement', 'value': 21},
        ],
      });
      // The tool's own `_meta` keys arrive as it set them; the MCP server adds
      // its own beside them (2026-07-28 result `_meta` serverInfo).
      expect(r.meta, containsPair('arche.work', {'version': 1}));
      expect(r.meta, contains('io.modelcontextprotocol/serverInfo'));
    },
  );

  test('a result without them carries none of its own', () async {
    final r = await conn.callTool('plain', const {});
    expect((r.content.single as KernelTextContent).text, 'ok');
    expect(r.structuredContent, isNull);
    expect(
      r.meta?.keys ?? const <String>[],
      everyElement('io.modelcontextprotocol/serverInfo'),
    );
  });
}
