import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/main.dart';

void main() {
  const pathProviderChannel =
      MethodChannel('plugins.flutter.io/path_provider');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
  });

  Future<void> pumpAt360dp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(720, 1513);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      pathProviderChannel,
      (call) async => throw PlatformException(
        code: 'STORAGE_UNAVAILABLE',
        message: 'Simulated storage failure',
      ),
    );
    await tester.pumpWidget(const KryvnoxApp());
    await tester.pumpAndSettle();
  }

  testWidgets('main UI does not overflow at 360dp', (tester) async {
    await pumpAt360dp(tester);

    expect(find.text('KRYVNOX VPN'), findsWidgets);
    final err = tester.takeException();
    expect(err, isNull, reason: 'layout exception at 360dp: $err');
  });

  testWidgets('settings sheet does not overflow at 360dp', (tester) async {
    await pumpAt360dp(tester);
    tester.takeException();

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    final err = tester.takeException();
    expect(err, isNull, reason: 'settings layout exception at 360dp: $err');
  });
}
