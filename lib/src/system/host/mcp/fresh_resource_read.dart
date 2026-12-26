/// `FreshResourceReader` / `FreshResourceReadSource` — capability interfaces
/// for reading a resource from its server past a value kept for it.
///
/// A host may share one client among several consumers and answer the read of
/// a subscribed resource from the value the server gave last. That is right
/// for a consumer joining a value others already follow. A reader that was
/// asked to read again needs the server's own answer: a document's `read` and
/// `refresh` are how a person gets past a change the server did not announce.
///
/// Additive interfaces, for the same reason as `ToolListChangeSource`: a new
/// abstract member would break every `implements` of the connection. The
/// type is the answer — a caller probes `is FreshResourceReader` on a client
/// and `is FreshResourceReadSource` on a connection.
library;

import 'package:mcp_client/mcp_client.dart' show ReadResourceResult;

import '../kernel_envelope.dart' show KernelReadResourceResult;

/// A client that keeps values for its consumers and can be asked for the
/// server's own answer.
abstract class FreshResourceReader {
  /// Reads [uri] from the server, whatever value is kept for it.
  Future<ReadResourceResult> readResourceFresh(String uri);
}

/// A connection that can read from the server past a kept value.
abstract class FreshResourceReadSource {
  /// Reads [uri] from the server, whatever value the client under this
  /// connection keeps for it. On a client that keeps nothing this is a plain
  /// read.
  Future<KernelReadResourceResult> readResourceFresh(String uri);
}
