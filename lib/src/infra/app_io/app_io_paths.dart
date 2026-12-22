/// The path rule `fs` and `appdata` share (bundle spec 04_Tools §4.8).
///
/// A path is relative to the area's root and written with `/`. It has no
/// empty, `.` or `..` segment and contains no `\` or NUL. `''` and `'.'`
/// name the root itself, which only `list` / `stat` / `exists` accept.
library;

import 'app_io_error.dart';

/// The checked segments of [path], or a refusal with [outsideCode]
/// (`FS_OUT_OF_BUNDLE` for `fs`, `FS_OUT_OF_SCOPE` for `appdata`).
///
/// [allowRoot] lets `''` / `'.'` through as the area root (an empty list).
List<String> checkAppPath(
  Object? path, {
  required String outsideCode,
  bool allowRoot = false,
}) {
  if (path == null && allowRoot) return const <String>[];
  if (path is! String) {
    throw AppIoError(outsideCode, 'path must be a string');
  }
  if (path.isEmpty || path == '.') {
    if (allowRoot) return const <String>[];
    throw AppIoError(outsideCode, 'path is empty');
  }
  if (path.contains('\\') || path.contains('\u0000')) {
    throw AppIoError(outsideCode, 'path "$path" contains "\\" or NUL');
  }
  if (path.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(path)) {
    throw AppIoError(outsideCode, 'path "$path" is absolute');
  }
  final segments = path.split('/');
  for (final s in segments) {
    if (s.isEmpty || s == '.' || s == '..') {
      throw AppIoError(
        outsideCode,
        'path "$path" has an empty, "." or ".." segment',
      );
    }
  }
  return segments;
}
