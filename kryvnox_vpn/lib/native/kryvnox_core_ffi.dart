import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _FreeStringNative = Void Function(Pointer<Utf8> ptr);
typedef _FreeStringDart = void Function(Pointer<Utf8> ptr);

typedef _StorageOpenNative = Int64 Function(
    Pointer<Utf8> dbPath, Pointer<Uint8> keyPtr, IntPtr keyLen);
typedef _StorageOpenDart = int Function(
    Pointer<Utf8> dbPath, Pointer<Uint8> keyPtr, int keyLen);

typedef _StorageCloseNative = Void Function(Int64 handle);
typedef _StorageCloseDart = void Function(int handle);

typedef _PutConfigsBatchNative = Int32 Function(
    Int64 handle, Pointer<Utf8> jsonArray);
typedef _PutConfigsBatchDart = int Function(
    int handle, Pointer<Utf8> jsonArray);

typedef _GetConfigNative = Pointer<Utf8> Function(
    Int64 handle, Pointer<Utf8> id);
typedef _GetConfigDart = Pointer<Utf8> Function(int handle, Pointer<Utf8> id);

typedef _GetAllConfigsNative = Pointer<Utf8> Function(Int64 handle);
typedef _GetAllConfigsDart = Pointer<Utf8> Function(int handle);

typedef _DeleteConfigNative = Int32 Function(Int64 handle, Pointer<Utf8> id);
typedef _DeleteConfigDart = int Function(int handle, Pointer<Utf8> id);

typedef _SetKvNative = Int32 Function(
    Int64 handle, Pointer<Utf8> key, Pointer<Utf8> value);
typedef _SetKvDart = int Function(
    int handle, Pointer<Utf8> key, Pointer<Utf8> value);

typedef _GetKvNative = Pointer<Utf8> Function(Int64 handle, Pointer<Utf8> key);
typedef _GetKvDart = Pointer<Utf8> Function(int handle, Pointer<Utf8> key);

typedef _DeleteKvNative = Int32 Function(Int64 handle, Pointer<Utf8> key);
typedef _DeleteKvDart = int Function(int handle, Pointer<Utf8> key);

typedef _GetAllKvNative = Pointer<Utf8> Function(Int64 handle);
typedef _GetAllKvDart = Pointer<Utf8> Function(int handle);

typedef _StorageWipeNative = Int32 Function(Int64 handle);
typedef _StorageWipeDart = int Function(int handle);

typedef _ProbeEndpointsNative = Pointer<Utf8> Function(
    Pointer<Utf8> targetsJson, Uint64 timeoutMs, IntPtr concurrency);
typedef _ProbeEndpointsDart = Pointer<Utf8> Function(
    Pointer<Utf8> targetsJson, int timeoutMs, int concurrency);

typedef _ProbeSpeedNative = Pointer<Utf8> Function(Pointer<Utf8> targetsJson);
typedef _ProbeSpeedDart = Pointer<Utf8> Function(Pointer<Utf8> targetsJson);

typedef _WinIsElevatedNative = Int32 Function();
typedef _WinIsElevatedDart = int Function();

typedef _WinLaunchElevatedNative = Int32 Function(
    Pointer<Utf8> exePath, Pointer<Utf8> args);
typedef _WinLaunchElevatedDart = int Function(
    Pointer<Utf8> exePath, Pointer<Utf8> args);

typedef _WinGetTunStatsNative = Int32 Function(
    Pointer<Utf8> alias, Pointer<Uint64> outRx, Pointer<Uint64> outTx);
typedef _WinGetTunStatsDart = int Function(
    Pointer<Utf8> alias, Pointer<Uint64> outRx, Pointer<Uint64> outTx);

typedef _WinKillSwitchEnableNative = Int32 Function(
    Pointer<Utf8> alias, Pointer<Utf8> ips, Int32 blockIpv6);
typedef _WinKillSwitchEnableDart = int Function(
    Pointer<Utf8> alias, Pointer<Utf8> ips, int blockIpv6);

