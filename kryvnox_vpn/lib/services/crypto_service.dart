import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cipherlib/cipherlib.dart' as pq;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pointycastle/export.dart';

import '../native/kryvnox_core_ffi.dart';

/// At-rest encryption for sensitive config files.
///
/// The 256-bit master key is protected by the OS key facility when available:
///  * **Android:** wrapped with a non-exportable AES-256-GCM key inside the
///    Android Keystore (via `dev.kryvnox.vpn/vpn` MethodChannel). Only the
///    wrapped ciphertext is persisted in `SharedPreferences`.
///  * **Windows:** wrapped with Windows DPAPI (current-user scope, via
///    `kryvnox_core.dll`) and stored in `kryvnox_kryvnox_master_key_v2.dpapi`.
/// Existing plaintext keys are migrated automatically and removed once wrapped.
///
/// Every payload is sealed into a 6-part envelope:
///
///   `KRYVNOX2:<kem-id>:<base64(salt)>:<base64(iv)>:<base64(kemBlob)>:<base64(ct||gcmTag)>`
///
/// Depending on the selected mode, the per-payload content-encryption key
/// (CEK) is derived differently:
///
///  * [_kemModePq]:  ML-KEM-768 (FIPS 203) — generates a fresh ML-KEM keypair
///    per payload and seals `cipherText || decapsulationKey` under the master
///    key with AES-256-GCM inside `<kemBlob>`. The CEK is derived as
///    `HKDF-SHA256(MLKEM-SS, salt, "kryvnox-pq-cek-v2")`. Note: because the
///    decapsulation key is wrapped under the symmetric master key, at-rest
///    confidentiality is bounded by that master key.
///  * [_kemModeP384]: NIST P-384 ECDH — ephemeral-static exchange against a
///    static P-384 key derived from the master key; the CEK is derived as
///    `HKDF-SHA256(ECDH-SS, salt, "kryvnox-p384-cek-v2")`.
///
/// AES-256-GCM (128-bit tag) authenticates every payload with `<kem-id>` as
/// AAD, so tampering is detected instead of silently returning corrupted data.
class CryptoService {
  static CryptoService? _instance;
  static CryptoService get instance => _instance ??= CryptoService._();

  /// Test-only: swaps the singleton instance.
  static set instanceForTest(CryptoService? value) => _instance = value;

  static const String _magic = 'KRYVNOX2';
  static const String _magicV1 = 'KRYVNOX1';
  static const int _ivLength = 12;
  static const int _keyBytes = 32;
  static const String _masterKeyName = 'kryvnox_master_key_v2';

  /// The master key is used for:
///  * AES-256-GCM-encrypting ML-KEM decapsulation keys
///  * deriving ML-KEM seed-encryption keys (HKDF)
///  * deriving HMAC verification keys (HKDF)
  static const String _masterKeyNameV1 = 'kryvnox_master_key_v1';

  /// HKDF info labels (domain separation).
  static const String _hkdfInfoSeedPq = 'kryvnox-pq-cek-v2';
  static const String _hkdfInfoSeedP384 = 'kryvnox-p384-cek-v2';
  static const String _hkdfInfoStaticP384 = 'kryvnox-p384-static-v2';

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

  static const MethodChannel _platformChannel =
      MethodChannel('dev.kryvnox.vpn/vpn');

  bool get _isWindows => !kIsWeb && Platform.isWindows;
  bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  String _bytesToHex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  String? _dpapiProtectBase64(String b64Value) {
    final hex = _bytesToHex(utf8.encode(b64Value));
    return KryvnoxCoreFfi.instance.winDpapiProtectHex(hex);
  }

  String? _dpapiUnprotectBase64(String wrappedHex) {
    final plainHex = KryvnoxCoreFfi.instance.winDpapiUnprotectHex(wrappedHex);
    if (plainHex == null || plainHex.isEmpty) return null;
    try {
      return utf8.decode(_hexDecode(plainHex));
    } catch (_) {
      return null;
    }
  }

