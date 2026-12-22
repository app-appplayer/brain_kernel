/// The app file and network contract shared by every host (bundle spec
/// 04_Tools §4.8, manifest 02 §2.3.2, platform spec 06 §③ · 13 §6 · 08).
///
/// A host supplies ports — the bytes of an area ([AppFilePort]), sending a
/// request ([AppHttpPort]), the person's grant ([NetConsentGate]) — and
/// decides which app made a call. Paths, ranges, limits, answer shapes,
/// error codes and the domain rule are answered here, once.
library;

export 'app_file_port.dart';
export 'app_file_surface.dart';
export 'app_io_error.dart';
export 'app_io_paths.dart';
export 'net_http_contract.dart';
