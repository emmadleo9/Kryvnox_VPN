import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_ar.dart';
import 'app_localizations_en.dart';
import 'app_localizations_es.dart';
import 'app_localizations_hi.dart';
import 'app_localizations_ur.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
      : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
    delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('ar'),
    Locale('en'),
    Locale('es'),
    Locale('hi'),
    Locale('ur')
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'Kryvnox VPN'**
  String get appTitle;

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @connect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get connect;

  /// No description provided for @disconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get disconnect;

  /// No description provided for @automatic.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get automatic;

  /// No description provided for @manual.
  ///
  /// In en, this message translates to:
  /// **'Manual'**
  String get manual;

  /// No description provided for @threeHop.
  ///
  /// In en, this message translates to:
  /// **'3 Hop'**
  String get threeHop;

  /// No description provided for @publicPool.
  ///
  /// In en, this message translates to:
  /// **'PUBLIC POOL'**
  String get publicPool;

  /// No description provided for @runLeakTest.
  ///
  /// In en, this message translates to:
  /// **'Run leak test'**
  String get runLeakTest;

  /// No description provided for @leakTest.
  ///
  /// In en, this message translates to:
  /// **'Leak Test'**
  String get leakTest;

  /// No description provided for @noLeaks.
  ///
  /// In en, this message translates to:
  /// **'NO LEAKS'**
  String get noLeaks;

  /// No description provided for @leakDetected.
  ///
  /// In en, this message translates to:
  /// **'LEAK DETECTED'**
  String get leakDetected;

  /// No description provided for @failedTunnelNotRouting.
  ///
  /// In en, this message translates to:
  /// **'FAILED - TUNNEL NOT ROUTING'**
  String get failedTunnelNotRouting;

  /// No description provided for @dns.
  ///
  /// In en, this message translates to:
  /// **'DNS'**
  String get dns;

  /// No description provided for @webRtc.
  ///
  /// In en, this message translates to:
  /// **'WebRTC'**
  String get webRtc;

  /// No description provided for @notTested.
  ///
  /// In en, this message translates to:
  /// **'Not Tested'**
  String get notTested;

  /// No description provided for @trafficStats.
  ///
  /// In en, this message translates to:
  /// **'Traffic stats'**
  String get trafficStats;

  /// No description provided for @connectFirstToSeeTraffic.
  ///
  /// In en, this message translates to:
  /// **'Connect first to see traffic.'**
  String get connectFirstToSeeTraffic;

  /// No description provided for @killSwitch.
  ///
  /// In en, this message translates to:
  /// **'Kill switch (enforced)'**
  String get killSwitch;

  /// No description provided for @killSwitchSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Blocks all network traffic if the VPN disconnects'**
  String get killSwitchSubtitle;

  /// No description provided for @doh.
  ///
  /// In en, this message translates to:
  /// **'DNS over HTTPS (sing-box only)'**
  String get doh;

  /// No description provided for @dohSubtitle.
  ///
  /// In en, this message translates to:
  /// **'WireGuard DNS remains controlled by its config'**
  String get dohSubtitle;

  /// No description provided for @blockIpv6.
  ///
  /// In en, this message translates to:
  /// **'Block IPv6 (enforced)'**
  String get blockIpv6;

  /// No description provided for @blockIpv6Subtitle.
  ///
  /// In en, this message translates to:
  /// **'IPv6 traffic is blocked when the VPN is active'**
  String get blockIpv6Subtitle;

  /// No description provided for @accentColor.
  ///
  /// In en, this message translates to:
  /// **'Accent color'**
  String get accentColor;

  /// No description provided for @accentColorSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Personalize the interface color scheme'**
  String get accentColorSubtitle;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @languageSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Interface language'**
  String get languageSubtitle;

  /// No description provided for @splitTunneling.
  ///
  /// In en, this message translates to:
  /// **'Split tunneling'**
  String get splitTunneling;

  /// No description provided for @splitTunnelingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose which apps bypass the VPN'**
  String get splitTunnelingSubtitle;

  /// No description provided for @memoryClean.
  ///
  /// In en, this message translates to:
  /// **'Memory clean'**
  String get memoryClean;

  /// No description provided for @memoryCleanSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Clear app cache and free memory'**
  String get memoryCleanSubtitle;

  /// No description provided for @rotateKeys.
  ///
  /// In en, this message translates to:
  /// **'Rotate encryption keys'**
  String get rotateKeys;

  /// No description provided for @rotateKeysSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Re-seal all stored data under a fresh master key'**
  String get rotateKeysSubtitle;

  /// No description provided for @clearAllData.
  ///
  /// In en, this message translates to:
  /// **'Clear all data'**
  String get clearAllData;

  /// No description provided for @clearAllDataSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Delete all configs, gateways, and settings'**
  String get clearAllDataSubtitle;

  /// No description provided for @autoConnectOnBoot.
  ///
  /// In en, this message translates to:
  /// **'Auto-connect on boot'**
  String get autoConnectOnBoot;

  /// No description provided for @autoConnectOnBootSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Restore the last manual tunnel after device restart'**
  String get autoConnectOnBootSubtitle;

  /// No description provided for @trustedApps.
  ///
  /// In en, this message translates to:
  /// **'Trusted apps'**
  String get trustedApps;

  /// No description provided for @forceHttps.
  ///
  /// In en, this message translates to:
  /// **'Force HTTPS'**
  String get forceHttps;

  /// No description provided for @stickyIp.
  ///
  /// In en, this message translates to:
  /// **'Sticky IP'**
  String get stickyIp;

  /// No description provided for @warningBanner.
  ///
  /// In en, this message translates to:
  /// **'Warning Banner'**
  String get warningBanner;

  /// No description provided for @connectSelectedVpn.
  ///
  /// In en, this message translates to:
  /// **'Connect Selected VPN'**
  String get connectSelectedVpn;

  /// No description provided for @autoPickBestServer.
  ///
  /// In en, this message translates to:
  /// **'Auto-pick best server'**
  String get autoPickBestServer;

  /// No description provided for @exportCrashLogs.
  ///
  /// In en, this message translates to:
  /// **'Export crash logs'**
  String get exportCrashLogs;

  /// No description provided for @darkModeText.
  ///
  /// In en, this message translates to:
  /// **'Dark mode'**
  String get darkModeText;

  /// No description provided for @darkModeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Light theme available for daylight reading'**
  String get darkModeSubtitle;

  /// No description provided for @stickyIpSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Keep the same egress IP for 30 minutes so banking and WhatsApp sessions survive rotation.'**
  String get stickyIpSubtitle;

  /// No description provided for @trustedAppsHeader.
  ///
  /// In en, this message translates to:
  /// **'Trusted Apps (always bypass VPN)'**
  String get trustedAppsHeader;

  /// No description provided for @trustedAppsExplanation.
  ///
  /// In en, this message translates to:
  /// **'Package names that always route outside the VPN, separate from split-tunnel bypass/only rules.'**
  String get trustedAppsExplanation;

  /// No description provided for @killSwitchSubtitle2.
  ///
  /// In en, this message translates to:
  /// **'Blocks all network traffic if the VPN disconnects'**
  String get killSwitchSubtitle2;

  /// No description provided for @dohSubtitle2.
  ///
  /// In en, this message translates to:
  /// **'WireGuard DNS remains controlled by its config'**
  String get dohSubtitle2;

  /// No description provided for @blockIpv6Subtitle2.
  ///
  /// In en, this message translates to:
  /// **'IPv6 traffic is blocked when the VPN is active'**
  String get blockIpv6Subtitle2;

  /// No description provided for @forceHttpsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Fetch public pool configs only over HTTPS sources.'**
  String get forceHttpsSubtitle;

  /// No description provided for @leakTestPill.
  ///
  /// In en, this message translates to:
  /// **'LEAK TEST'**
  String get leakTestPill;

  /// No description provided for @debugPill.
  ///
  /// In en, this message translates to:
  /// **'DEBUG'**
  String get debugPill;

  /// No description provided for @settingsPill.
  ///
  /// In en, this message translates to:
  /// **'SETTINGS'**
  String get settingsPill;

  /// No description provided for @publicPoolLabel.
  ///
  /// In en, this message translates to:
  /// **'PUBLIC POOL'**
  String get publicPoolLabel;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['ar', 'en', 'es', 'hi', 'ur'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'ar':
      return AppLocalizationsAr();
    case 'en':
      return AppLocalizationsEn();
    case 'es':
      return AppLocalizationsEs();
    case 'hi':
      return AppLocalizationsHi();
    case 'ur':
      return AppLocalizationsUr();
  }

  throw FlutterError(
      'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
      'an issue with the localizations generation tool. Please file an issue '
      'on GitHub with a reproducible sample app and the gen-l10n configuration '
      'that was used.');
}