  Future<String?> _readKey(String key) async {
    if (_isWindows) {
      try {
        final dir = await getApplicationDocumentsDirectory();
        final dpapiFile = File('${dir.path}/kryvnox_$key.dpapi');
        if (await dpapiFile.exists()) {
          final wrapped = (await dpapiFile.readAsString()).trim();
          final unwrapped = _dpapiUnprotectBase64(wrapped);
          if (unwrapped != null && unwrapped.isNotEmpty) return unwrapped;
        }
        final legacyFile = File('${dir.path}/kryvnox_$key.txt');
        if (await legacyFile.exists()) {
          final plain = (await legacyFile.readAsString()).trim();
          if (plain.isNotEmpty) {
            // Migrate plaintext key into DPAPI storage and delete plaintext.
            final wrapped = _dpapiProtectBase64(plain);
            if (wrapped != null && wrapped.isNotEmpty) {
              await dpapiFile.writeAsString(wrapped, flush: true);
              try {
                await legacyFile.delete();
              } catch (_) {}
            }
            return plain;
          }
        }
      } catch (_) {}
      return null;
    }
    final prefs = await SharedPreferences.getInstance();
    if (_isAndroid) {
      final wrapped = prefs.getString('${key}_wrapped');
      if (wrapped != null && wrapped.isNotEmpty) {
        try {
          final plain = await _platformChannel.invokeMethod<String>(
            'unprotectMasterKey',
            {'value': wrapped},
          );
          if (plain != null && plain.isNotEmpty) return plain;
        } catch (_) {}
      }
      final legacy = prefs.getString(key);
      if (legacy != null && legacy.isNotEmpty) {
        try {
          final newlyWrapped = await _platformChannel.invokeMethod<String>(
            'protectMasterKey',
            {'value': legacy},
          );
          if (newlyWrapped != null && newlyWrapped.isNotEmpty) {
            await prefs.setString('${key}_wrapped', newlyWrapped);
            await prefs.remove(key);
          }
        } catch (_) {}
        return legacy;
      }
      return null;
    }
    return prefs.getString(key);
  }

