/// What a host supplies for one file area — the bundle's own files (`fs`)
/// or an app's data area (`appdata`).
///
/// The port only moves bytes. Path rules, ranges, limits, encodings, answer
/// shapes and error codes are the contract's ([AppFileSurface]), the same
/// on every host. Segments reaching a port are already checked: no empty,
/// `.` or `..` segment, no `\` or NUL.
library;

import 'dart:typed_data';

/// The kind of an entry in a file area.
enum AppFileType { file, directory }

/// What a port knows about one entry.
class AppFileInfo {
  const AppFileInfo({required this.type, required this.size, this.sha256});

  final AppFileType type;

  /// Bytes for a file; `0` for a directory.
  final int size;

  /// Lowercase hex sha256 of a file when the port has it without reading
  /// the file (a declared hash, a stored digest). Null otherwise.
  final String? sha256;
}

/// One entry of a directory listing.
class AppFileEntry {
  const AppFileEntry(this.name, this.type);

  final String name;
  final AppFileType type;
}

abstract interface class AppFilePort {
  /// Whether [segments] stays inside the area once links are followed.
  /// A port with no links (a store) answers true.
  Future<bool> isInside(List<String> segments);

  /// The entry at [segments] (empty = the area root), or null when absent.
  Future<AppFileInfo?> stat(List<String> segments);

  /// [length] bytes of the file at [segments] from [offset]. The contract
  /// has already checked the range against [stat].
  Future<Uint8List> read(List<String> segments, int offset, int length);

  /// The entries of the directory at [segments] (empty = the area root).
  Future<List<AppFileEntry>> list(List<String> segments);

  /// Whether this area can be written at all. False → the write verbs are
  /// refused before they reach the port.
  bool get writable;

  /// Write [bytes] to the file at [segments], creating parents. [append]
  /// adds to the end of an existing file.
  Future<void> write(List<String> segments, Uint8List bytes, {bool append});

  /// Create the directory at [segments] and its parents.
  Future<void> mkdir(List<String> segments);

  /// Remove the file or the directory at [segments]; a directory with
  /// entries only when [recursive].
  Future<void> delete(List<String> segments, {bool recursive = false});

  /// Bytes the whole area holds now — what a quota is checked against.
  Future<int> usedBytes();
}
