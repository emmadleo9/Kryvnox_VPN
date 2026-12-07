import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/services/crypto_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  CryptoService fresh() {
    final crypto = CryptoService.forTest()..seedForTest();
    CryptoService.instanceForTest = crypto;
    return crypto;
  }

  test('sealSync round-trips and openSync recovers plaintext', () {
    final crypto = fresh();
    const plaintext = 'vpn_config_test: uuid=abc, password=hunter2 🔐';
    final sealed = crypto.sealSync(plaintext);

    expect(CryptoService.isSealed(sealed), isTrue);
    expect(sealed.contains('hunter2'), isFalse, reason: 'no plaintext leak');
    expect(crypto.openSync(sealed), equals(plaintext));
  });

  test('tampered envelope fails integrity and returns null', () {
    final crypto = fresh();
    final sealed = crypto.sealSync('secret payload');

    // Flip one character of the ciphertext.
    final parts = sealed.split(':');
    final flipped = parts[2] == 'A' ? 'B' : 'A';
    final tampered = '${parts[0]}:${parts[1]}:$flipped${parts[2].substring(1)}';

    expect(crypto.openSync(tampered), isNull);
  });

  test("wrong key cannot decrypt another key's envelope", () {
    final first = fresh();
    final sealed = first.sealSync('my vpn credentials');

    final second = fresh();
    expect(second.openSync(sealed), isNull);
  });

  test('malformed envelopes return null instead of throwing', () {
    final crypto = fresh();
    expect(crypto.openSync(''), isNull);
    expect(crypto.openSync('KRYVNOX1'), isNull);
    expect(crypto.openSync('KRYVNOX1:abc'), isNull);
    expect(crypto.openSync('KRYVNOX1:!!:!!'), isNull);
    expect(crypto.openSync('OTHER1:abc:def'), isNull);
  });

  test('each seal produces a distinct ciphertext (random IV)', () {
    final crypto = fresh();
    final a = crypto.sealSync('same message');
    final b = crypto.sealSync('same message');
    expect(a, isNot(equals(b)));
  });
}
