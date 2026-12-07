import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';

/// At-rest encryption for sensitive config files.
///
/// A per-install 256-bit AES key is generated with a CSPRNG and stored in
/// [FlutterSecureStorage], which on Android protects it with the Android
/// Keystore (EncryptedSharedPreferences / RSA-OAEP wrapping — non-exportable).
/// Every payload is sealed with AES-256-GCM:
///
///   KRYVNOX1:<base64(iv)>:<base64(ciphertext||gcmTag)>
///
/// The GCM authentication tag is verified on open, so tampering is detected
/// and reported instead of silently returning corrupted data.
class CryptoService {
  static CryptoService? _instance;
  static CryptoService get instance => _instance ??= CryptoService._();

  /// Test-only: swaps the singleton instance.
  static set instanceForTest(CryptoService? value) => _instance = value;

  static const String _magic = 'KRYVNOX1';
  static const int _ivLength = 12;
  static const int _keyBytes = 32;
  static const String _masterKeyName = 'kryvnox_master_key_v1';

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      keyCipherAlgorithm: KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
      storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding,
    ),
  );

  final Random _random = Random.secure();

  Uint8List? _masterKey;
  bool _initialized = false;

  CryptoService._();

  /// Test-only constructor bypassing secure storage.
  CryptoService.forTest() {
    _masterKey = null;
    _initialized = false;
  }

  /// Test-only: injects a deterministic per-instance key.
  void seedForTest() {
    final seed = List<int>.filled(_keyBytes, 0);
    for (var i = 0; i < _keyBytes; i++) {
      seed[i] = (_random.nextInt(256));
    }
    _masterKey = Uint8List.fromList(seed);
    _initialized = true;
  }

  /// Loads (or lazily creates) the master key. Safe to call repeatedly.
  Future<void> init() async {
    if (_initialized && _masterKey != null) return;
    var encoded = await _storage.read(key: _masterKeyName);
    if (encoded == null || encoded.isEmpty) {
      encoded = base64Encode(_randomBytes(_keyBytes));
      await _storage.write(key: _masterKeyName, value: encoded);
    }
    try {
      final keyBytes = base64Decode(encoded);
      if (keyBytes.length != _keyBytes) throw const FormatException('bad key');
      _masterKey = Uint8List.fromList(keyBytes);
      _initialized = true;
    } catch (_) {
      // Key material corrupted — rotate it and continue with a fresh key.
      // Previously sealed payloads will fail to open (integrity check) and
      // callers treat them as unreadable, which is the correct fallback.
      final fresh = base64Encode(_randomBytes(_keyBytes));
      await _storage.write(key: _masterKeyName, value: fresh);
      _masterKey = Uint8List.fromList(base64Decode(fresh));
      _initialized = true;
    }
  }

  /// Encrypts [plaintext]. Returns the sealed envelope string.
  String sealSync(String plaintext) {
    final master = _masterKey;
    if (master == null) throw StateError('CryptoService not initialised');
    final iv = _randomBytes(_ivLength);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(
        KeyParameter(master),
        16 * 8, // 128-bit MAC
        iv,
        Uint8List(0), // no AAD
      ));
    final encrypted = cipher.process(Uint8List.fromList(utf8.encode(plaintext)));
    return '$_magic:'
        '${base64Encode(iv)}:'
        '${base64Encode(encrypted)}';
  }

  /// Async alias for consistency with future async-only implementations.
  Future<String> seal(String plaintext) async => sealSync(plaintext);

  /// Decrypts an envelope from [seal].
  ///
  /// Returns null when the envelope is malformed, was produced with a
  /// different key, or the ciphertext was tampered with (GCM tag mismatch).
  String? openSync(String envelope) {
    final master = _masterKey;
    if (master == null) throw StateError('CryptoService not initialised');
    if (!envelope.startsWith('$_magic:')) return null;
    final parts = envelope.split(':');
    if (parts.length != 3) return null;
    try {
      final iv = base64Decode(parts[1]);
      if (iv.length != _ivLength) return null;
      final encrypted = base64Decode(parts[2]);
      if (encrypted.length <= 16) return null; // < 1 MAC
      final cipher = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(
          KeyParameter(master),
          16 * 8,
          iv,
          Uint8List(0),
        ));
      final clear = cipher.process(Uint8List.fromList(encrypted));
      return utf8.decode(clear, allowMalformed: false);
    } on InvalidCipherTextException {
      return null; // tampered / wrong key
    } catch (_) {
      return null; // malformed envelope
    }
  }

  /// Async alias for consistency with future async-only implementations.
  Future<String?> open(String envelope) async => openSync(envelope);

  /// Whether [stored] is a sealed envelope rather than legacy plaintext.
  static bool isSealed(String stored) => stored.startsWith('$_magic:');

  Uint8List _randomBytes(int n) {
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  void dispose() {
    _masterKey = null;
    _initialized = false;
  }
}
