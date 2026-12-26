/// A read that was asked to go to the server gets there.
///
/// A host's shared client answers the read of a subscribed resource from the
/// value the server gave last. A composed view whose document asks to read
/// again went through `mcp.read_resource` and was answered with that kept
/// value: the server was never asked, and a change it had not announced stayed
/// out of reach.
library;

import 'dart:async';

import 'package:brain_kernel/brain_kernel.dart';
import 'package:brain_kernel/mcp_host.dart'
    show FreshResourceReadSource, FreshResourceReader, McpClientKernelHost;
import 'package:mcp_client/mcp_client.dart';
import 'package:test/test.dart';

void main() {
  test('fresh asks the server past the value a shared client keeps', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final client = _KeepingClient();
    await host.adoptClient(id: 'air', client: client);
    final tools = clientTools(host);

    final kept = await tools['mcp.read_resource']!(
        <String, dynamic>{'id': 'air', 'uri': 'data://temp'});
    expect(_text(kept), 'kept');
    expect(client.asked, isEmpty);

    final fresh = await tools['mcp.read_resource']!(
        <String, dynamic>{'id': 'air', 'uri': 'data://temp', 'fresh': true});
    expect(_text(fresh), 'server');
    expect(client.asked, <String>['data://temp']);
  });

  test('fresh on a client that keeps nothing is a plain read', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final client = _PlainClient();
    final connection = await host.adoptClient(id: 'air', client: client);
    expect(connection, isA<FreshResourceReadSource>());

    final read = await clientTools(host)['mcp.read_resource']!(
        <String, dynamic>{'id': 'air', 'uri': 'data://temp', 'fresh': true});
    expect(_text(read), 'server');
    expect(client.asked, <String>['data://temp']);
  });

  test('fresh on a connection without the capability is a plain read',
      () async {
    final tools = clientTools(_BareHost());
    final read = await tools['mcp.read_resource']!(
        <String, dynamic>{'id': 'bare', 'uri': 'data://temp', 'fresh': true});
    expect(_text(read), 'bare');
  });
}

String? _text(Object? result) =>
    (((result! as Map)['contents'] as List).single as Map)['text'] as String?;

ReadResourceResult _result(String uri, String text) => ReadResourceResult(
      contents: <ResourceContentInfo>[
        ResourceContentInfo(uri: uri, text: text, mimeType: 'text/plain'),
      ],
    );

/// A client that asks the server on every read.
class _PlainClient implements Client {
  final List<String> asked = <String>[];

  @override
  bool get isConnected => true;

  @override
  Stream<List<String>> get onResourceSubscriptionsRestored =>
      const Stream<List<String>>.empty();

  @override
  Stream<List<String>> get onResourceSubscriptionsLost =>
      const Stream<List<String>>.empty();

  @override
  Stream<DisconnectReason> get onDisconnect =>
      const Stream<DisconnectReason>.empty();

  @override
  void onNotification(String method, Function(Map<String, dynamic>) handler) {}

  @override
  Future<ReadResourceResult> readResource(
    String uri, {
    Map<String, dynamic>? meta,
    RequestOptions? options,
  }) async {
    asked.add(uri);
    return _result(uri, 'server');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A client that answers a read from the value it keeps, as a host's shared
/// client does for a subscribed resource.
class _KeepingClient extends _PlainClient implements FreshResourceReader {
  @override
  Future<ReadResourceResult> readResource(
    String uri, {
    Map<String, dynamic>? meta,
    RequestOptions? options,
  }) async =>
      _result(uri, 'kept');

  @override
  Future<ReadResourceResult> readResourceFresh(String uri) async {
    asked.add(uri);
    return _result(uri, 'server');
  }
}

class _BareHost implements KernelClientHost {
  final _BareConnection _connection = _BareConnection();

  @override
  Future<KernelClientConnection> connect({
    required String id,
    required KernelTransportKind transport,
    String? endpoint,
    Map<String, dynamic>? options,
  }) async =>
      _connection;

  @override
  Iterable<KernelClientConnection> get connections =>
      <KernelClientConnection>[_connection];

  @override
  Future<void> shutdown() async {}
}

class _BareConnection implements KernelClientConnection {
  @override
  String get id => 'bare';

  @override
  bool get isConnected => true;

  @override
  Future<KernelReadResourceResult> readResource(String uri) async =>
      KernelReadResourceResult(
        contents: <KernelResourceContent>[
          KernelResourceContent(uri: uri, text: 'bare', mimeType: 'text/plain'),
        ],
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