typedef _WinKillSwitchDisableNative = Int32 Function();
typedef _WinKillSwitchDisableDart = int Function();

typedef _WinDpapiHexNative = Pointer<Utf8> Function(Pointer<Utf8> inputHex);
typedef _WinDpapiHexDart = Pointer<Utf8> Function(Pointer<Utf8> inputHex);

/// FFI bindings to the native Rust `kryvnox_core` shared library:
/// - SQLite + hardware-accelerated AES-256-GCM config vault
/// - Multi-threaded Tokio TCP latency prober
/// - Windows Win32 elevation & TUN traffic counter helpers
class KryvnoxCoreFfi {
  static KryvnoxCoreFfi? _instance;
  static KryvnoxCoreFfi get instance => _instance ??= KryvnoxCoreFfi._();

  DynamicLibrary? _lib;
  _FreeStringDart? _freeString;
  _StorageOpenDart? _storageOpen;
  _StorageCloseDart? _storageClose;
  _PutConfigsBatchDart? _putConfigsBatch;
  _GetConfigDart? _getConfig;
  _GetAllConfigsDart? _getAllConfigs;
  _DeleteConfigDart? _deleteConfig;
  _SetKvDart? _setKv;
  _GetKvDart? _getKv;
  _DeleteKvDart? _deleteKv;
  _GetAllKvDart? _getAllKv;
  _StorageWipeDart? _storageWipe;
  _ProbeEndpointsDart? _probeEndpoints;
  _ProbeSpeedDart? _probeSpeed;
  _WinIsElevatedDart? _winIsElevated;
  _WinLaunchElevatedDart? _winLaunchElevated;
  _WinGetTunStatsDart? _winGetTunStats;
  _WinKillSwitchEnableDart? _winKillSwitchEnable;
  _WinKillSwitchDisableDart? _winKillSwitchDisable;
  _WinDpapiHexDart? _winDpapiProtectHex;
  _WinDpapiHexDart? _winDpapiUnprotectHex;

  KryvnoxCoreFfi._() {
    _tryLoad();
  }

  bool get isAvailable => _lib != null;

  void _tryLoad() {
    if (!Platform.isWindows) return;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      '$exeDir\\kryvnox_core.dll',
      '${Directory.current.path}\\kryvnox_core.dll',
      '${Directory.current.path}\\..\\native\\kryvnox_core\\target\\release\\kryvnox_core.dll',
      '${Directory.current.path}\\native\\kryvnox_core\\target\\release\\kryvnox_core.dll',
    ];

