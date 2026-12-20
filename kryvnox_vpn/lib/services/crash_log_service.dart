import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:stack_trace/stack_trace.dart';

import 'storage_service.dart';

class CrashLogEntry {
  final DateTime timestamp;
  final String error;
  final String? stackTrace;
  final String? context;
  final Map<String, dynamic>? metadata;

  CrashLogEntry({
    required this.timestamp,
    required this.error,
    this.stackTrace,
    this.context,
    this.metadata,
  });

  Map<String, dynamic> toJson() => {
        'timestamp': timestamp.toIso8601String(),
        'error': error,
        'stackTrace': stackTrace,
        'context': context,
        'metadata': metadata,
      };

  factory CrashLogEntry.fromJson(Map<String, dynamic> json) => CrashLogEntry(
        timestamp: DateTime.parse(json['timestamp'] as String),
        error: json['error'] as String,
        stackTrace: json['stackTrace'] as String?,
        context: json['context'] as String?,
        metadata: json['metadata'] as Map<String, dynamic>?,
      );
}

class CrashLogService {
  CrashLogService._();
  static final CrashLogService instance = CrashLogService._();

  static const _maxLogs = 100;
  static const _storageKey = 'crash_logs';

  final StorageService _storage = StorageService.instance;
  final List<CrashLogEntry> _logs = [];
  Future<void> _persistChain = Future.value();

  Future<void> init() async {
    await _load();
    FlutterError.onError = _onFlutterError;
    PlatformDispatcher.instance.onError = _onPlatformError;
  }

  Future<void> _load() async {
    final jsonStr = _storage.getPreference(_storageKey);
    if (jsonStr.isNotEmpty) {
      try {
        final jsonList = jsonDecode(jsonStr) as List<dynamic>;
        _logs.clear();
        for (final item in jsonList) {
          try {
            _logs.add(CrashLogEntry.fromJson(item as Map<String, dynamic>));
          } catch (_) {}
        }
      } catch (_) {}
    }
    _logs.sort((a, b) => b.timestamp.compareTo(a.timestamp));
  }

  void _schedulePersist() {
    final snapshot = jsonEncode(_logs.map((e) => e.toJson()).toList());
    _persistChain = _persistChain.then((_) async {
      try {
        await _storage.setPreference(_storageKey, snapshot);
      } catch (_) {}
    });
  }

  void _onFlutterError(FlutterErrorDetails details) {
    if (kDebugMode) {
      FlutterError.presentError(details);
    }
    final entry = CrashLogEntry(
      timestamp: DateTime.now(),
      error: details.exceptionAsString(),
      stackTrace: details.stack?.toString(),
      context: 'FlutterError: ${details.library ?? 'unknown'}',
    );
    _addLog(entry);
  }

  bool _onPlatformError(Object error, StackTrace stack) {
    if (kDebugMode) {
      debugPrint('PlatformError: $error\n$stack');
    }
    final entry = CrashLogEntry(
      timestamp: DateTime.now(),
      error: error.toString(),
      stackTrace: stack.toString(),
      context: 'PlatformError',
    );
    _addLog(entry);
    return !kDebugMode;
  }

  void _addLog(CrashLogEntry entry) {
    _logs.insert(0, entry);
    if (_logs.length > _maxLogs) {
      _logs.removeRange(_maxLogs, _logs.length);
    }
    _schedulePersist();
  }

  void recordError(Object error, StackTrace stack, {String? context}) {
    final entry = CrashLogEntry(
      timestamp: DateTime.now(),
      error: error.toString(),
      stackTrace: stack.toString(),
      context: context,
    );
    _addLog(entry);
  }

  void recordException(Object error, StackTrace stack, {String? context}) {
    final chain = Chain.forTrace(stack);
    final entry = CrashLogEntry(
      timestamp: DateTime.now(),
      error: error.toString(),
      stackTrace: chain.toString(),
      context: context,
    );
    _addLog(entry);
  }

  List<CrashLogEntry> getLogs({int limit = 50}) {
    return _logs.take(limit).toList();
  }

  Future<File> exportLogs() async {
    final tempDir = await getTemporaryDirectory();
    final file = File(
        '${tempDir.path}/kryvnox_crash_logs_${DateTime.now().millisecondsSinceEpoch}.json');
    final json = jsonEncode(_logs.map((e) => e.toJson()).toList());
    await file.writeAsString(json);
    return file;
  }

  Future<void> clearLogs() async {
    _logs.clear();
    _persistChain = _persistChain.then((_) async {
      await _storage.setPreference(_storageKey, '');
    });
    await _persistChain;
  }
}