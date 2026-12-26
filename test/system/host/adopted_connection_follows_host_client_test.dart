/// An adopted connection follows the host onto its new client.
///
/// A host that reconnects a device (an app's background round trip on a phone)
/// gets a NEW client. A composed view watches the device through the kernel's
/// adopted connection; left on the dead client it receives nothing and its
/// subscription is gone, while the host's own screen re-subscribes and keeps
/// streaming — measured 2026-12-15 on a phone: the bundle dashboard froze after
/// leaving and re-entering the app, the device's own app did not.
library;

import 'dart:async';

import 'package:brain_kernel/mcp_host.dart'
    show
        FollowsHostClient,
        McpClientKernelHost,
        ResourceSubscriptionLossSource,
        SharedResourceSubscriptions;
import 'package:mcp_client/mcp_client.dart';
import 'package:test/test.dart';

void main() {
  test('updates and subscriptions continue on the new client', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final oldClient = _FakeClient();
    final conn = await host.adoptClient(id: 'air', client: oldClient);

    final seen = <String>[];
    final sub = conn.resourceUpdates.listen(seen.add);
    await conn.subscribeResource('air://co2');
    await oldClient.fire('air://co2');
    await _settle();
    expect(seen, ['air://co2']);

    // Reconnect: the host hands over its new client under the same id.
    final newClient = _FakeClient();
    final again = await host.adoptClient(id: 'air', client: newClient);
    await _settle();

    expect(
      identical(again, conn),
      isTrue,
      reason: 'the watcher keeps the connection it is listening to',
    );
    expect(newClient.subscribed, [
      'air://co2',
    ], reason: 'the server forgot the subscription with the old link');
    expect(seen, [
      'air://co2',
      'air://co2',
    ], reason: 'one announcement after the move so the watcher re-reads');

    await newClient.fire('air://co2');
    await _settle();
    expect(seen, hasLength(3), reason: 'updates now arrive from the new link');

    await oldClient.fire('air://co2');
    await _settle();
    expect(seen, hasLength(3), reason: 'the old link no longer feeds it');

    await sub.cancel();
  });

  test('releasing after a move releases on the new client', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final conn = await host.adoptClient(id: 'air', client: _FakeClient());
    await conn.subscribeResource('air://co2');
    final newClient = _FakeClient();
    await host.adoptClient(id: 'air', client: newClient);

    await conn.unsubscribeResource('air://co2');

    expect(newClient.unsubscribed, ['air://co2']);
    expect(SharedResourceSubscriptions.countFor(newClient, 'air://co2'), 0);
  });

  test('two consumers move as two counts, one wire subscription', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final conn = await host.adoptClient(id: 'air', client: _FakeClient());
    await conn.subscribeResource('air://co2');
    await conn.subscribeResource('air://co2');
    final newClient = _FakeClient();
    await host.adoptClient(id: 'air', client: newClient);

    expect(newClient.subscribed, ['air://co2']);
    expect(SharedResourceSubscriptions.countFor(newClient, 'air://co2'), 2);

    await conn.unsubscribeResource('air://co2');
    expect(
      newClient.unsubscribed,
      isEmpty,
      reason: 'the other consumer is still watching',
    );
  });

  test('a refused re-subscription is reported and holds no count', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final conn = await host.adoptClient(id: 'air', client: _FakeClient());
    await conn.subscribeResource('air://co2');
    final refusing = _FakeClient(failSubscribe: true);

    final refused = await (conn as FollowsHostClient).followClient(refusing);

    expect(refused, ['air://co2']);
    await conn.unsubscribeResource('air://co2');
    expect(
      refusing.unsubscribed,
      isEmpty,
      reason: 'a consumer without a subscription releases nothing',
    );
  });

  test('a subscription stream the client reopened is announced once per '
      'held resource the server follows again', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final client = _FakeClient();
    final conn = await host.adoptClient(id: 'air', client: client);
    final seen = <String>[];
    final sub = conn.resourceUpdates.listen(seen.add);
    await conn.subscribeResource('air://co2');
    await conn.subscribeResource('air://gone');

    // The server watches only one of them after its restart.
    client.reopened.add(['air://co2']);
    await _settle();

    expect(seen, ['air://co2']);
    expect(client.subscribed, ['air://co2', 'air://gone'],
        reason: 'the client reopened the stream; nothing is subscribed twice');

    // After a move, only the new client's stream is followed.
    final next = _FakeClient();
    await host.adoptClient(id: 'air', client: next);
    await _settle();
    seen.clear();
    client.reopened.add(['air://co2']);
    await _settle();
    expect(seen, isEmpty);

    await sub.cancel();
  });

  test('a held resource is announced lost when its stream ends or the link '
      'drops', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final client = _FakeClient();
    final conn = await host.adoptClient(id: 'air', client: client);
    expect(conn, isA<ResourceSubscriptionLossSource>());
    final lost = <String>[];
    final sub = (conn as ResourceSubscriptionLossSource)
        .resourceSubscriptionsLost
        .listen(lost.add);
    await conn.subscribeResource('air://co2');
    await conn.subscribeResource('air://temp');

    // Only what this connection holds is its to announce.
    client.ended.add(['air://co2', 'air://other']);
    await _settle();
    expect(lost, ['air://co2']);

    lost.clear();
    client.dropped.add(DisconnectReason.serverDisconnected);
    await _settle();
    expect(lost, unorderedEquals(['air://co2', 'air://temp']));

    // After a move, only the new client is followed.
    final next = _FakeClient();
    await host.adoptClient(id: 'air', client: next);
    await _settle();
    lost.clear();
    client.dropped.add(DisconnectReason.serverDisconnected);
    await _settle();
    expect(lost, isEmpty);
    next.ended.add(['air://temp']);
    await _settle();
    expect(lost, ['air://temp']);

    await sub.cancel();
  });

  test('the same client again changes nothing', () async {
    final host = McpClientKernelHost(name: 'host', version: '1');
    final client = _FakeClient();
    final conn = await host.adoptClient(id: 'air', client: client);
    await conn.subscribeResource('air://co2');

    await host.adoptClient(id: 'air', client: client);

    expect(client.subscribed, ['air://co2']);
    expect(SharedResourceSubscriptions.countFor(client, 'air://co2'), 1);
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _FakeClient implements Client {
  _FakeClient({this.failSubscribe = false});

  final bool failSubscribe;
  final List<String> subscribed = <String>[];
  final List<String> unsubscribed = <String>[];
  final Map<String, Function(Map<String, dynamic>)> _handlers = {};

  @override
  bool get isConnected => true;

  final StreamController<List<String>> reopened =
      StreamController<List<String>>.broadcast();

  @override
  Stream<List<String>> get onResourceSubscriptionsRestored => reopened.stream;

  final StreamController<List<String>> ended =
      StreamController<List<String>>.broadcast();

  @override
  Stream<List<String>> get onResourceSubscriptionsLost => ended.stream;

  final StreamController<DisconnectReason> dropped =
      StreamController<DisconnectReason>.broadcast();

  @override
  Stream<DisconnectReason> get onDisconnect => dropped.stream;

  @override
  void onNotification(String method, Function(Map<String, dynamic>) handler) {
    _handlers[method] = handler;
  }

  Future<void> fire(String uri) async {
    final h = _handlers['notifications/resources/updated'];
    if (h != null) await h(<String, dynamic>{'uri': uri});
  }

  @override
  Future<void> subscribeResource(
    String uri, {
    Map<String, dynamic>? meta,
    RequestOptions? options,
  }) async {
    if (failSubscribe) throw StateError('refused');
    subscribed.add(uri);
  }

  @override
  Future<void> unsubscribeResource(
    String uri, {
    Map<String, dynamic>? meta,
    RequestOptions? options,
  }) async => unsubscribed.add(uri);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
