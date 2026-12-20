// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Hindi (`hi`).
class AppLocalizationsHi extends AppLocalizations {
  AppLocalizationsHi([String locale = 'hi']) : super(locale);

  @override
  String get appTitle => 'Kryvnox VPN';

  @override
  String get settings => 'सेटिंग्स';

  @override
  String get connect => 'कनेक्ट';

  @override
  String get disconnect => 'डिस्कनेक्ट';

  @override
  String get automatic => 'स्वचालित';

  @override
  String get manual => 'मैनुअल';

  @override
  String get threeHop => '3 हॉप';

  @override
  String get publicPool => 'पब्लिक पूल';

  @override
  String get runLeakTest => 'लीक टेस्ट चलाएं';

  @override
  String get leakTest => 'लीक टेस्ट';

  @override
  String get noLeaks => 'कोई लीक नहीं';

  @override
  String get leakDetected => 'लीक मिला';

  @override
  String get failedTunnelNotRouting => 'विफल - टनल रूटिंग नहीं';

  @override
  String get dns => 'DNS';

  @override
  String get webRtc => 'WebRTC';

  @override
  String get notTested => 'टेस्ट नहीं हुआ';

  @override
  String get trafficStats => 'ट्रैफिक आंकड़े';

  @override
  String get connectFirstToSeeTraffic =>
      'ट्रैफिक देखने के लिए पहले कनेक्ट करें।';

  @override
  String get killSwitch => 'किल स्विच (लागू)';

  @override
  String get killSwitchSubtitle =>
      'VPN डिस्कनेक्ट होने पर सभी ट्रैफिक ब्लॉक करें';

  @override
  String get doh => 'DNS over HTTPS (केवल sing-box)';

  @override
  String get dohSubtitle => 'WireGuard DNS अपने कॉन्फिग से नियंत्रित होता है';

  @override
  String get blockIpv6 => 'IPv6 ब्लॉक करें (लागू)';

  @override
  String get blockIpv6Subtitle =>
      'VPN सक्रिय होने पर IPv6 ट्रैफिक ब्लॉक होता है';

  @override
  String get accentColor => 'एक्सेंट रंग';

  @override
  String get accentColorSubtitle => 'इंटरफेस रंग वैयक्तिकृत करें';

  @override
  String get language => 'भाषा';

  @override
  String get languageSubtitle => 'इंटरफेस भाषा';

  @override
  String get splitTunneling => 'स्प्लिट टनलिंग';

  @override
  String get splitTunnelingSubtitle => 'चुनिंदा ऐप्स को VPN से बाहर रखें';

  @override
  String get memoryClean => 'मेमोरी क्लीन';

  @override
  String get memoryCleanSubtitle => 'ऐप कैश और मेमोरी साफ करें';

  @override
  String get rotateKeys => 'एन्क्रिप्शन की रोटेट करें';

  @override
  String get rotateKeysSubtitle => 'सभी डेटा नई मास्टर की से फिर से सील करें';

  @override
  String get clearAllData => 'सभी डेटा साफ करें';

  @override
  String get clearAllDataSubtitle => 'सभी कॉन्फिग्स, गेटवे और सेटिंग्स हटाएं';

  @override
  String get autoConnectOnBoot => 'बूट पर ऑटो-कनेक्ट';

  @override
  String get autoConnectOnBootSubtitle =>
      'डिवाइस रीस्टार्ट के बाद अंतिम टनल बहाल करें';

  @override
  String get trustedApps => 'विश्वसनीय ऐप्स';

  @override
  String get forceHttps => 'Force HTTPS';

  @override
  String get stickyIp => 'स्टिकी IP';

  @override
  String get warningBanner => 'वार्निंग बैनर';

  @override
  String get connectSelectedVpn => 'चुना हुआ VPN कनेक्ट करें';

  @override
  String get autoPickBestServer => 'सर्वश्रेष्ठ सर्वर ऑटो-पिक करें';

  @override
  String get exportCrashLogs => 'क्रैश लॉग्स एक्सपोर्ट करें';

  @override
  String get darkModeText => '????? ???';

  @override
  String get darkModeSubtitle => '??? ??? ????? ?? ??? ???? ??? ??????';

  @override
  String get stickyIpSubtitle =>
      '??????? ?? WhatsApp ?????? ?? ???? ???? ?? ??? 30 ???? ?? ??? ????? IP ?????';

  @override
  String get trustedAppsHeader => '????????? ???? (????? VPN ?? ????)';

  @override
  String get trustedAppsExplanation =>
      '????? ??? ?? ????? VPN ?? ???? ??? ???? ???, ???????-??? ?????? ?? ????';

  @override
  String get killSwitchSubtitle2 =>
      'VPN ?????????? ???? ?? ??? ??????? ???????? ????? ???? ??';

  @override
  String get dohSubtitle2 =>
      'WireGuard DNS ???? ???????? ?????? ????????? ???? ??';

  @override
  String get blockIpv6Subtitle2 =>
      'VPN ?????? ???? ?? IPv6 ???????? ????? ?? ???? ??';

  @override
  String get forceHttpsSubtitle =>
      '?????? ??? ???????? ???? HTTPS ??????? ?? ??????? ?????';

  @override
  String get leakTestPill => '??? ?????';

  @override
  String get debugPill => '????';

  @override
  String get settingsPill => '????????';

  @override
  String get publicPoolLabel => '?????? ???';
}
