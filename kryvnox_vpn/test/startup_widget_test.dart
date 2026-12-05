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

    await tester.pumpWidget(const KryvnoxApp());

    // First frame must render immediately without blocking on storage init.
    expect(find.text('KRYVNOX VPN'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);

    await tester.pumpAndSettle();

    expect(find.text('CONNECT'), findsOneWidget);
    expect(
      find.textContaining('Storage initialization failed:'),
      findsOneWidget,
    );
  });
}
