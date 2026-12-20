import 'package:flutter/foundation.dart';

/// Log severity levels for [logD]/[logW]/[logE].
enum LogLevel { debug, warning, error }

/// Central logging helper. All app logging goes through here so that
/// release builds never emit tunnel/server details to the console.
///
/// Severity helpers:
/// - [logD] — diagnostic output (daemon lines, config dumps).
/// - [logW] — recoverable problems worth noticing.
/// - [logE] — errors; also forwarded to the crash log sink in release
///   builds so failures are never silently dropped.
///
/// In release/profile builds the message is not printed. Pass a [message]
/// callback (rather than an interpolated string) when building the text is
/// expensive, so release builds skip the work entirely:
///
/// ```dart
/// logD(() => 'pool: ${configs.map((c) => c.id).join(', ')}');
/// ```
void logD(Object? Function()? message) => _log(LogLevel.debug, message);
void logW(Object? Function()? message) => _log(LogLevel.warning, message);
void logE(Object? Function()? message) => _log(LogLevel.error, message);

/// Convenience overload accepting a plain value (including pre-built
/// strings) instead of a callback.
void logD(Object? message) => _log(LogLevel.debug, () => message);
void logW(Object? message) => _log(LogLevel.warning, () => message);
void logE(Object? message) => _log(LogLevel.error, () => message);

/// Sink for errors in release builds. Wired to `CrashLogService` at startup;
/// when null, errors are dropped (still never printed outside debug).
void Function(String formatted)? logSink;

void _log(LogLevel level, Object? Function()? message) {
  if (message == null) return;
  if (kDebugMode) {
    final text = message().toString();
    debugPrint('${level.name.toUpperCase()}: $text');
    return;
  }
  // Release builds: only persist errors, never diagnostics.
  if (level == LogLevel.error) {
    try {
      logSink?.call('${message()}');
    } catch (_) {
      // Never let logging break the app.
    }
  }
}
