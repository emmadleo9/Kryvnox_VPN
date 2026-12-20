// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Urdu (`ur`).
class AppLocalizationsUr extends AppLocalizations {
  AppLocalizationsUr([String locale = 'ur']) : super(locale);

  @override
  String get appTitle => 'Kryvnox VPN';

  @override
  String get settings => 'ترتیبات';

  @override
  String get connect => 'کنیکٹ';

  @override
  String get disconnect => 'ڈسکنیکٹ';

  @override
  String get automatic => 'خودکار';

  @override
  String get manual => 'دستی';

  @override
  String get threeHop => '3 ہاپ';

  @override
  String get publicPool => 'پبلک پول';

  @override
  String get runLeakTest => 'لیک ٹیسٹ چلائیں';

  @override
  String get leakTest => 'لیک ٹیسٹ';

  @override
  String get noLeaks => 'کوئی لیک نہیں';

  @override
  String get leakDetected => 'لیک ملا';

  @override
  String get failedTunnelNotRouting => 'ناکام - ٹنل روٹنگ نہیں';

  @override
  String get dns => 'DNS';

  @override
  String get webRtc => 'WebRTC';

  @override
  String get notTested => 'ٹیسٹ نہیں ہوا';

  @override
  String get trafficStats => 'ٹریفک اعداد';

  @override
  String get connectFirstToSeeTraffic => 'ٹریفک دیکھنے کے لیے پہلے کنیکٹ کریں۔';

  @override
  String get killSwitch => 'کل سوئچ (�نفوسڈ)';

  @override
  String get killSwitchSubtitle => 'VPN ڈسکنیکٹ ہونے پر تمام ٹریفک بلاک کریں';

  @override
  String get doh => 'DNS over HTTPS (صرف sing-box)';

  @override
  String get dohSubtitle => 'WireGuard DNS اپنے کنفگ سے کنٹرول ہوتا ہے';

  @override
  String get blockIpv6 => 'IPv6 بلاک کریں (انفورسڈ)';

  @override
  String get blockIpv6Subtitle => 'VPN فعال ہونے پر IPv6 ٹریفک بلاک ہوتا ہے';

  @override
  String get accentColor => 'ایکسینٹ رنگ';

  @override
  String get accentColorSubtitle => 'انٹرفیس کا رنگ شخصی بنائیں';

  @override
  String get language => 'زبان';

  @override
  String get languageSubtitle => 'انٹرفیس کی زبان';

  @override
  String get splitTunneling => 'اسپلٹ ٹنلنگ';

  @override
  String get splitTunnelingSubtitle => 'منتخب ایپس کو VPN سے باہر رکھیں';

  @override
  String get memoryClean => 'میموری کلین';

  @override
  String get memoryCleanSubtitle => 'ایپ کیش اور میموری صاف کریں';

  @override
  String get rotateKeys => 'انکرپشن کیز روٹیٹ کریں';

  @override
  String get rotateKeysSubtitle =>
      'تمام ڈیٹا نئی ماسٹر کی سے دوبارہ مہر بند کریں';

  @override
  String get clearAllData => 'تمام ڈیٹا صاف کریں';

  @override
  String get clearAllDataSubtitle => 'تمام کنفگز، گیٹ ویز اور سیٹنگز حذف کریں';

  @override
  String get autoConnectOnBoot => 'بوٹ پر خودکار کنیکٹ';

  @override
  String get autoConnectOnBootSubtitle =>
      'ڈیوائس ریسٹارٹ کے بعد آخری ٹنل بحال کریں';

  @override
  String get trustedApps => 'بھروسہ مند ایپس';

  @override
  String get forceHttps => 'Force HTTPS';

  @override
  String get stickyIp => 'سٹکی IP';

  @override
  String get warningBanner => 'وارننگ بینر';

  @override
  String get connectSelectedVpn => 'منتخب VPN کنیکٹ کریں';

  @override
  String get autoPickBestServer => 'بہترین سرور خود منتخب کریں';

  @override
  String get exportCrashLogs => 'کریش لاگس ایکسپورٹ کریں';

  @override
  String get darkModeText => '???? ???';

  @override
  String get darkModeSubtitle => '?? ??? ????? ?? ??? ???? ???? ??????';

  @override
  String get stickyIpSubtitle =>
      '?????? ??? ???? ??? ????? ?????? ????? ?? ??? 30 ??? ?? ??? ?????? IP ??????';

  @override
  String get trustedAppsHeader => '????? ?????? ???? (????? VPN ?? ????)';

  @override
  String get trustedAppsExplanation =>
      '???? ??? ?? ????? VPN ?? ???? ??? ???? ???? ????? ??? ????? ?? ????';

  @override
  String get killSwitchSubtitle2 =>
      'VPN ????? ???? ?? ???? ??? ??? ????? ???? ?? ???? ??';

  @override
  String get dohSubtitle2 => 'WireGuard DNS ?? ?? ????? ?? ?????? ???? ???? ??';

  @override
  String get blockIpv6Subtitle2 =>
      'VPN ???? ???? ?? IPv6 ????? ???? ?? ???? ??';

  @override
  String get forceHttpsSubtitle =>
      '???? ??? ?????? ??? HTTPS ????? ?? ???? ?????';

  @override
  String get leakTestPill => '??? ????';

  @override
  String get debugPill => '????';

  @override
  String get settingsPill => '??????';

  @override
  String get publicPoolLabel => '???? ???';
}
