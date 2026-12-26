/// Reference [KernelClientHost] impl on top of `package:mcp_client`.
///
/// Hosts that need outbound MCP calls (workflow `api`-step dispatch,
/// debug probes, cross-server fan-out) wire this through
/// `KernelApp.boot(clientHost: McpClientKernelHost())`. Hosts that
/// never call remote servers leave the parameter null.
library;

import 'dart:async';

import 'package:mcp_client/mcp_client.dart' as cli;

import '../kernel_client_host.dart';
import '../kernel_envelope.dart';
import 'extension_transport_connect.dart';
import 'follows_host_client.dart';
import 'fresh_resource_read.dart';
import 'resource_subscription_loss_source.dart';
import 'shared_notifications.dart';
import 'shared_subscriptions.dart';
import 'tool_list_change_source.dart';

class McpClientKernelHost
    implements KernelClientHost, ExtensionTransportConnect {
  McpClientKernelHost({this.name = 'brain_kernel', this.version = '0.1.0'});

  final String name;
  final String version;

  final Map<String, _McpClientConnection> _connections =
      <String, _McpClientConnection>{};

  @override
  Iterable<KernelClientConnection> get connections =>
      List<KernelClientConnection>.unmodifiable(_connections.values);

  @override
  Future<KernelClientConnection> connect({
    required String id,
    required KernelTransportKind transport,
    String? endpoint,
    Map<String, dynamic>? options,
  }) async {
    final existing = _connections[id];
    if (existing != null && existing.isConnected) return existing;

    final client = cli.Client(
      name: name,
      version: version,
      capabilities: const cli.ClientCapabilities(),
    );

    final cli.ClientTransport wire = await _openTransport(
      transport: transport,
      endpoint: endpoint,
      options: options ?? const <String, dynamic>{},
    );
    // Bounded on purpose. Building a transport does not touch the endpoint —
    // the handshake is the first thing that does — so an unreachable target
    // only shows up here, and a caller that never gets an answer cannot report
    // one. `options.connectTimeoutMs` raises it for a slow target.
    final timeoutMs = (options?['connectTimeoutMs'] as num?)?.toInt() ?? 15000;
    try {
      await client.connect(wire).timeout(Duration(milliseconds: timeoutMs));
    } on TimeoutException {
      client.disconnect();
      throw StateError(
        'connect timed out after ${timeoutMs}ms: $id '
        '(${endpoint ?? transport.name})',
      );
    }

    return _register(_McpClientConnection(id: id, client: client));
  }

  /// Open a connection over a host-supplied **extension transport**
  /// (serial / usb / ble / ws / tcp / custom), built outside the kernel and
  /// injected here. The kernel never depends on the transport's platform
  /// libraries — the host owns that (e.g. mcp_bridge's FFI transports). This
  /// is the injection seam:
  /// the seam lives in the kernel (pure, no FFI), the impl in the host.
  ///
  /// Formalized by the [ExtensionTransportConnect] capability interface so
  /// hosts can probe the seam off the abstract [KernelClientHost].
  @override
  Future<KernelClientConnection> connectWith({
    required String id,
    required cli.ClientTransport transport,
  }) async {
    final existing = _connections[id];
    if (existing != null && existing.isConnected) return existing;

    final client = cli.Client(
      name: name,
      version: version,
      capabilities: const cli.ClientCapabilities(),
    );
    await client.connect(transport);

    return _register(_McpClientConnection(id: id, client: client));
  }

  /// Lists [conn] and takes it off the list when it closes.
  ///
  /// Closing used to leave the entry behind, so [connections] answered "every
  /// connection ever made" rather than "open now". A host counting who still
  /// uses a device read an adopted link that a lending session opened once as
  /// a live consumer for the rest of the run, and never let the device go
  /// (measured 2026-09-17: a removed H723 card kept its serial port).
  KernelClientConnection _register(_McpClientConnection conn) {
    conn._onClosed = () {
      if (identical(_connections[conn.id], conn)) _connections.remove(conn.id);
    };
    _connections[conn.id] = conn;
    return conn;
  }

  @override
  Future<KernelClientConnection> adoptClient({
    required String id,
    required cli.Client client,
  }) async {
    final existing = _connections[id];
    // An adopted id points at the host's CURRENT client. A host that
    // reconnected the device hands the new client over under the same id;
    // moving the existing connection keeps every consumer's stream and
    // subscription, where a fresh entry would leave them on the dead client.
    if (existing != null && !existing.owned) {
      await existing.followClient(client);
      return existing;
    }
    if (existing != null && existing.isConnected) return existing;
    return _register(
      _McpClientConnection(id: id, client: client, owned: false),
    );
  }

  Future<cli.ClientTransport> _openTransport({
    required KernelTransportKind transport,
    String? endpoint,
    required Map<String, dynamic> options,
  }) async {
    switch (transport) {
      case KernelTransportKind.inProcess:
        throw StateError(
          'McpClientKernelHost cannot drive an inProcess transport — '
          'use a real stdio / http / sse target',
        );
      case KernelTransportKind.stdio:
        final command = options['command'] as String?;
        if (command == null) {
          throw ArgumentError('stdio transport requires options.command');
        }
        final args =
            (options['args'] as List?)?.cast<String>() ?? const <String>[];
        // Variables for the program (a server's own settings, a secret the
        // person kept in the vault). Without them a registration that names
        // one starts the program without it, and nothing says so.
        final env = (options['env'] as Map?)?.map(
          (k, v) => MapEntry('$k', '$v'),
        );
        return cli.StdioClientTransport.create(
          command: command,
          arguments: args,
          environment: env,
        );
      case KernelTransportKind.streamableHttp:
        if (endpoint == null) {
          throw ArgumentError('streamableHttp transport requires endpoint');
        }
        return cli.StreamableHttpClientTransport.create(
          baseUrl: endpoint,
          headers: _credentialHeaders(options),
        );
      case KernelTransportKind.sse:
        if (endpoint == null) {
          throw ArgumentError('sse transport requires endpoint');
        }
        return cli.SseClientTransport.create(
          serverUrl: endpoint,
          headers: _credentialHeaders(options),
        );
    }
  }

  /// Credential wiring for network transports. `options.accessToken` rides
  /// the MCP-standard `Authorization: Bearer` header; `options.headers`
  /// passes through verbatim for servers with a bespoke scheme, and an
  /// explicit header wins over the derived one. Dropping the token here was
  /// the marketplace service-connect `-32001 Authentication required`
  /// (same defect/fix shape as appplayer core `transport_factory`).
  Map<String, String>? _credentialHeaders(Map<String, dynamic> options) {
    final accessToken = options['accessToken'] as String?;
    final extra =
        (options['headers'] as Map<dynamic, dynamic>?)?.cast<String, String>();
    final headers = <String, String>{
      if (accessToken != null) 'Authorization': 'Bearer $accessToken',
      ...?extra,
    };
    return headers.isEmpty ? null : headers;
  }

  @override
  Future<void> shutdown() async {
    for (final conn in List<_McpClientConnection>.from(_connections.values)) {
      try {
        await conn.close();
      } catch (_) {
        /* best-effort */
      }
    }
    _connections.clear();
  }
}