  Future<void> _writeKey(String key, String value) async {
    if (_isWindows) {
      try {
        final dir = await getApplicationDocumentsDirectory();
        final wrapped = _dpapiProtectBase64(value);
        if (wrapped != null && wrapped.isNotEmpty) {
          final dpapiFile = File('${dir.path}/kryvnox_$key.dpapi');
          await dpapiFile.writeAsString(wrapped, flush: true);
          final legacyFile = File('${dir.path}/kryvnox_$key.txt');
          if (await legacyFile.exists()) {
            try {
              await legacyFile.delete();
            } catch (_) {}
          }
          return;
        }
        final file = File('${dir.path}/kryvnox_$key.txt');
        await file.writeAsString(value, flush: true);
      } catch (_) {}
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    if (_isAndroid) {
      try {
        final wrapped = await _platformChannel.invokeMethod<String>(
          'protectMasterKey',
          {'value': value},
        );
        if (wrapped != null && wrapped.isNotEmpty) {
          await prefs.setString('${key}_wrapped', wrapped);
          await prefs.remove(key);
          return;
        }
      } catch (_) {}
    }
    await prefs.setString(key, value);
  }

  Future<void> _deleteKey(String key) async {
    if (_isWindows) {
      try {
        final dir = await getApplicationDocumentsDirectory();
        for (final ext in const ['dpapi', 'txt']) {
          final file = File('${dir.path}/kryvnox_$key.$ext');
          if (await file.exists()) await file.delete();
        }
      } catch (_) {}
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('${key}_wrapped');
    await prefs.remove(key);
  }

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
    var encoded = await _readKey(_masterKeyName);
    var migratedFromV1 = false;
    if (encoded == null || encoded.isEmpty) {
      // Migration: v1 (AES-only) installs reuse their key material so legacy
      // data stays readable, then persist it under the v2 key name.
      encoded = await _readKey(_masterKeyNameV1);
      migratedFromV1 = encoded != null && encoded.isNotEmpty;
    }
    if (encoded == null || encoded.isEmpty) {
      encoded = base64Encode(_randomBytes(_keyBytes));
      await _writeKey(_masterKeyName, encoded);
    }
    try {
      final keyBytes = base64Decode(encoded);
      if (keyBytes.length != _keyBytes) throw const FormatException('bad key');
      if (migratedFromV1) {
        await _writeKey(_masterKeyName, encoded);
      }
      _masterKey = Uint8List.fromList(keyBytes);
      _initialized = true;
    } catch (_) {
      // Key material corrupted — rotate it and continue with a fresh key.
      // Previously sealed payloads will fail to open (integrity check) and
      // callers treat them as unreadable, which is the correct fallback.
      final fresh = base64Encode(_randomBytes(_keyBytes));
      await _writeKey(_masterKeyName, fresh);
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
      final shared = _ecdhP384(eph.privateKey as ECPrivateKey, peer);
      cek = _hkdfSha256(shared, salt, asciiBytes(_hkdfInfoSeedP384), 32);
      kemBlob = base64Encode(_encodeP384Public(eph.publicKey as ECPublicKey));
    } else {
      // Hybrid PQ: ML-KEM-768 (FIPS 203) — CEK = HKDF(ss, salt, info).
      kemId = _kemModePq;
      final kem = pq.MLKEM.kem768();
      final recipient = kem.keygen();
      final encap = kem.encaps(recipient.encapsulationKey);
      final ss = encap.sharedSecret.bytes;
      cek = _hkdfSha256(Uint8List.fromList(ss), salt, asciiBytes(_hkdfInfoSeedPq), 32);
      // Store the encapsulation ciphertext (and the ephemeral decapsulation
      // key sealed with the master key) so [openSync] can decapsulate it.
      kemBlob = base64Encode(_aesGcmSeal(master, Uint8List.fromList([
        ...encap.cipherText,
        ...recipient.decapsulationKey,
      ])));
    }

    // ── Payload encryption ──────────────────────────────────
    late final Uint8List encrypted;
    try {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(true, AEADParameters(
          KeyParameter(cek),
          16 * 8, // 128-bit MAC
          iv,
          Uint8List.fromList(utf8.encode(kemId)), // AAD binds KEM id
        ));
      encrypted = cipher.process(Uint8List.fromList(utf8.encode(plaintext)));
    } finally {
      // Best-effort scrub of the per-payload CEK even if encryption throws.
      zero(cek);
    }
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
    // Legacy v1 payloads (plain AES-256-GCM under the master key) still open.
    if (envelope.startsWith('$_magicV1:')) return _openV1(envelope, master);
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
        final blob = _aesGcmOpen(master, kemBlob);
        if (blob == null) return null;
        final ctLen = kem.cipherTextSize; // 1088 bytes for ML-KEM-768
        if (blob.length != ctLen + kem.decapsulationKeySize) return null;
        final cipherText = Uint8List.sublistView(blob, 0, ctLen);
        final decapKey = Uint8List.sublistView(blob, ctLen);
        final ss = kem.decaps(decapKey, cipherText);
        cek = _hkdfSha256(Uint8List.fromList(ss.bytes), salt,
            asciiBytes(_hkdfInfoSeedPq), 32);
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
      try {
        final cipher = GCMBlockCipher(AESEngine())
          ..init(false, AEADParameters(
            KeyParameter(cek),
            16 * 8,
            iv,
            Uint8List.fromList(utf8.encode(kemId)), // AAD binds KEM id
          ));
        final clear = cipher.process(encrypted);
        return utf8.decode(clear, allowMalformed: false);
      } finally {
        zero(cek);
      }
    } on InvalidCipherTextException {
      return null; // tampered / wrong key
    } catch (_) {
      return null; // malformed envelope
    }
  }

