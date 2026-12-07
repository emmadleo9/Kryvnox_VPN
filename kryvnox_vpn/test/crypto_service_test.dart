import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/services/crypto_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  CryptoService freshCrypto() {
    final crypto = CryptoService.instanceForTest = CryptoService.forTest();
    crypto.seedForTest();
    return crypto;
  }

  test('sealSync round-trips and openSync recovers plaintext (hybrid PQ)', () {
    final crypto = freshCrypto();
    expect(CryptoService.hybridPqEnabled, isTrue);
    const plaintext = 'vpn_config_test: uuid=abc, password=hunter2 🔐';
    final sealed = crypto.sealSync(plaintext);

    expect(CryptoService.isSealed(sealed), isTrue);
    expect(sealed.startsWith('KRYVNOX2:pq:'), isTrue);
    expect(sealed.contains('hunter2'), isFalse, reason: 'no plaintext leak');
    expect(crypto.openSync(sealed), equals(plaintext));
  });

  test('P-384 mode round-trips and the envelope identifies itself', () {
    CryptoService.setKemMode('p384');
    final crypto = freshCrypto();
    const plaintext = 'p384_payload: secret=🌞';
    final sealed = crypto.sealSync(plaintext);
    expect(sealed.startsWith('KRYVNOX2:p384:'), isTrue);
    expect(crypto.openSync(sealed), equals(plaintext));

    // A payload sealed under P-384 still opens while the mode is P-384 ...
    CryptoService.setKemMode('pq');
    // ... and also after switching mode, because the KEM id is read from
    // the envelope itself rather than the current setting.
    expect(crypto.openSync(sealed), equals(plaintext));
  });

  test('tampered envelope fails integrity and returns null (PQ)', () {
    final crypto = freshCrypto();
    final sealed = crypto.sealSync('secret payload');

    // Flip one character of the ciphertext segment.
    final parts = sealed.split(':');
    final flipped = parts[5] == 'A' ? 'B' : 'A';
    final tampered =
        '${parts.take(5).join(':')}:$flipped${parts[5].substring(1)}';

    expect(crypto.openSync(tampered), isNull);
  });

  test('tampered envelope fails integrity and returns null (P-384)', () {
    CryptoService.setKemMode('p384');
    final crypto = freshCrypto();
    final sealed = crypto.sealSync('secret payload');

    final parts = sealed.split(':');
    final flipped = parts[5] == 'A' ? 'B' : 'A';
    final tampered =
        '${parts.take(5).join(':')}:$flipped${parts[5].substring(1)}';

    expect(crypto.openSync(tampered), isNull);
    CryptoService.setKemMode('pq');
  });

  test('wrong key cannot decrypt another key\'s envelope', () {
    final first = freshCrypto();
    final sealed = first.sealSync('my vpn credentials');

    final second = freshCrypto();
    expect(second.openSync(sealed), isNull);
  });

  test('malformed envelopes return null instead of throwing', () {
    final crypto = freshCrypto();
    expect(crypto.openSync(''), isNull);
    expect(crypto.openSync('KRYVNOX2'), isNull);
    expect(crypto.openSync('KRYVNOX2:pq'), isNull);
    expect(crypto.openSync('KRYVNOX2:pq:!!:!!:!!:!!'), isNull);
    expect(crypto.openSync('OTHER1:pq:aa:bb:cc:dd'), isNull);
    expect(crypto.openSync('KRYVNOX2:unknownkem:aa:bb:cc:dd'), isNull);
  });

  test('each seal produces a distinct ciphertext (random IV/KEM)', () {
    final crypto = freshCrypto();
    final a = crypto.sealSync('same message');
    final b = crypto.sealSync('same message');
    expect(a, isNot(equals(b)));
  });

  test('P-384 shared secret matches recipient-side derivation', () {
    CryptoService.setKemMode('p384');
    final crypto = freshCrypto();
    final sealed = crypto.sealSync('cross-check');
    expect(crypto.openSync(sealed), equals('cross-check'));
    CryptoService.setKemMode('pq');
  });
}

  test('envelope magic strings are owned only by crypto_service.dart', () {
    // Envelope parsing must stay single-sourced: if any other file matches
    // 'KRYVNOX' directly, the legacy/KRYVNOX2 paths will silently drift.
    final libDir = Directory('lib');
    final offenders = <String>[];
    for (final entity in libDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.replaceAll('\\', '/').endsWith('services/crypto_service.dart')) {
        continue;
      }
      final content = entity.readAsStringSync();
      if (content.contains('KRYVNOX1') || content.contains('KRYVNOX2')) {
        offenders.add(entity.path);
      }
    }
    expect(offenders, isEmpty,
        reason: 'envelope magic strings must only appear in crypto_service');
  });

  test('wipe() destroys the master key and makes envelopes unreadable', () async {
    final crypto = freshCrypto();
    final sealed = crypto.sealSync('pre-wipe data');
    expect(crypto.openSync(sealed), equals('pre-wipe data'));

    await crypto.wipe();
    expect(crypto._masterKey, isNull);
    expect(crypto._initialized, isFalse);
    // Re-sealing after wipe requires re-init (state was dropped).
    expect(() => crypto.sealSync('x'),
        throwsA(isA<StateError>()));
  });

  test('zero() overwrites the buffer contents', () {
    final buf = Uint8List.fromList([1, 2, 3, 4, 5]);
    CryptoService.zero(buf);
    expect(buf.every((b) => b == 0), isTrue);
    expect(CryptoService.zero(null), returnsNormally);
  });
}