class _McpClientConnection
    implements
        KernelClientConnection,
        ToolListChangeSource,
        FollowsHostClient,
        ResourceSubscriptionLossSource,
        FreshResourceReadSource {
  _McpClientConnection({
    required this.id,
    required cli.Client client,
    this.owned = true,
  }) : _client = client {
    _listen();
  }

  void _listen() {
    // Through the fan-out, not `client.onResourceUpdated`: that keeps ONE
    // handler per method, so on a client shared with the device's own screen
    // whichever registered last took the slot and the other stopped receiving
    // updates entirely — with the subscription still live and the socket still
    // up, so nothing anywhere reported a problem.
    _removeListener = SharedClientNotifications.add(
      _client,
      'notifications/resources/updated',
      (params) async {
        final uri = params['uri'];
        if (uri is String && !_updates.isClosed) _updates.add(uri);
      },
    );
    _removeToolsListener = SharedClientNotifications.add(
      _client,
      'notifications/tools/list_changed',
      (_) async {
        if (!_toolsChanged.isClosed) _toolsChanged.add(null);
      },
    );
    // The server's subscription stream ended and the client opened it
    // again: what changed in between was never announced. Every resource
    // held here that the server follows again is announced once, so its
    // watchers read the current value. One the server no longer follows
    // stays lost. A host's shared client announces this itself and leaves
    // this stream empty.
    _restored = _client.onResourceSubscriptionsRestored.listen((back) {
      for (final uri in back) {
        if (_held.containsKey(uri) && !_updates.isClosed) _updates.add(uri);
      }
    });
    // Until then nothing arrives for what is held: say so, once per uri.
    _lostSub = _client.onResourceSubscriptionsLost.listen((uris) {
      for (final uri in uris) {
        if (_held.containsKey(uri) && !_lost.isClosed) _lost.add(uri);
      }
    });
    _downSub = _client.onDisconnect.listen((_) {
      for (final uri in _held.keys.toList()) {
        if (!_lost.isClosed) _lost.add(uri);
      }
    });
  }

  StreamSubscription<List<String>>? _restored;
  StreamSubscription<List<String>>? _lostSub;
  StreamSubscription<cli.DisconnectReason>? _downSub;
  final StreamController<String> _lost = StreamController<String>.broadcast();

  @override
  Stream<String> get resourceSubscriptionsLost => _lost.stream;

  void Function()? _removeToolsListener;

  final StreamController<void> _toolsChanged =
      StreamController<void>.broadcast();

  @override
  Stream<void> get toolsChanged => _toolsChanged.stream;

  void Function()? _removeListener;

  /// Broadcast because several views may watch the same device — a
  /// single-subscription stream would hand the value to whichever listened
  /// first and leave the rest empty.
  final StreamController<String> _updates =
      StreamController<String>.broadcast();

  @override
  final String id;

  /// The client this connection speaks through. Replaced only by
  /// [followClient], and only on an adopted connection.
  cli.Client get client => _client;
  cli.Client _client;

  /// Subscriptions taken out through THIS connection, as consumer counts per
  /// uri. The wire count lives on the client and is shared with the host's own
  /// screens; this is the part that has to move when the client does.
  final Map<String, int> _held = <String, int>{};

  /// False when the client was adopted from the host (see
  /// `ExtensionTransportConnect.adoptClient`). An adopted client is shared —
  /// the host's own screens may be using the same link — so [close] must
  /// deregister without ending it.
  final bool owned;

  @override
  bool get isConnected => client.isConnected;

  @override
  Future<KernelToolResult> callTool(
    String name,
    Map<String, dynamic> args,
  ) async {
    final r = await client.callTool(name, args);
    return _fromCliToolResult(r);
  }

  @override
  Future<KernelReadResourceResult> readResource(String uri) async {
    final r = await client.readResource(uri);
    return _fromCliReadResource(r);
  }

  @override
  Future<KernelReadResourceResult> readResourceFresh(String uri) async {
    final current = client;
    final r = current is FreshResourceReader
        ? await (current as FreshResourceReader).readResourceFresh(uri)
        : await current.readResource(uri);
    return _fromCliReadResource(r);
  }

  @override
  Future<List<KernelToolDescriptor>> listTools() async {
    final tools = await client.listTools();
    return <KernelToolDescriptor>[
      for (final t in tools)
        KernelToolDescriptor(
          name: t.name,
          description: t.description ?? '',
          inputSchema: t.inputSchema,
          destructiveHint: t.annotations?.destructiveHint,
          readOnlyHint: t.annotations?.readOnlyHint,
        ),
    ];
  }

  @override
  Future<List<KernelResourceDescriptor>> listResources() async {
    final resources = await client.listResources();
    return <KernelResourceDescriptor>[
      for (final r in resources)
        KernelResourceDescriptor(
          uri: r.uri,
          name: r.name,
          description: r.description,
          mimeType: r.mimeType,
        ),
    ];
  }

  @override
  Future<void> subscribeResource(String uri) async {
    await SharedResourceSubscriptions.subscribe(_client, uri);
    _held[uri] = (_held[uri] ?? 0) + 1;
  }

  @override
  Future<void> unsubscribeResource(String uri) async {
    final n = _held[uri];
    // A consumer whose subscription was refused on a client move holds none;
    // releasing it must not drop a count another consumer holds.
    if (n == null) return;
    if (n <= 1) {
      _held.remove(uri);
    } else {
      _held[uri] = n - 1;
    }
    await SharedResourceSubscriptions.unsubscribe(_client, uri);
  }

  @override
  Future<List<String>> followClient(cli.Client client) async {
    if (owned) {
      throw StateError(
        'connection "$id" owns its client; only an adopted one follows',
      );
    }
    if (identical(client, _client)) return const <String>[];
    _removeListener?.call();
    _removeToolsListener?.call();
    unawaited(_restored?.cancel());
    unawaited(_lostSub?.cancel());
    unawaited(_downSub?.cancel());
    _client = client;
    _listen();
    final refused = <String>[];
    for (final entry in Map<String, int>.of(_held).entries) {
      var granted = 0;
      for (var i = 0; i < entry.value; i++) {
        try {
          await SharedResourceSubscriptions.subscribe(client, entry.key);
          granted++;
        } catch (_) {
          break;
        }
      }
      if (granted == 0) {
        _held.remove(entry.key);
        refused.add(entry.key);
      } else {
        _held[entry.key] = granted;
      }
    }
    // The value may have moved while the link was down; a watcher only
    // re-reads on an update, so announce each live subscription once.
    for (final uri in _held.keys) {
      if (!_updates.isClosed) _updates.add(uri);
    }
    return refused;
  }

  @override
  Stream<String> get resourceUpdates => _updates.stream;

  @override
  Future<void> close() async {
    _onClosed?.call();
    _onClosed = null;
    _removeListener?.call();
    _removeListener = null;
    _removeToolsListener?.call();
    _removeToolsListener = null;
    await _restored?.cancel();
    _restored = null;
    await _lostSub?.cancel();
    _lostSub = null;
    await _downSub?.cancel();
    _downSub = null;
    await _lost.close();
    await _toolsChanged.close();
    await _updates.close();
    if (owned) _client.disconnect();
  }

  /// Set by the host that listed this connection; takes it off that list.
  void Function()? _onClosed;
}

KernelToolResult _fromCliToolResult(cli.CallToolResult r) {
  return KernelToolResult(
    content: <KernelContent>[for (final c in r.content) _fromCliContent(c)],
    isError: r.isError,
    structuredContent: _object(r['structuredContent']),
    meta: _object(r['_meta']),
  );
}

/// A JSON object field of a wire result, or `null` when absent or not an
/// object.
Map<String, dynamic>? _object(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

KernelContent _fromCliContent(cli.Content c) {
  if (c is cli.TextContent) {
    return KernelTextContent(text: c.text);
  }
  if (c is cli.ImageContent) {
    return KernelImageContent(data: c.data, mimeType: c.mimeType);
  }
  // Unknown content kind — degrade to a text envelope so callers can
  // still inspect the wire payload.
  return KernelTextContent(text: c.toJson().toString());
}

KernelReadResourceResult _fromCliReadResource(cli.ReadResourceResult r) {
  return KernelReadResourceResult(
    contents: <KernelResourceContent>[
      for (final e in r.contents)
        KernelResourceContent(
          uri: e.uri,
          text: e.text,
          blob: e.blob,
          mimeType: e.mimeType,
        ),
    ],
  );
}