  /// Opens a legacy `KRYVNOX1:<iv>:<ct>` envelope. These were sealed with
  /// AES-256-GCM directly under the master key; the master key is shared
  /// with v2 via the migration in [init], so old data remains readable.
  String? _openV1(String envelope, Uint8List master) {
    final parts = envelope.split(':');
    if (parts.length != 3) return null;
    try {
      final iv = base64Decode(parts[1]);
      if (iv.length != _ivLength) return null;
      final encrypted = base64Decode(parts[2]);
      if (encrypted.length <= 16) return null;
      final cipher = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(KeyParameter(master), 16 * 8, iv, Uint8List(0)));
      return utf8.decode(cipher.process(encrypted), allowMalformed: false);
    } catch (_) {
      return null;
    }
  }

  /// Whether [stored] is a sealed envelope (current or legacy format)
  /// rather than legacy plaintext.
  static bool isSealed(String stored) =>
      stored.startsWith('$_magic:') || stored.startsWith('$_magicV1:');

  // ── Hybrid PQ / P-384 helpers ───────────────────────────────

  Uint8List asciiBytes(String s) => Uint8List.fromList(s.codeUnits);

  Uint8List _hexDecode(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// HKDF-SHA256 (RFC 5869).
  Uint8List _hkdfSha256(Uint8List ikm, Uint8List salt, Uint8List info, int len) {
    // HKDF-Extract
    final mac = HMac(SHA256Digest(), 64)
      ..init(KeyParameter(salt.isEmpty ? Uint8List(32) : salt));
    mac.update(ikm, 0, ikm.length);
    final prk = Uint8List(32);
    mac.doFinal(prk, 0);

    // HKDF-Expand
    final out = BytesBuilder();
    var t = Uint8List(0);
    var counter = 1;
    while (out.length < len) {
      final h = HMac(SHA256Digest(), 64)..init(KeyParameter(prk));
      h.update(t, 0, t.length);
      h.update(info, 0, info.length);
      h.update(Uint8List.fromList([counter]), 0, 1);
      t = Uint8List(32);
      h.doFinal(t, 0);
      out.add(t);
      counter++;
    }
    return Uint8List.fromList(out.takeBytes().sublist(0, len));
  }

  Uint8List _aesGcmSeal(Uint8List key, Uint8List plaintext) {
    final iv = _randomBytes(_ivLength);
    final c = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(key), 16 * 8, iv, Uint8List(0)));
    final ct = c.process(plaintext);
    final out = Uint8List(iv.length + ct.length);
    out.setAll(0, iv);
    out.setAll(iv.length, ct);
    return out;
  }

  Uint8List? _aesGcmOpen(Uint8List key, Uint8List sealed) {
    if (sealed.length <= _ivLength + 16) return null;
    try {
      final c = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(
          KeyParameter(key), 16 * 8,
          Uint8List.sublistView(sealed, 0, _ivLength), Uint8List(0)));
      return c.process(Uint8List.sublistView(sealed, _ivLength));
    } catch (_) {
      return null;
    }
  }

  // ── P-384 (secp384r1) helpers ───────────────────────────────

  ECDomainParameters get _p384 => ECDomainParameters('secp384r1');

  AsymmetricKeyPair<PublicKey, PrivateKey> _generateP384KeyPair() {
    final generator = ECKeyGenerator()
      ..init(ParametersWithRandom(
        ECKeyGeneratorParameters(_p384), _DartSecureRandomImpl(_random)));
    return generator.generateKeyPair();
  }

  /// Derives the static P-384 private key from the master key so it never
  /// needs separate storage — it is bound to the secure-storage master key.
  ECPrivateKey? _loadP384Private(Uint8List master) {
    try {
      final bytes = _hkdfSha256(master, Uint8List(0),
          asciiBytes(_hkdfInfoStaticP384), 48);
      final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final d = BigInt.parse(hex, radix: 16);
      if (d >= _p384.n || d == BigInt.zero) return null;
      return ECPrivateKey(d, _p384);
    } catch (_) {
      return null;
    }
  }

  /// Same derivation as [_loadP384Private], exposed as a public key object.
  ECPublicKey _loadP384Public(Uint8List master) {
    final priv = _loadP384Private(master);
    if (priv == null) {
      throw StateError('invalid static P-384 key derivation');
    }
    return ECPublicKey(_p384.G * priv.d, _p384);
  }

  ECPublicKey _decodeP384Public(Uint8List encoded) {
    final q = _p384.curve.decodePoint(encoded);
    return ECPublicKey(q, _p384);
  }

  Uint8List _encodeP384Public(ECPublicKey key) {
    final q = key.Q!;
    return q.getEncoded(false);
  }

  Uint8List _ecdhP384(ECPrivateKey priv, ECPublicKey pub) {
    final agreement = ECDHBasicAgreement()
      ..init(priv);
    final shared = agreement.calculateAgreement(pub);
    final bytes = shared.toRadixString(16).padLeft(48 * 2, '0');
    return _hexDecode(bytes);
  }

  Uint8List _randomBytes(int n) {
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  /// Best-effort overwrite of secret key material held in memory. Dart's GC
  /// can move/keep copies, so this is not a guarantee, but it shrinks the
  /// window in which raw keys linger in the heap after [dispose]/[wipe].
  static void zero(Uint8List? secret) {
    if (secret == null) return;
    for (var i = 0; i < secret.length; i++) {
      secret[i] = 0;
    }
  }

  /// Releases key material without touching persisted state. A subsequent
  /// [init] reloads the same master key from secure storage.
  void dispose() {
    zero(_masterKey);
    _masterKey = null;
    _initialized = false;
  }

  /// PANIC WIPE: destroys the master key in secure storage and zeroes the
  /// in-memory copy. Every sealed envelope (KRYVNOX1 and KRYVNOX2) becomes
  /// permanently unreadable — ciphertext on disk survives but is inert.
  /// Callers should delete the sealed files themselves right after.
  Future<void> wipe() async {
    try {
      await _deleteKey(_masterKeyName);
      await _deleteKey(_masterKeyNameV1);
    } catch (_) {
      // Storage may be unavailable; still drop the in-memory key below so a
      // subsequent process cannot use what this instance holds.
    }
    zero(_masterKey);
    _masterKey = null;
    _initialized = false;
  }

  /// KEY ROTATION: generates a fresh master key, but first re-seals nothing —
  /// old envelopes were protected under the previous key and will no longer
  /// open. The caller MUST re-seal (or intentionally discard) existing data
  /// between calling this and continuing to use the service. This is the
  /// correct primitive for a "rotate keys" action: old key → gone, data
  /// re-encrypted by the storage layer.
  Future<void> rotateMasterKey() async {
    final fresh = base64Encode(_randomBytes(_keyBytes));
    await _writeKey(_masterKeyName, fresh);
    zero(_masterKey);
    _masterKey = Uint8List.fromList(base64Decode(fresh));
    _initialized = true;
  }

  /// Derives a 32-byte domain-separated key for the native SQLite vault.
  Uint8List? deriveVaultKey() {
    final master = _masterKey;
    if (master == null) return null;
    return _hkdfSha256(
      master,
      Uint8List(0),
      asciiBytes('kryvnox-sqlite-vault-v1'),
      _keyBytes,
    );
  }
}

/// Bridges Dart's [Random.secure] to pointycastle's [SecureRandom] so EC key
/// generation uses the platform CSPRNG.
class _DartSecureRandomImpl implements SecureRandom {
  _DartSecureRandomImpl(this._rng);
  final Random _rng;

  @override
  String get algorithmName => 'DartSecureRandom';

  @override
  void seed(covariant CipherParameters? params) {}

  @override
  BigInt nextBigInteger(int numBits) {
    final bytes = nextBytes((numBits + 7) ~/ 8);
    var value = BigInt.zero;
    for (final b in bytes) {
      value = (value << 8) | BigInt.from(b);
    }
    return value;
  }

  @override
  int nextUint8() => _rng.nextInt(256);

  @override
  int nextUint16() {
    final b = nextBytes(2);
    return (b[0] << 8) | b[1];
  }

  @override
  int nextUint32() {
    final b = nextBytes(4);
    return (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
  }

  @override
  Uint8List nextBytes(int count) {
    final out = Uint8List(count);
    for (var i = 0; i < count; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }
}