    for (final path in candidates) {
      if (!File(path).existsSync()) continue;
      try {
        final lib = DynamicLibrary.open(path);
        _bind(lib);
        _lib = lib;
        return;
      } catch (_) {
        // Try next candidate
      }
    }
  }

  void _bind(DynamicLibrary lib) {
    _freeString = lib
        .lookup<NativeFunction<_FreeStringNative>>('kryvnox_free_string')
        .asFunction();
    _storageOpen = lib
        .lookup<NativeFunction<_StorageOpenNative>>('kryvnox_storage_open')
        .asFunction();
    _storageClose = lib
        .lookup<NativeFunction<_StorageCloseNative>>('kryvnox_storage_close')
        .asFunction();
    _putConfigsBatch = lib
        .lookup<NativeFunction<_PutConfigsBatchNative>>(
            'kryvnox_storage_put_configs_batch')
        .asFunction();
    _getConfig = lib
        .lookup<NativeFunction<_GetConfigNative>>('kryvnox_storage_get_config')
        .asFunction();
    _getAllConfigs = lib
        .lookup<NativeFunction<_GetAllConfigsNative>>(
            'kryvnox_storage_get_all_configs')
        .asFunction();
    _deleteConfig = lib
        .lookup<NativeFunction<_DeleteConfigNative>>(
            'kryvnox_storage_delete_config')
        .asFunction();
    _setKv = lib
        .lookup<NativeFunction<_SetKvNative>>('kryvnox_storage_set_kv')
        .asFunction();
    _getKv = lib
        .lookup<NativeFunction<_GetKvNative>>('kryvnox_storage_get_kv')
        .asFunction();
    _deleteKv = lib
        .lookup<NativeFunction<_DeleteKvNative>>('kryvnox_storage_delete_kv')
        .asFunction();
    // Optional symbol: older prebuilt kryvnox_core.dll binaries may not export it.
    try {
      _getAllKv = lib
          .lookup<NativeFunction<_GetAllKvNative>>('kryvnox_storage_get_all_kv')
          .asFunction();
    } catch (_) {
      _getAllKv = null;
    }
    _storageWipe = lib
        .lookup<NativeFunction<_StorageWipeNative>>('kryvnox_storage_wipe')
        .asFunction();
    _probeEndpoints = lib
        .lookup<NativeFunction<_ProbeEndpointsNative>>(
            'kryvnox_probe_endpoints')
        .asFunction();
    _probeSpeed = lib
        .lookup<NativeFunction<_ProbeSpeedNative>>('kryvnox_probe_speed')
        .asFunction();
    _winIsElevated = lib
        .lookup<NativeFunction<_WinIsElevatedNative>>('kryvnox_win_is_elevated')
        .asFunction();
    _winLaunchElevated = lib
        .lookup<NativeFunction<_WinLaunchElevatedNative>>(
            'kryvnox_win_launch_elevated')
        .asFunction();
    _winGetTunStats = lib
        .lookup<NativeFunction<_WinGetTunStatsNative>>(
            'kryvnox_win_get_tun_stats')
        .asFunction();
    _winKillSwitchEnable = lib
        .lookup<NativeFunction<_WinKillSwitchEnableNative>>(
            'kryvnox_win_kill_switch_enable')
        .asFunction();
    _winKillSwitchDisable = lib
        .lookup<NativeFunction<_WinKillSwitchDisableNative>>(
            'kryvnox_win_kill_switch_disable')
        .asFunction();
    try {
      _winDpapiProtectHex = lib
          .lookup<NativeFunction<_WinDpapiHexNative>>(
              'kryvnox_win_dpapi_protect_hex')
          .asFunction();
      _winDpapiUnprotectHex = lib
          .lookup<NativeFunction<_WinDpapiHexNative>>(
              'kryvnox_win_dpapi_unprotect_hex')
          .asFunction();
    } catch (_) {
      _winDpapiProtectHex = null;
      _winDpapiUnprotectHex = null;
    }
  }

  String? _takeString(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return null;
    try {
      return ptr.toDartString();
    } finally {
      _freeString?.call(ptr);
    }
  }

  int openVault(String dbPath, List<int> masterKeyBytes) {
    final fn = _storageOpen;
    if (fn == null || masterKeyBytes.length != 32) return 0;
    final pathPtr = dbPath.toNativeUtf8();
    final keyPtr = calloc<Uint8>(32);
    try {
      for (var i = 0; i < 32; i++) {
        keyPtr[i] = masterKeyBytes[i];
      }
      return fn(pathPtr, keyPtr, 32);
    } finally {
      for (var i = 0; i < 32; i++) {
        keyPtr[i] = 0;
      }
      calloc.free(keyPtr);
      calloc.free(pathPtr);
    }
  }

  void closeVault(int handle) {
    if (handle <= 0) return;
    _storageClose?.call(handle);
  }

  int putConfigsBatch(int handle, List<Map<String, dynamic>> items) {
    final fn = _putConfigsBatch;
    if (fn == null || handle <= 0 || items.isEmpty) return 0;
    final payloadPtr = jsonEncode(items).toNativeUtf8();
    try {
      return fn(handle, payloadPtr);
    } finally {
      calloc.free(payloadPtr);
    }
  }

  String? getConfigJson(int handle, String id) {
    final fn = _getConfig;
    if (fn == null || handle <= 0) return null;
    final idPtr = id.toNativeUtf8();
    try {
      return _takeString(fn(handle, idPtr));
    } finally {
      calloc.free(idPtr);
    }
  }

  String? getAllConfigsJson(int handle) {
    final fn = _getAllConfigs;
    if (fn == null || handle <= 0) return null;
    return _takeString(fn(handle));
  }

  bool deleteConfig(int handle, String id) {
    final fn = _deleteConfig;
    if (fn == null || handle <= 0) return false;
    final idPtr = id.toNativeUtf8();
    try {
      return fn(handle, idPtr) == 1;
    } finally {
      calloc.free(idPtr);
    }
  }

  bool setKv(int handle, String key, String value) {
    final fn = _setKv;
    if (fn == null || handle <= 0) return false;
    final kPtr = key.toNativeUtf8();
    final vPtr = value.toNativeUtf8();
    try {
      return fn(handle, kPtr, vPtr) == 1;
    } finally {
      calloc.free(kPtr);
      calloc.free(vPtr);
    }
  }

  String? getKv(int handle, String key) {
    final fn = _getKv;
    if (fn == null || handle <= 0) return null;
    final kPtr = key.toNativeUtf8();
    try {
      return _takeString(fn(handle, kPtr));
    } finally {
      calloc.free(kPtr);
    }
  }

  bool deleteKv(int handle, String key) {
    final fn = _deleteKv;
    if (fn == null || handle <= 0) return false;
    final kPtr = key.toNativeUtf8();
    try {
      return fn(handle, kPtr) == 1;
    } finally {
      calloc.free(kPtr);
    }
  }

  /// Returns all decrypted KV entries in the vault, or null if unavailable
  /// (e.g. older native DLL without `kryvnox_storage_get_all_kv`).
  Map<String, String>? getAllKv(int handle) {
    final fn = _getAllKv;
    if (fn == null || handle <= 0) return null;
    final raw = _takeString(fn(handle));
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return {
        for (final entry in decoded.entries)
          entry.key: entry.value?.toString() ?? '',
      };
    } catch (_) {
      return null;
    }
  }

  bool wipeVault(int handle) {
    final fn = _storageWipe;
    if (fn == null || handle <= 0) return false;
    return fn(handle) == 1;
  }

  /// Concurrently probes TCP endpoints in Rust/Tokio. Returns map of id -> pingMs (-1 if dead).
  Map<String, int> probeEndpoints(
    List<Map<String, dynamic>> targets, {
    int timeoutMs = 1500,
    int concurrency = 64,
  }) {
    final fn = _probeEndpoints;
    if (fn == null || targets.isEmpty) return const {};
    final targetsPtr = jsonEncode(targets).toNativeUtf8();
    try {
      final raw = _takeString(fn(targetsPtr, timeoutMs, concurrency));
      if (raw == null || raw.isEmpty) return const {};
      final list = jsonDecode(raw) as List<dynamic>;
      return {
        for (final item in list)
          if (item is Map<String, dynamic> && item['id'] is String)
            item['id'] as String: (item['pingMs'] as num?)?.toInt() ?? -1,
      };
    } finally {
      calloc.free(targetsPtr);
    }
  }

  /// Runs [probeEndpoints] in a background isolate so UI frames never block.
  Future<Map<String, int>> probeEndpointsAsync(
    List<Map<String, dynamic>> targets, {
    int timeoutMs = 1500,
    int concurrency = 64,
  }) async {
    if (_probeEndpoints == null || targets.isEmpty) return const {};
    final encodedTargets = jsonEncode(targets);
    return Isolate.run(() {
      final decoded = (jsonDecode(encodedTargets) as List<dynamic>)
          .whereType<Map<String, dynamic>>()
          .toList();
      return KryvnoxCoreFfi.instance.probeEndpoints(
        decoded,
        timeoutMs: timeoutMs,
        concurrency: concurrency,
      );
    });
  }

  /// Concurrent TLS throughput probe (Rust/rustls) run in a background
  /// isolate. Returns id -> Mbps, -1 when unreachable / TLS handshake failed.
  /// Whole-download budget is per-target [timeoutMs]; results are capped at
  /// 64 MB read per target.
  Future<Map<String, double>> probeSpeed(
    List<Map<String, dynamic>> targets, {
    int timeoutMs = 8000,
  }) async {
    if (_probeSpeed == null || targets.isEmpty) return const {};
    final copies = [
      for (final t in targets) {...t, 'timeout_ms': timeoutMs},
    ];
    final encodedTargets = jsonEncode(copies);
    return Isolate.run(() {
      final ffi = KryvnoxCoreFfi.instance;
      final fn = ffi._probeSpeed;
      if (fn == null) return const <String, double>{};
      final targetsPtr = encodedTargets.toNativeUtf8();
      try {
        final s = ffi._takeString(fn(targetsPtr));
        if (s == null || s.isEmpty) return const <String, double>{};
        final list = jsonDecode(s) as List<dynamic>;
        return {
          for (final item in list)
            if (item is Map<String, dynamic> && item['id'] is String)
              item['id'] as String:
                  (item['speedMbps'] as num?)?.toDouble() ?? -1.0,
        };
      } finally {
        calloc.free(targetsPtr);
      }
    });
  }

  bool isElevated() {
    final fn = _winIsElevated;
    if (fn == null) return false;
    return fn() == 1;
  }

  bool launchElevated(String exePath, String args) {
    final fn = _winLaunchElevated;
    if (fn == null) return false;
    final exePtr = exePath.toNativeUtf8();
    final argsPtr = args.toNativeUtf8();
    try {
      return fn(exePtr, argsPtr) == 1;
    } finally {
      calloc.free(exePtr);
      calloc.free(argsPtr);
    }
  }

  Map<String, int>? getTunStats(String alias) {
    final fn = _winGetTunStats;
    if (fn == null) return null;
    final aliasPtr = alias.toNativeUtf8();
    final rxPtr = calloc<Uint64>();
    final txPtr = calloc<Uint64>();
    try {
      if (fn(aliasPtr, rxPtr, txPtr) != 0) return null;
      return {'rxBytes': rxPtr.value, 'txBytes': txPtr.value};
    } finally {
      calloc.free(aliasPtr);
      calloc.free(rxPtr);
      calloc.free(txPtr);
    }
  }

  bool winKillSwitchEnable(String alias, String ipsCsv, bool blockIpv6) {
    final fn = _winKillSwitchEnable;
    if (fn == null) return false;
    final aliasPtr = alias.toNativeUtf8();
    final ipsPtr = ipsCsv.toNativeUtf8();
    try {
      return fn(aliasPtr, ipsPtr, blockIpv6 ? 1 : 0) == 0;
    } finally {
      calloc.free(aliasPtr);
      calloc.free(ipsPtr);
    }
  }

  bool winKillSwitchDisable() {
    final fn = _winKillSwitchDisable;
    if (fn == null) return false;
    return fn() == 0;
  }

  /// Wraps hex-encoded bytes using Windows DPAPI (current user scope).
  String? winDpapiProtectHex(String plainHex) {
    final fn = _winDpapiProtectHex;
    if (fn == null) return null;
    final ptr = plainHex.toNativeUtf8();
    try {
      return _takeString(fn(ptr));
    } finally {
      calloc.free(ptr);
    }
  }

  /// Unwraps hex-encoded DPAPI ciphertext produced by [winDpapiProtectHex].
  String? winDpapiUnprotectHex(String blobHex) {
    final fn = _winDpapiUnprotectHex;
    if (fn == null) return null;
    final ptr = blobHex.toNativeUtf8();
    try {
      return _takeString(fn(ptr));
    } finally {
      calloc.free(ptr);
    }
  }
}
