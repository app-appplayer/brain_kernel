/// The app file and network contract every host shares (bundle spec
/// 04_Tools §4.8, manifest 02 §2.3.2, platform spec 06 §③ · 13 §6 · 08).
///
/// The ports here are in memory; a host's own ports are checked by the
/// host. What is checked here is what no host may answer differently:
/// paths, ranges, limits, answer shapes, error codes and the domain rule.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:brain_kernel/brain_kernel.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:test/test.dart';

/// A file area held in memory. Directories are implied by file paths and
/// by [dirs].
class _MemoryPort implements AppFilePort {
  _MemoryPort({Map<String, String> files = const {}, this.writable = true}) {
    files.forEach((k, v) => this.files[k] = Uint8List.fromList(utf8.encode(v)));
  }

  final Map<String, Uint8List> files = {};
  final Set<String> dirs = {};
  final Set<String> escaping = {};

  @override
  final bool writable;

  String _key(List<String> s) => s.join('/');

  bool _isDir(String key) =>
      key.isEmpty ||
      dirs.contains(key) ||
      files.keys.any((f) => f.startsWith('$key/')) ||
      dirs.any((d) => d.startsWith('$key/'));

  @override
  Future<bool> isInside(List<String> segments) async =>
      !escaping.contains(_key(segments));

  @override
  Future<AppFileInfo?> stat(List<String> segments) async {
    final key = _key(segments);
    final file = files[key];
    if (file != null) {
      return AppFileInfo(type: AppFileType.file, size: file.length);
    }
    if (_isDir(key)) {
      return const AppFileInfo(type: AppFileType.directory, size: 0);
    }
    return null;
  }

  @override
  Future<Uint8List> read(List<String> segments, int offset, int length) async =>
      Uint8List.sublistView(files[_key(segments)]!, offset, offset + length);

  @override
  Future<List<AppFileEntry>> list(List<String> segments) async {
    final key = _key(segments);
    final prefix = key.isEmpty ? '' : '$key/';
    final out = <String, AppFileType>{};
    for (final f in files.keys) {
      if (!f.startsWith(prefix)) continue;
      final rest = f.substring(prefix.length).split('/');
      out[rest.first] =
          rest.length == 1 ? AppFileType.file : AppFileType.directory;
    }
    for (final d in dirs) {
      if (!d.startsWith(prefix)) continue;
      out.putIfAbsent(
        d.substring(prefix.length).split('/').first,
        () => AppFileType.directory,
      );
    }
    return [for (final e in out.entries) AppFileEntry(e.key, e.value)];
  }

  @override
  Future<void> write(
    List<String> segments,
    Uint8List bytes, {
    bool append = false,
  }) async {
    final key = _key(segments);
    final old = files[key];
    files[key] =
        append && old != null ? Uint8List.fromList([...old, ...bytes]) : bytes;
  }

  @override
  Future<void> mkdir(List<String> segments) async => dirs.add(_key(segments));

  @override
  Future<void> delete(List<String> segments, {bool recursive = false}) async {
    final key = _key(segments);
    files.remove(key);
    dirs.remove(key);
    files.removeWhere((k, _) => k.startsWith('$key/'));
    dirs.removeWhere((k) => k.startsWith('$key/'));
  }

  @override
  Future<int> usedBytes() async =>
      files.values.fold<int>(0, (n, b) => n + b.length);
}

class _FakeHttp implements AppHttpPort {
  AppHttpResponse next = AppHttpResponse(
    status: 200,
    headers: const {'content-type': 'application/json'},
    body: Uint8List.fromList(utf8.encode('{"ok":true}')),
  );
  final List<AppHttpRequest> sent = [];

  @override
  Future<AppHttpResponse> send(
    AppHttpRequest request, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    sent.add(request);
    return next;
  }
}

Matcher _code(String code) =>
    isA<AppIoError>().having((e) => e.code, 'code', code);

