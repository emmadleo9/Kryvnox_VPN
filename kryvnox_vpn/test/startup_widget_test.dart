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

  testWidgets(
      'KryvnoxApp renders main UI on first frame even if storage init fails',
      (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      pathProviderChannel,
      (call) async => throw PlatformException(
        code: 'STORAGE_UNAVAILABLE',
        message: 'Simulated storage failure',
      ),
    );

    // App minimum window is 1280x720; set the surface BEFORE the first frame
    // so the two-panel layout is measured at its intended size.
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const KryvnoxApp());

    // First frame must render immediately without blocking on storage init.
    expect(find.text('KRYVNOX VPN'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);

    await tester.pumpAndSettle();

    expect(find.text('CONNECT'), findsOneWidget);

    // The storage error is no longer inline (it would shift the layout);
    // it surfaces as a red toast/SnackBar. Wait for the async init and the
    // post-frame toast to appear, then assert the message is visible.
    for (var i = 0; i < 10 && find.textContaining('Storage initialization failed:').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      find.textContaining('Storage initialization failed:'),
      findsOneWidget,
    );
  });
}
