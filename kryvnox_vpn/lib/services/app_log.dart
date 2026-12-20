import 'dart:async';

import 'package:flutter/foundation.dart';

/// Log severity levels for [logD]/[logW]/[logE].
enum LogLevel { debug, warning, error }

/// Central logging helper. All app logging goes through here so that
/// release builds never emit tunnel/server details to the console.
///
/// Severity helpers:
/// - [logD] — diagnostic output (daemon lines, config dumps).
/// - [logW] — recoverable problems worth noticing.
/// - [logE] — errors; also forwarded to the crash log in release builds
///   so failures are never silently dropped.
///
/// In release/profile builds the message is not printed. Pass a callback
/// (rather than an interpolated string) when building the text is expensive,
/// so release builds skip the work entirely:
///
/// ```dart
/// logD('daemon ready');
/// logD(() => 'pool: ${configs.map((c) => c.id).join(', ')}');
/// ```
void logD(Object? message) => _log(LogLevel.debug, () => message);
void logW(Object? message) => _log(LogLevel.warning, () => message);
void logE(Object? message) => _log(LogLevel.error, () => message);

/// Records a caught error with its stack trace at error level. Structured
/// errors keep a real stack trace in the crash log (release) and print
/// `error\nstack` in debug builds:
///
/// ```dart
/// try {
///   await startService();
/// } catch (e, st) {
///   logException(e, st, context: 'service start');
/// }
/// ```
void logException(Object error, StackTrace stack, {String? context}) {
  if (kDebugMode) {
    debugPrint(
        'ERROR: ${context == null ? '' : '$context: '}$error\n$stack');
    return;
  }
  try {
    logSink?.call(error, stack, context: context);
  } catch (_) {
    // Never let logging break the app.
  }
}

/// Sink for errors in release builds. Wired to `CrashLogService` at startup;
/// when null, errors are dropped (still never printed outside debug).
void Function(Object error, StackTrace stack, {String? context})? logSink;

void _log(LogLevel level, Object? Function()? message) {
  if (message == null) return;
  if (!kDebugMode) return;
  final text = message()?.toString() ?? '';
  debugPrint('${level.name.toUpperCase()}: $text');
}

/// Zone-level error hook so uncaught async errors surface in one place.
void runLogged(void Function() body) =>
    runZonedGuarded(body, (error, stack) {
      logException(error, stack, context: 'uncaught');
    });
