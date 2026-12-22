/// The `fs` / `appdata` contract every host answers the same way (bundle
/// spec 04_Tools §4.8): verbs, arguments, answer shapes, ranges, limits and
/// error codes. A host only supplies an [AppFilePort] for the area.
///
///   * `read(path)` → UTF-8 text (`FS_NOT_TEXT` when it is not)
///   * `readBytes(path, {offset?, length?})` → `{data, offset, length, size}`
///   * `stat(path)` → `{size, type, sha256?}`
///   * `list(path?)` → `[{name, type}]` of one directory
///   * `exists(path)` → bool
///   * `write(path, data, {encoding?, append?})` → `{ok: true, size}`
///   * `mkdir(path)` → `{ok: true}` (creates parents)
///   * `delete(path, {recursive?})` → `{ok: true}` (a directory with entries
///     only with `recursive: true`, else `FS_NOT_EMPTY`)
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'app_file_port.dart';
import 'app_io_error.dart';
import 'app_io_paths.dart';

/// Host-set limits for one area (platform spec 13 §6).
class AppFileLimits {
  const AppFileLimits({this.readBytes = 8 * 1024 * 1024, this.areaBytes});

  /// The most one read may return.
  final int readBytes;

  /// The most the whole area may hold; null = no quota (a bundle's files).
  final int? areaBytes;
}

class AppFileSurface {
  AppFileSurface({
    required this.port,
    required this.outsideCode,
    this.limits = const AppFileLimits(),
    this.readOnlyReason,
  });

  final AppFilePort port;

  /// `FS_OUT_OF_BUNDLE` for a bundle's files, `FS_OUT_OF_SCOPE` for app data.
  final String outsideCode;
  final AppFileLimits limits;

  /// Why the write verbs are refused with `FS_READ_ONLY` when the port is
  /// not writable (an installed bundle is fixed by its hash).
  final String? readOnlyReason;

  /// Verb names, in the order a host offers them.
  static const List<String> readVerbs = <String>[
    'read',
    'readBytes',
    'stat',
    'list',
    'exists',
  ];
  static const List<String> writeVerbs = <String>['write', 'mkdir', 'delete'];

  /// Run [verb] with JS-style positional [args].
  Future<Object?> dispatch(String verb, List<Object?> args) {
    Object? arg(int i) => i < args.length ? args[i] : null;
    Map<Object?, Object?> opts(int i) {
      final o = arg(i);
      return o is Map ? o : const <Object?, Object?>{};
    }

    switch (verb) {
      case 'read':
        return read(arg(0));
      case 'readBytes':
        final o = opts(1);
        return readBytes(arg(0), offset: o['offset'], length: o['length']);
      case 'stat':
        return stat(arg(0));
      case 'list':
        return list(arg(0));
      case 'exists':
        return exists(arg(0));
      case 'write':
        final o = opts(2);
        return write(
          arg(0),
          arg(1),
          encoding: o['encoding'],
          append: o['append'] == true,
        );
      case 'mkdir':
        return mkdir(arg(0));
      case 'delete':
        return delete(arg(0), recursive: opts(1)['recursive'] == true);
      default:
        throw ArgumentError('unknown verb: $verb');
    }
  }

  /// Run [verb] with one argument object — the form a host tool
  /// (`bundlefs.<verb>` · `appdata.<verb>`) receives through
  /// `host.mcp.callTool`. Names follow the atom's arguments: `{path}`,
  /// `{path, offset, length}`, `{path, data, encoding, append}`,
  /// `{path, recursive}`.
  Future<Object?> dispatchObject(String verb, Map<Object?, Object?> a) {
    switch (verb) {
      case 'read':
      case 'stat':
      case 'list':
      case 'exists':
      case 'mkdir':
        return dispatch(verb, <Object?>[a['path']]);
      case 'readBytes':
        return readBytes(a['path'], offset: a['offset'], length: a['length']);
      case 'write':
        return write(
          a['path'],
          a['data'],
          encoding: a['encoding'],
          append: a['append'] == true,
        );
      case 'delete':
        return delete(a['path'], recursive: a['recursive'] == true);
      default:
        throw ArgumentError('unknown verb: $verb');
    }
  }

  Future<List<String>> _path(Object? path, {bool allowRoot = false}) async {
    final segments = checkAppPath(
      path,
      outsideCode: outsideCode,
      allowRoot: allowRoot,
    );
    if (!await port.isInside(segments)) {
      throw AppIoError(outsideCode, 'path "$path" leaves the area');
    }
    return segments;
  }

  Future<AppFileInfo> _file(List<String> segments, Object? path) async {
    final info = await port.stat(segments);
    if (info == null) {
      throw AppIoError(AppIoError.notFound, 'no file at "$path"');
    }
    if (info.type != AppFileType.file) {
      throw AppIoError(AppIoError.notFound, '"$path" is a directory');
    }
    return info;
  }

