/// `FollowsHostClient` — capability interface for a connection adopted from a
/// host-held client, which follows the host onto a new client after the host
/// reconnects the device.
///
/// An additive interface beside [KernelClientConnection], for the same reason
/// as `ToolListChangeSource`: a new abstract member would break every
/// `implements` of the connection. A host probes `connection is
/// FollowsHostClient` — the type is the answer.
library;

import 'package:mcp_client/mcp_client.dart' show Client;

/// A connection that can be moved onto the host's current client.
abstract class FollowsHostClient {
  /// Moves this connection onto [client]: notification listeners leave the
  /// old client and attach to [client], and every subscription held through
  /// this connection is taken out again on [client]. The `resourceUpdates`
  /// stream is kept, so consumers watching it stay attached, and each held
  /// uri is announced on it once so they re-read what changed while the link
  /// was down.
  ///
  /// Returns the uris whose subscription [client] refused. Those consumers
  /// hold no subscription afterwards, the same rule as a refused first
  /// subscribe. A no-op returning an empty list when [client] is the one
  /// already in use.
  Future<List<String>> followClient(Client client);
}