void main() {
  late _MemoryPort bundlePort;
  late AppFileSurface fs;
  late _MemoryPort dataPort;
  late AppFileSurface appdata;

  setUp(() {
    bundlePort = _MemoryPort(
      files: {'data/ten.bin': '0123456789', 'data/hello.txt': 'hello'},
      writable: false,
    );
    fs = AppFileSurface(
      port: bundlePort,
      outsideCode: AppIoError.outOfBundle,
      limits: const AppFileLimits(readBytes: 8),
      readOnlyReason: 'an installed bundle is fixed by its hash',
    );
    dataPort = _MemoryPort();
    appdata = AppFileSurface(
      port: dataPort,
      outsideCode: AppIoError.outOfScope,
      limits: const AppFileLimits(readBytes: 64, areaBytes: 20),
    );
  });

  test('path rule: empty, ., .. segments, \\, NUL and absolute leave', () {
    for (final bad in [
      '../x',
      'a//b',
      'a/./b',
      'a/..',
      'a\\b',
      'a\u0000b',
      '/etc/passwd',
      'C:/x',
    ]) {
      expect(fs.read(bad), throwsA(_code(AppIoError.outOfBundle)), reason: bad);
      expect(
        appdata.read(bad),
        throwsA(_code(AppIoError.outOfScope)),
        reason: bad,
      );
    }
  });

  test('a link that leaves the area is outside', () {
    bundlePort.escaping.add('data/hello.txt');
    expect(fs.read('data/hello.txt'), throwsA(_code(AppIoError.outOfBundle)));
  });

  test(
    'readBytes: whole, part, to the end, past the end, above the limit',
    () async {
      final part = await fs.readBytes('data/ten.bin', offset: 2, length: 3);
      expect(part, {
        'data': base64Encode(utf8.encode('234')),
        'offset': 2,
        'length': 3,
        'size': 10,
      });

      final tail = await fs.readBytes('data/ten.bin', offset: 7, length: 99);
      expect(utf8.decode(base64Decode(tail['data']! as String)), '789');
      expect(tail['length'], 3);

      final end = await fs.readBytes('data/ten.bin', offset: 10);
      expect(end['length'], 0);

      expect(
        fs.readBytes('data/ten.bin', offset: 11),
        throwsA(_code(AppIoError.range)),
      );
      expect(
        fs.readBytes('data/ten.bin'),
        throwsA(
          isA<AppIoError>()
              .having((e) => e.code, 'code', AppIoError.tooLarge)
              .having((e) => e.limit, 'limit', 8),
        ),
      );
    },
  );

  test('read: text, not UTF-8, above the limit, missing', () async {
    expect(await fs.read('data/hello.txt'), 'hello');
    bundlePort.files['bad.bin'] = Uint8List.fromList([0xff, 0xfe]);
    expect(fs.read('bad.bin'), throwsA(_code(AppIoError.notText)));
    expect(fs.read('data/ten.bin'), throwsA(_code(AppIoError.tooLarge)));
    expect(fs.read('nope.txt'), throwsA(_code(AppIoError.notFound)));
  });

  test(
    'stat: a file carries the sha256 of its bytes; a directory none',
    () async {
      final file = await fs.stat('data/ten.bin');
      expect(file['type'], 'file');
      expect(file['size'], 10);
      expect(
        file['sha256'],
        crypto.sha256.convert(utf8.encode('0123456789')).toString(),
      );
      expect(await fs.stat('data'), {'size': 0, 'type': 'directory'});
      expect(await fs.list(''), [
        {'name': 'data', 'type': 'directory'},
      ]);
      expect(await fs.exists('data/hello.txt'), isTrue);
      expect(await fs.exists('data/none'), isFalse);
    },
  );

  test('an installed bundle refuses the write verbs with FS_READ_ONLY', () {
    expect(fs.write('x.txt', 'a'), throwsA(_code(AppIoError.readOnly)));
    expect(fs.mkdir('d'), throwsA(_code(AppIoError.readOnly)));
    expect(fs.delete('data/hello.txt'), throwsA(_code(AppIoError.readOnly)));
  });

  group('appdata', () {
    test('write, append, base64, read back', () async {
      await appdata.write('notes/a.txt', 'ab');
      await appdata.write('notes/a.txt', 'cd', append: true);
      expect(await appdata.read('notes/a.txt'), 'abcd');
      await appdata.write('bin/x', base64Encode([1, 2, 3]), encoding: 'base64');
      final r = await appdata.readBytes('bin/x');
      expect(base64Decode(r['data']! as String), [1, 2, 3]);
    });

    test('delete: a directory with entries needs recursive', () async {
      await appdata.write('d/a.txt', 'x');
      expect(appdata.delete('d'), throwsA(_code(AppIoError.notEmpty)));
      await appdata.delete('d', recursive: true);
      expect(await appdata.exists('d/a.txt'), isFalse);
    });

    test('quota: a write past the area limit is refused with the limit', () {
      expect(
        appdata.write('big.txt', 'x' * 21),
        throwsA(
          isA<AppIoError>()
              .having((e) => e.code, 'code', AppIoError.quotaExceeded)
              .having((e) => e.limit, 'limit', 20),
        ),
      );
    });

    test('a host tool gets one argument object with the atom names', () async {
      await appdata.dispatchObject('write', {
        'path': 'o.txt',
        'data': base64Encode(utf8.encode('hi')),
        'encoding': 'base64',
      });
      expect(await appdata.dispatchObject('read', {'path': 'o.txt'}), 'hi');
      final part =
          await appdata.dispatchObject('readBytes', {
                'path': 'o.txt',
                'offset': 1,
                'length': 1,
              })
              as Map;
      expect(utf8.decode(base64Decode(part['data'] as String)), 'i');
    });
  });

  test('a refusal crosses as {code, message, limit?} and back', () {
    const e = AppIoError(AppIoError.tooLarge, 'too big', limit: 8);
    final back = AppIoError.fromJson(e.toJson())!;
    expect(back.code, AppIoError.tooLarge);
    expect(back.limit, 8);
    expect(back.toString(), startsWith('FS_TOO_LARGE: '));
    expect(AppIoError.fromJson('x'), isNull);
  });

  group('net.http', () {
    late _FakeHttp http;
    late List<Uri> granted;

    NetHttpContract contract({List<String>? domains, bool grant = true}) =>
        NetHttpContract(
          port: http,
          domains: domains ?? const ['api.example.com', '*.example.org'],
          consent: (url) async {
            if (!grant) {
              throw const AppIoError(
                AppIoError.netPermissionDenied,
                'not granted',
              );
            }
            granted.add(url);
          },
          appData: appdata,
        );

    setUp(() {
      http = _FakeHttp();
      granted = [];
    });

    test('domain rule: exact and *.name, nothing else', () {
      expect(netDomainAllowed('api.example.com', ['api.example.com']), isTrue);
      expect(netDomainAllowed('a.b.example.org', ['*.example.org']), isTrue);
      expect(netDomainAllowed('example.org', ['*.example.org']), isFalse);
      expect(netDomainAllowed('evilexample.org', ['*.example.org']), isFalse);
      expect(netDomainAllowed('other.com', ['api.example.com']), isFalse);
    });

    test('an app that declares no domains has no network permission', () {
      expect(
        contract(domains: const []).http({'url': 'https://api.example.com/'}),
        throwsA(_code(AppIoError.netPermissionDenied)),
      );
    });

    test('an undeclared domain or a non-http scheme is refused', () {
      expect(
        contract().http({'url': 'https://other.com/'}),
        throwsA(_code(AppIoError.netDomainDenied)),
      );
      expect(
        contract().http({'url': 'ftp://api.example.com/'}),
        throwsA(_code(AppIoError.netDomainDenied)),
      );
      expect(http.sent, isEmpty);
    });

    test('without the grant nothing is sent', () async {
      await expectLater(
        contract(grant: false).http({'url': 'https://api.example.com/'}),
        throwsA(_code(AppIoError.netPermissionDenied)),
      );
      expect(http.sent, isEmpty);
    });

    test(
      'answer: json by content type, text, base64, non-2xx is an answer',
      () async {
        final c = contract();
        final json = await c.http({'url': 'https://api.example.com/'});
        expect(json['status'], 200);
        expect(json['body'], {'ok': true});
        expect(granted.single.host, 'api.example.com');

        final b64 = await c.http({
          'url': 'https://api.example.com/',
          'responseType': 'base64',
        });
        expect(
          utf8.decode(base64Decode(b64['body']! as String)),
          '{"ok":true}',
        );

        http.next = AppHttpResponse(
          status: 404,
          headers: const {'content-type': 'text/plain'},
          body: Uint8List.fromList(utf8.encode('gone')),
        );
        final miss = await c.http({'url': 'https://x.example.org/'});
        expect(miss['status'], 404);
        expect(miss['body'], 'gone');
      },
    );

    test(
      'saveTo writes the answer into appdata and answers its digest',
      () async {
        http.next = AppHttpResponse(
          status: 200,
          headers: const {},
          body: Uint8List.fromList([9, 8, 7]),
        );
        final r = await contract().http({
          'url': 'https://api.example.com/fw.bin',
          'saveTo': 'fw.bin',
        });
        expect(r.containsKey('body'), isFalse);
        expect(r['size'], 3);
        expect(r['sha256'], crypto.sha256.convert([9, 8, 7]).toString());
        final back = await appdata.readBytes('fw.bin');
        expect(base64Decode(back['data']! as String), [9, 8, 7]);
      },
    );

    test('a body goes out as utf8, JSON or base64', () async {
      final c = contract();
      await c.http({
        'url': 'https://api.example.com/',
        'method': 'POST',
        'body': {'a': 1},
      });
      expect(utf8.decode(http.sent.last.body!), '{"a":1}');
      await c.http({
        'url': 'https://api.example.com/',
        'method': 'POST',
        'body': base64Encode([1, 2]),
        'bodyEncoding': 'base64',
      });
      expect(http.sent.last.body, [1, 2]);
    });
  });
}
