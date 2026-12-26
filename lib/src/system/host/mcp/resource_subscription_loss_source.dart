/// `ResourceSubscriptionLossSource` — capability interface for a connection
/// that says when a resource it holds stopped being followed.
///
/// An additive interface beside [KernelClientConnection], for the same reason
/// as `ToolListChangeSource`: a new abstract member would break every
/// `implements` of the connection. A host probes `connection is
/// ResourceSubscriptionLossSource` — the type is the answer.
library;

/// A connection that announces the resources it can no longer follow.
abstract class ResourceSubscriptionLossSource {
  /// The uri of a resource held through this connection whose updates
  /// stopped arriving: the link went down, or the server's subscription
  /// stream ended. Each held uri is announced once per loss.
  ///
  /// The loss ends with the next announcement of that uri on
  /// `resourceUpdates`: the connection announces every held uri there once
  /// the subscription is live again.
  Stream<String> get resourceSubscriptionsLost;
}
