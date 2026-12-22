/// The `net.http` contract every host answers the same way (bundle spec
/// 04_Tools §4.8, manifest 02 §2.3.2). A host supplies the [AppHttpPort]
/// that sends bytes and the [NetConsentGate] that holds the person's grant;
/// the request shape, the domain rule, the answer shape and `saveTo` live
/// here.
///
/// `http({url, method?, headers?, body?, bodyEncoding?, responseType?,
/// saveTo?})` → `{status, headers, body}`, or with `saveTo`
/// `{status, headers, path, size, sha256}`. A non-2xx status is an answer.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'app_file_surface.dart';
import 'app_io_error.dart';

class AppHttpRequest {
  const AppHttpRequest({
    required this.url,
    required this.method,
    this.headers = const <String, String>{},
    this.body,
  });

  final Uri url;
  final String method;
  final Map<String, String> headers;
  final Uint8List? body;
}

class AppHttpResponse {
  const AppHttpResponse({
    required this.status,
    required this.headers,
    required this.body,
  });

  final int status;

  /// Header names in lowercase.
  final Map<String, String> headers;
  final Uint8List body;
}

/// Sends one request. Refuses with `NET_TOO_LARGE` when the body passes
/// [maxBytes], `NET_TIMEOUT` past [timeout] and `NET_FAILED` when no answer
/// came; a browser host answers `NET_CORS` when its browser withheld one.
///
/// A port does not follow redirects: a 3xx is an answer, so a declared host
/// cannot hand the request on to an undeclared one. The address range a
/// request may reach (private networks, metadata addresses) is the host's
/// policy and is enforced here, refusing with `NET_DOMAIN_DENIED`.
abstract interface class AppHttpPort {
  Future<AppHttpResponse> send(
    AppHttpRequest request, {
    required int maxBytes,
    required Duration timeout,
  });
}

/// Lets [url] go out under the app's network consent (trust level and the
/// person's grant), or refuses with `NET_PERMISSION_DENIED`. Called after
/// the domain rule has passed.
typedef NetConsentGate = Future<void> Function(Uri url);

/// Whether [host] is one of [domains]: an exact name, or `*.<name>` for one
/// or more labels in front of `<name>` (manifest 02 §2.3.2).
bool netDomainAllowed(String host, Iterable<String> domains) {
  final h = host.toLowerCase();
  for (final raw in domains) {
    final d = raw.trim().toLowerCase();
    if (d.isEmpty) continue;
    if (d.startsWith('*.')) {
      final base = d.substring(2);
      if (base.isNotEmpty &&
          h.endsWith('.$base') &&
          h.length > base.length + 1) {
        return true;
      }
    } else if (h == d) {
      return true;
    }
  }
  return false;
}

class NetHttpContract {
  NetHttpContract({
    required this.port,
    required this.domains,
    required this.consent,
    this.appData,
    this.maxInlineBytes = 8 * 1024 * 1024,
    this.maxSavedBytes = 256 * 1024 * 1024,
    this.timeout = const Duration(seconds: 30),
  });

  final AppHttpPort port;

  /// The domains the app's manifest declares.
  final List<String> domains;
  final NetConsentGate consent;

  /// The app's data area — where `saveTo` writes. Null → `saveTo` is
  /// `UNAVAILABLE`.
  final AppFileSurface? appData;

  /// The most an answer may carry in `body`.
  final int maxInlineBytes;

  /// The most a `saveTo` download may write (the area quota still applies).
  final int maxSavedBytes;
  final Duration timeout;

  Future<Map<String, Object?>> http(Object? request) async {
    if (request is! Map) {
      throw ArgumentError('http requires a request object');
    }
    final rawUrl = request['url'];
    final url = rawUrl is String ? Uri.tryParse(rawUrl) : null;
    if (url == null || url.host.isEmpty) {
      throw ArgumentError('http: url must be an absolute http(s) URL');
    }
    if (url.scheme != 'http' && url.scheme != 'https') {
      throw AppIoError(
        AppIoError.netDomainDenied,
        'only http and https go out, not "${url.scheme}"',
      );
    }
    if (domains.isEmpty) {
      throw const AppIoError(
        AppIoError.netPermissionDenied,
        'the app declares no domains (manifest permissions.network.http)',
      );
    }
    if (!netDomainAllowed(url.host, domains)) {
      throw AppIoError(
        AppIoError.netDomainDenied,
        '"${url.host}" is not among the domains the app declares',
      );
    }
    final method = ((request['method'] as Object?) ?? 'GET').toString();
    final headers = <String, String>{};
    final rawHeaders = request['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        if (k != null && v != null) headers['$k'] = '$v';
      });
    }
    final body = _body(request['body'], request['bodyEncoding']);
    final responseType = request['responseType'];
    if (responseType != null &&
        responseType != 'json' &&
        responseType != 'text' &&
        responseType != 'base64') {
      throw ArgumentError('http: responseType must be json, text or base64');
    }
    final saveTo = request['saveTo'];
    final area = appData;
    if (saveTo != null && area == null) {
      throw const AppIoError(
        AppIoError.unavailable,
        'this host has no app data area to save into',
      );
    }

    await consent(url);

    final response = await port.send(
      AppHttpRequest(url: url, method: method, headers: headers, body: body),
      maxBytes: saveTo != null ? maxSavedBytes : maxInlineBytes,
      timeout: timeout,
    );

    if (saveTo != null) {
      await area!.write(
        saveTo,
        base64Encode(response.body),
        encoding: 'base64',
      );
      return <String, Object?>{
        'status': response.status,
        'headers': response.headers,
        'path': saveTo,
        'size': response.body.length,
        'sha256': crypto.sha256.convert(response.body).toString(),
      };
    }
    return <String, Object?>{
      'status': response.status,
      'headers': response.headers,
      'body': _answerBody(response, responseType as String?),
    };
  }

  static Uint8List? _body(Object? body, Object? encoding) {
    if (body == null) return null;
    switch (encoding ?? 'utf8') {
      case 'utf8':
        if (body is String) return Uint8List.fromList(utf8.encode(body));
        // A structured body goes out as JSON text.
        return Uint8List.fromList(utf8.encode(jsonEncode(body)));
      case 'base64':
        if (body is! String) {
          throw ArgumentError('http: a base64 body must be a string');
        }
        try {
          return base64Decode(body);
        } on FormatException {
          throw ArgumentError('http: body is not valid base64');
        }
      default:
        throw ArgumentError('http: bodyEncoding must be utf8 or base64');
    }
  }

  static Object? _answerBody(AppHttpResponse r, String? responseType) {
    final type =
        responseType ??
        ((r.headers['content-type'] ?? '').toLowerCase().contains('json')
            ? 'json'
            : 'text');
    switch (type) {
      case 'base64':
        return base64Encode(r.body);
      case 'json':
        if (r.body.isEmpty) return null;
        try {
          return jsonDecode(utf8.decode(r.body));
        } on FormatException {
          throw const AppIoError(
            AppIoError.netFailed,
            'the answer is not JSON; ask for responseType "text"',
          );
        }
      default:
        return utf8.decode(r.body, allowMalformed: true);
    }
  }
}
