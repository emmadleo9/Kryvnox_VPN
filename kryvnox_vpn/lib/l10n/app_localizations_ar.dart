// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Arabic (`ar`).
class AppLocalizationsAr extends AppLocalizations {
  AppLocalizationsAr([String locale = 'ar']) : super(locale);

  @override
  String get appTitle => 'Kryvnox VPN';

  @override
  String get settings => 'الإعدادات';

  @override
  String get connect => 'اتصال';

  @override
  String get disconnect => 'قطع الاتصال';

  @override
  String get automatic => 'تلقائي';

  @override
  String get manual => 'يدوي';

  @override
  String get threeHop => '3 قفزات';

  @override
  String get publicPool => 'المسبح العام';

  @override
  String get runLeakTest => 'تشغيل اختبار التسرب';

  @override
  String get leakTest => 'اختبار التسرب';

  @override
  String get noLeaks => 'لا تسرب';

  @override
  String get leakDetected => 'تم اكتشاف تسرب';

  @override
  String get failedTunnelNotRouting => 'فشل - النفق لا يوجّه';

  @override
  String get dns => 'DNS';

  @override
  String get webRtc => 'WebRTC';

  @override
  String get notTested => 'لم يتم الاختبار';

  @override
  String get trafficStats => 'إحصائيات المرور';

  @override
  String get connectFirstToSeeTraffic => 'اتصل أولاً لرؤية المرور.';

  @override
  String get killSwitch => 'مفتاح الإيقاف (مُنفّذ)';

  @override
  String get killSwitchSubtitle => 'حظر جميع حركة المرور عند قطع VPN';

  @override
  String get doh => 'DNS over HTTPS (sing-box فقط)';

  @override
  String get dohSubtitle => 'DNS لـ WireGuard يتحكم به تكوينه';

  @override
  String get blockIpv6 => 'حظر IPv6 (مُنفّذ)';

  @override
  String get blockIpv6Subtitle => 'يتم حظر حركة IPv6 عند تفعيل VPN';

  @override
  String get accentColor => 'لون التمييز';

  @override
  String get accentColorSubtitle => 'تخصيص لون الواجهة';

  @override
  String get language => 'اللغة';

  @override
  String get languageSubtitle => 'لغة الواجهة';

  @override
  String get splitTunneling => 'النفق المنقسم';

  @override
  String get splitTunnelingSubtitle => 'اختر التطبيقات التي تتجاوز VPN';

  @override
  String get memoryClean => 'تنظيف الذاكرة';

  @override
  String get memoryCleanSubtitle => 'مسح ذاكرة التخزين المؤقت والذاكرة';

  @override
  String get rotateKeys => 'تدوير مفاتيح التشفير';

  @override
  String get rotateKeysSubtitle => 'إعادة ختم جميع البيانات بمفتاح رئيسي جديد';

  @override
  String get clearAllData => 'مسح جميع البيانات';

  @override
  String get clearAllDataSubtitle => 'حذف جميع التكوينات والبوابات والإعدادات';

  @override
  String get autoConnectOnBoot => 'اتصال تلقائي عند الإقلاع';

  @override
  String get autoConnectOnBootSubtitle =>
      'استعادة آخر نفق بعد إعادة تشغيل الجهاز';

  @override
  String get trustedApps => 'تطبيقات موثوقة';

  @override
  String get forceHttps => 'Force HTTPS';

  @override
  String get stickyIp => 'IP لاصق';

  @override
  String get warningBanner => 'بانر تحذير';

  @override
  String get connectSelectedVpn => 'اتصال VPN المحدد';

  @override
  String get autoPickBestServer => 'اختيار أفضل خادم تلقائياً';

  @override
  String get exportCrashLogs => 'تصدير سجلات الأعطال';

  @override
  String get darkModeText => '????? ??????';

  @override
  String get darkModeSubtitle => '??? ????? ????? ??????? ????? ??????';

  @override
  String get stickyIpSubtitle =>
      '????? ???? IP ?????? ???? 30 ????? ????? ????? ????? ??????? ??? ???????.';

  @override
  String get trustedAppsHeader => '????????? ???????? (???? VPN ??????)';

  @override
  String get trustedAppsExplanation =>
      '????? ????? ???? ??????? ?????? ???? VPN? ?????? ?? ????? split-tunnel.';

  @override
  String get killSwitchSubtitle2 =>
      '???? ?? ???? ?????? ??? ????? ??????? ????VPN';

  @override
  String get dohSubtitle2 => '??? DNS ????? ??WireGuard ??????? ?? ????????';

  @override
  String get blockIpv6Subtitle2 => '????? ?????? IPv6 ??? ????? ???VPN';

  @override
  String get forceHttpsSubtitle =>
      '??? ??????? ???????? ?????? ??? ????? HTTPS ???.';

  @override
  String get leakTestPill => '?????? ???????';

  @override
  String get debugPill => '?????';

  @override
  String get settingsPill => '?????????';

  @override
  String get publicPoolLabel => '???????? ??????';
}
