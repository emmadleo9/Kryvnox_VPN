import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/main.dart';
import 'package:kryvnox_vpn/native/vpn_daemon_bridge.dart';

void main() {
  const pathProviderChannel =
      MethodChannel('plugins.flutter.io/path_provider');

  setUp(() {
    VpnDaemonBridge.disableAutoConnectForTest = true;
  });

  tearDown(() {
    VpnDaemonBridge.disableAutoConnectForTest = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
  });

  Future<void> pumpAt1280x720(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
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

  testWidgets('main UI does not overflow at 1280x720', (tester) async {
    await pumpAt1280x720(tester);

    expect(find.text('KRYVNOX VPN'), findsWidgets);
    final err = tester.takeException();
    expect(err, isNull, reason: 'layout exception at 1280x720: $err');
  });

  testWidgets('settings sheet does not overflow at 1280x720', (tester) async {
    await pumpAt1280x720(tester);
    tester.takeException();

    await tester.tap(find.text('SETTINGS'));
    await tester.pumpAndSettle();

    final err = tester.takeException();
    expect(err, isNull, reason: 'settings layout exception at 1280x720: $err');
  });
}
