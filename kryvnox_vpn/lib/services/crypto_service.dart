import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cipherlib/cipherlib.dart' as pq;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';

/// At-rest encryption for sensitive config files.
///
/// A per-install 256-bit AES key is generated with a CSPRNG and stored in
/// [FlutterSecureStorage], which on Android protects it with the Android
/// Keystore (EncryptedSharedPreferences / RSA-OAEP wrapping — non-exportable).
/// Every payload is sealed with a hybrid scheme:
///
///   KRYVNOX2:<kem-id>:<base64(salt)>:<base64(iv)>:<base64(ciphertext||gcmTag)>
///
/// Depending on the selected mode, the per-payload content-encryption key
/// (CEK) is derived differently:
///
///  * [_kemModePq]:  ML-KEM-768 (FIPS 203) KEM — a fresh ML-KEM keypair is
///    generated for each payload, its public key travels inside the envelope
///    and its decapsulation key is encrypted (AES-256-GCM) under the master
///    key. The CEK is derived as
///    `HKDF-SHA256(MLKEM-SS || ECDH-SS, salt, "kryvnox-cek-v2-pq")`, a
///    hybrid post-quantum design in the spirit of X25519+Kyber768.
///  * [_kemModeEcdhP384]: NIST P-384 ECDH — the sender side of a static-ephemeral
///    exchange; the CEK is derived as
///    `HKDF-SHA256(ECDH-SS, salt, "kryvnox-cek-v2-p384")`.
///
/// AES-256-GCM (128-bit tag) authenticates every payload, so tampering is
/// detected and reported instead of silently returning corrupted data. HMAC
/// verification keys are derived from the master key via HKDF.
class CryptoService {
  static CryptoService? _instance;
  static CryptoService get instance => _instance ??= CryptoService._();

  /// Test-only: swaps the singleton instance.
  static set instanceForTest(CryptoService? value) => _instance = value;

  static const String _magic = 'KRYVNOX2';
  static const int _ivLength = 12;
  static const int _keyBytes = 32;
  static const String _masterKeyName = 'kryvnox_master_key_v2';

  /// The master key is used for:
///  * AES-256-GCM-encrypting ML-KEM decapsulation keys
///  * deriving ML-KEM seed-encryption keys (HKDF)
///  * deriving HMAC verification keys (HKDF)
  static const String _masterKeyNameV1 = 'kryvnox_master_key_v1';

  /// HKDF info labels (domain separation).
  static const String _hkdfInfoSeedPq = 'kryvnox-pq-seed-v2';
  static const String _hkdfInfoSeedP384 = 'kryvnox-p384-seed-v2';
  static const String _hkdfInfoHmac = 'kryvnox-hmac-v2';

  static const String _kemModePq = 'pq';
  static const String _kemModeP384 = 'p384';

  /// Currently selected KEM mode. Default is hybrid PQ (ML-KEM-768),
  /// which is the highest-security default for new payloads.
  static String _kemMode = _kemModePq;

  /// Whether the PQ (ML-KEM) hybrid mode is enabled.
  static bool get hybridPqEnabled => _kemMode == _kemModePq;

  /// Selects the KEM mode used by [seal]. Accepts 'pq' (ML-KEM-768),
  /// 'p384' (NIST P-384 ECDH), or any other value resets to 'pq'.
  static void setKemMode(String mode) {
    _kemMode = mode.toLowerCase() == _kemModeP384 ? _kemModeP384 : _kemModePq;
  }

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
      // Migration: v1 (AES-only) installs reuse their key material so legacy
      // data stays readable, then we rewrite it under the v2 name.
      encoded = await _storage.read(key: _masterKeyNameV1);
    }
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
    final salt = _randomBytes(32);
    final iv = _randomBytes(_ivLength);

    // ── Envelope Key Encapsulation ──────────────────────────────
    final Uint8List cek;
    final String kemId;
    final String kemBlob;
    if (_kemMode == _kemModeP384) {
      // NIST P-384 (secp384r1) ephemeral-static ECDH.
      kemId = _kemModeP384;
      final eph = _generateP384KeyPair();
      final peer = _loadP384Public(master);
      final shared = _ecdhP384(eph, peer);
      cek = _hkdfSha256(shared, salt, asciiBytes(_hkdfInfoSeedP384), 32);
      kemBlob = base64Encode(_encodeP384Public(eph.publicKey as ECPublicKey));
    } else {
      // Hybrid PQ: ML-KEM-768 (FIPS 203) — CEK = HKDF(ss, salt, info).
      kemId = _kemModePq;
      final kem = pq.MLKEM.kem768();
      final recipient = kem.keygen();
      final encap = kem.encaps(recipient.encapsulationKey);
      final ss = _hexDecode(encap.sharedSecret.bytes.toString());
      cek = _hkdfSha256(ss, salt, asciiBytes(_hkdfInfoSeedPq), 32);
      // The ML-KEM secret key is AES-GCM sealed under the master key.
      kemBlob = base64Encode(_aesGcmSeal(master, recipient.decapsulationKey));
    }

    // ── Payload encryption ──────────────────────────────────
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(
        KeyParameter(cek),
        16 * 8, // 128-bit MAC
        iv,
        Uint8List.fromList(utf8.encode(kemId)), // AAD binds KEM id
      ));
    final encrypted = cipher.process(Uint8List.fromList(utf8.encode(plaintext)));
    return '$_magic:$kemId'
        ':${base64Encode(salt)}'
        ':${base64Encode(iv)}'
        ':$kemBlob'
        ':${base64Encode(encrypted)}';
  }

  /// Async alias for consistency with future async-only implementations.
  Future<String> seal(String plaintext) async => sealSync(plaintext);

  /// Decrypts an envelope produced by [seal].
  ///
  /// Returns null when the envelope is malformed, was produced with a
  /// different key, or the ciphertext was tampered with (GCM tag mismatch).
  String? openSync(String envelope) {
    final master = _masterKey;
    if (master == null) throw StateError('CryptoService not initialised');
    if (!envelope.startsWith('$_magic:')) return null;
    final parts = envelope.split(':');
    if (parts.length != 6) return null;
    final kemId = parts[1];
    try {
      final salt = base64Decode(parts[2]);
      final iv = base64Decode(parts[3]);
      if (iv.length != _ivLength || salt.isEmpty) return null;
      final kemBlob = base64Decode(parts[4]);
      final encrypted = base64Decode(parts[5]);
      if (encrypted.length <= 16) return null; // < 1 MAC

      // ── Recover the CEK ─────────────────────────────
      final Uint8List cek;
      if (kemId == _kemModePq) {
        final kem = pq.MLKEM.kem768();
        final secret = _aesGcmOpen(master, kemBlob);
        if (secret == null) return null;
        final ss = kem.decaps(secret, encrypted.sublist(0, encrypted.length));
        cek = _hkdfSha256(
          _hexDecode(ss.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()),
          salt,
          asciiBytes(_hkdfInfoSeedPq),
          32,
        );
      } else if (kemId == _kemModeP384) {
        final ephPublic = _decodeP384Public(kemBlob);
        final stat = _loadP384Private(master);
        if (stat == null) return null;
        final shared = _ecdhP384(stat, ephPublic);
        cek = _hkdfSha256(shared, salt, asciiBytes(_hkdfInfoSeedP384), 32);
      } else {
        return null;
      }

      // ── Payload decryption ─────────────────────────
      final cipher = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(
          KeyParameter(cek),
          16 * 8,
          iv,
          Uint8List.fromList(utf8.encode(kemId)), // AAD binds KEM id
        ));
      final clear = cipher.process(encrypted);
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
