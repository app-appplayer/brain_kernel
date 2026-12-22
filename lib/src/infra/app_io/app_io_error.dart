/// A refused `fs` / `appdata` / `net` call (bundle spec 04_Tools §4.8).
///
/// Every host answers the same refusal with the same code, so a bundle can
/// tell "missing" from "outside its area" from "too large to read at once"
/// whichever host runs it. Bundle JS receives an `Error` whose `code` is
/// [code], whose `limit` is [limit] when set, and whose message is
/// `'<code>: <message>'` (04 §4.8, platform 06 §③).
library;

class AppIoError implements Exception {
  const AppIoError(this.code, this.message, {this.limit});

  static const String notFound = 'FS_NOT_FOUND';
  static const String outOfBundle = 'FS_OUT_OF_BUNDLE';
  static const String outOfScope = 'FS_OUT_OF_SCOPE';
  static const String notText = 'FS_NOT_TEXT';
  static const String range = 'FS_RANGE';
  static const String tooLarge = 'FS_TOO_LARGE';
  static const String readOnly = 'FS_READ_ONLY';
  static const String quotaExceeded = 'FS_QUOTA_EXCEEDED';

  /// `delete` of a directory that still holds entries, without `recursive`.
  static const String notEmpty = 'FS_NOT_EMPTY';

  static const String netPermissionDenied = 'NET_PERMISSION_DENIED';
  static const String netDomainDenied = 'NET_DOMAIN_DENIED';
  static const String netTooLarge = 'NET_TOO_LARGE';
  static const String netTimeout = 'NET_TIMEOUT';
  static const String netFailed = 'NET_FAILED';

  /// A browser host: the browser withheld the answer (cross-origin policy).
  static const String netCors = 'NET_CORS';

  /// The host cannot perform the verb at all; [message] says why.
  static const String unavailable = 'UNAVAILABLE';

  final String code;
  final String message;

  /// The host limit a [tooLarge] / [netTooLarge] / [quotaExceeded] refusal
  /// ran into, in bytes — so the bundle can read or fetch in parts.
  final int? limit;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'message': message,
    if (limit != null) 'limit': limit,
  };

  /// The refusal as a tool result body: `{code, message, limit?}`.
  ///
  /// A host tool reached by `host.mcp.callTool` answers `isError` with this
  /// body, so a bundle reads the same code on either path.
  static AppIoError? fromJson(Object? json) {
    if (json is! Map) return null;
    final code = json['code'];
    final message = json['message'];
    if (code is! String || message is! String) return null;
    final limit = json['limit'];
    return AppIoError(code, message, limit: limit is int ? limit : null);
  }

  @override
  String toString() =>
      limit == null ? '$code: $message' : '$code: $message (limit $limit)';
}