  Future<String> read(Object? path) async {
    final segments = await _path(path);
    final info = await _file(segments, path);
    if (info.size > limits.readBytes) {
      throw AppIoError(
        AppIoError.tooLarge,
        '"$path" is ${info.size} bytes; read it with readBytes in parts',
        limit: limits.readBytes,
      );
    }
    final bytes = await port.read(segments, 0, info.size);
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw AppIoError(AppIoError.notText, '"$path" is not UTF-8 text');
    }
  }

  Future<Map<String, Object?>> readBytes(
    Object? path, {
    Object? offset,
    Object? length,
  }) async {
    final segments = await _path(path);
    final info = await _file(segments, path);
    final start = _int(offset, 'offset') ?? 0;
    if (start < 0 || start > info.size) {
      throw AppIoError(
        AppIoError.range,
        'offset $start is past the end of "$path" (${info.size} bytes)',
      );
    }
    final rest = info.size - start;
    final asked = _int(length, 'length');
    if (asked != null && asked < 0) {
      throw AppIoError(AppIoError.range, 'length $asked is negative');
    }
    final count = asked == null || asked > rest ? rest : asked;
    if (count > limits.readBytes) {
      throw AppIoError(
        AppIoError.tooLarge,
        'a read of $count bytes is above the limit; read in parts',
        limit: limits.readBytes,
      );
    }
    final bytes =
        count == 0 ? Uint8List(0) : await port.read(segments, start, count);
    return <String, Object?>{
      'data': base64Encode(bytes),
      'offset': start,
      'length': bytes.length,
      'size': info.size,
    };
  }

  Future<Map<String, Object?>> stat(Object? path) async {
    final segments = await _path(path, allowRoot: true);
    final info = await port.stat(segments);
    if (info == null) {
      throw AppIoError(AppIoError.notFound, 'nothing at "$path"');
    }
    final isFile = info.type == AppFileType.file;
    final sha =
        isFile ? info.sha256 ?? await _sha256(segments, info.size) : null;
    return <String, Object?>{
      'size': isFile ? info.size : 0,
      'type': isFile ? 'file' : 'directory',
      if (sha != null) 'sha256': sha,
    };
  }

  Future<List<Map<String, Object?>>> list(Object? path) async {
    final segments = await _path(path, allowRoot: true);
    final info = await port.stat(segments);
    if (info == null || info.type != AppFileType.directory) {
      throw AppIoError(AppIoError.notFound, 'no directory at "${path ?? ''}"');
    }
    final entries = await port.list(segments)
      ..sort((a, b) => a.name.compareTo(b.name));
    return <Map<String, Object?>>[
      for (final e in entries)
        <String, Object?>{
          'name': e.name,
          'type': e.type == AppFileType.file ? 'file' : 'directory',
        },
    ];
  }

  Future<bool> exists(Object? path) async {
    final segments = await _path(path, allowRoot: true);
    return await port.stat(segments) != null;
  }

  void _requireWritable() {
    if (!port.writable) {
      throw AppIoError(
        AppIoError.readOnly,
        readOnlyReason ?? 'this area cannot be written',
      );
    }
  }

  Future<Map<String, Object?>> write(
    Object? path,
    Object? data, {
    Object? encoding,
    bool append = false,
  }) async {
    _requireWritable();
    final segments = await _path(path);
    final Uint8List bytes;
    switch (encoding ?? 'utf8') {
      case 'utf8':
        if (data is! String) {
          throw ArgumentError('write: data must be a string');
        }
        bytes = Uint8List.fromList(utf8.encode(data));
      case 'base64':
        if (data is! String) {
          throw ArgumentError('write: data must be a base64 string');
        }
        try {
          bytes = base64Decode(data);
        } on FormatException {
          throw ArgumentError('write: data is not valid base64');
        }
      default:
        throw ArgumentError('write: encoding must be "utf8" or "base64"');
    }
    final existing = await port.stat(segments);
    if (existing != null && existing.type == AppFileType.directory) {
      throw AppIoError(AppIoError.notFound, '"$path" is a directory');
    }
    await _checkQuota(
      adding: bytes.length,
      replacing: append ? 0 : (existing?.size ?? 0),
    );
    await port.write(segments, bytes, append: append);
    final after = await port.stat(segments);
    return <String, Object?>{'ok': true, 'size': after?.size ?? bytes.length};
  }

  Future<Map<String, Object?>> mkdir(Object? path) async {
    _requireWritable();
    final segments = await _path(path);
    final existing = await port.stat(segments);
    if (existing != null && existing.type == AppFileType.file) {
      throw AppIoError(AppIoError.notFound, '"$path" is a file');
    }
    await port.mkdir(segments);
    return const <String, Object?>{'ok': true};
  }

  Future<Map<String, Object?>> delete(
    Object? path, {
    bool recursive = false,
  }) async {
    _requireWritable();
    final segments = await _path(path);
    final existing = await port.stat(segments);
    if (existing == null) {
      throw AppIoError(AppIoError.notFound, 'nothing at "$path"');
    }
    if (!recursive &&
        existing.type == AppFileType.directory &&
        (await port.list(segments)).isNotEmpty) {
      throw AppIoError(
        AppIoError.notEmpty,
        '"$path" is a directory that is not empty; pass recursive: true',
      );
    }
    await port.delete(segments, recursive: recursive);
    return const <String, Object?>{'ok': true};
  }

  /// Refuse a write that would take the area past its quota.
  Future<void> checkRoom(int adding) =>
      _checkQuota(adding: adding, replacing: 0);

  Future<void> _checkQuota({
    required int adding,
    required int replacing,
  }) async {
    final quota = limits.areaBytes;
    if (quota == null) return;
    final used = await port.usedBytes();
    if (used - replacing + adding > quota) {
      throw AppIoError(
        AppIoError.quotaExceeded,
        'the app data area would hold ${used - replacing + adding} bytes',
        limit: quota,
      );
    }
  }

  Future<String> _sha256(List<String> segments, int size) async {
    final sink = _DigestSink();
    final input = crypto.sha256.startChunkedConversion(sink);
    var offset = 0;
    while (offset < size) {
      final step =
          size - offset < limits.readBytes ? size - offset : limits.readBytes;
      input.add(await port.read(segments, offset, step));
      offset += step;
    }
    input.close();
    return sink.value.toString();
  }

  static int? _int(Object? v, String name) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num && v == v.truncate()) return v.toInt();
    throw ArgumentError('$name must be a whole number');
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}
