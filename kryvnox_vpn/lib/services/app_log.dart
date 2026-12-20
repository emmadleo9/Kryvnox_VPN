import 'package:flutter/foundation.dart';

/// Central logging helper. All app logging goes through here so that
/// release builds never emit tunnel/server details to the console.
///
/// Use [logDebug] for diagnostic output (daemon lines, config dumps,
/// service errors). It is compiled out in release/profile builds.
R? logDebug<R>(Object? message) {
  if (kDebugMode) {
    debugPrint('$message');
  }
  return null;
}
