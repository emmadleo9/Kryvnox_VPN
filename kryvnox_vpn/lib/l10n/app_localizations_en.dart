// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Kryvnox VPN';

  @override
  String get settings => 'Settings';

  @override
  String get connect => 'Connect';

  @override
  String get disconnect => 'Disconnect';

  @override
  String get automatic => 'Automatic';

  @override
  String get manual => 'Manual';

  @override
  String get threeHop => '3 Hop';

  @override
  String get publicPool => 'PUBLIC POOL';

  @override
  String get runLeakTest => 'Run leak test';

  @override
  String get leakTest => 'Leak Test';

  @override
  String get noLeaks => 'NO LEAKS';

  @override
  String get leakDetected => 'LEAK DETECTED';

  @override
  String get failedTunnelNotRouting => 'FAILED - TUNNEL NOT ROUTING';

  @override
  String get dns => 'DNS';

  @override
  String get webRtc => 'WebRTC';

  @override
  String get notTested => 'Not Tested';

  @override
  String get trafficStats => 'Traffic stats';

  @override
  String get connectFirstToSeeTraffic => 'Connect first to see traffic.';

  @override
  String get killSwitch => 'Kill switch (enforced)';

  @override
  String get killSwitchSubtitle =>
      'Blocks all network traffic if the VPN disconnects';

  @override
  String get doh => 'DNS over HTTPS (sing-box only)';

  @override
  String get dohSubtitle => 'WireGuard DNS remains controlled by its config';

  @override
  String get blockIpv6 => 'Block IPv6 (enforced)';

  @override
  String get blockIpv6Subtitle =>
      'IPv6 traffic is blocked when the VPN is active';

  @override
  String get accentColor => 'Accent color';

  @override
  String get accentColorSubtitle => 'Personalize the interface color scheme';

  @override
  String get language => 'Language';

  @override
  String get languageSubtitle => 'Interface language';

  @override
  String get splitTunneling => 'Split tunneling';

  @override
  String get splitTunnelingSubtitle => 'Choose which apps bypass the VPN';

  @override
  String get memoryClean => 'Memory clean';

  @override
  String get memoryCleanSubtitle => 'Clear app cache and free memory';

  @override
  String get rotateKeys => 'Rotate encryption keys';

  @override
  String get rotateKeysSubtitle =>
      'Re-seal all stored data under a fresh master key';

  @override
  String get clearAllData => 'Clear all data';

  @override
  String get clearAllDataSubtitle =>
      'Delete all configs, gateways, and settings';

  @override
  String get autoConnectOnBoot => 'Auto-connect on boot';

  @override
  String get autoConnectOnBootSubtitle =>
      'Restore the last manual tunnel after device restart';

  @override
  String get trustedApps => 'Trusted apps';

  @override
  String get forceHttps => 'Force HTTPS';

  @override
  String get stickyIp => 'Sticky IP';

  @override
  String get warningBanner => 'Warning Banner';

  @override
  String get connectSelectedVpn => 'Connect Selected VPN';

  @override
  String get autoPickBestServer => 'Auto-pick best server';

  @override
  String get exportCrashLogs => 'Export crash logs';

  @override
  String get darkModeText => 'Dark mode';

  @override
  String get darkModeSubtitle => 'Light theme available for daylight reading';

  @override
  String get stickyIpSubtitle =>
      'Keep the same egress IP for 30 minutes so banking and WhatsApp sessions survive rotation.';

  @override
  String get trustedAppsHeader => 'Trusted Apps (always bypass VPN)';

  @override
  String get trustedAppsExplanation =>
      'Package names that always route outside the VPN, separate from split-tunnel bypass/only rules.';

  @override
  String get killSwitchSubtitle2 =>
      'Blocks all network traffic if the VPN disconnects';

  @override
  String get dohSubtitle2 => 'WireGuard DNS remains controlled by its config';

  @override
  String get blockIpv6Subtitle2 =>
      'IPv6 traffic is blocked when the VPN is active';

  @override
  String get forceHttpsSubtitle =>
      'Fetch public pool configs only over HTTPS sources.';

  @override
  String get leakTestPill => 'LEAK TEST';

  @override
  String get debugPill => 'DEBUG';

  @override
  String get settingsPill => 'SETTINGS';

  @override
  String get publicPoolLabel => 'PUBLIC POOL';
}
