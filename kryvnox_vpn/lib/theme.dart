import 'package:flutter/material.dart';

/// Brand constants shared across the app (pink #FF2E88 + cyan #00E5FF).
const kBrandCyan = Color(0xFF00E5FF);
const kBrandPink = Color(0xFFFF2E88);
const kDark = Color(0xFF1A1E22);

/// Named accent palettes for theme customization. Index is persisted in
/// AppSettings (see services/app_settings.dart).
class AppTheme {
  static const accents = [
    (name: 'Cyan', primary: Color(0xFF00E5FF), secondary: Color(0xFFFF2D95)),
    (name: 'Violet', primary: Color(0xFFA78BFA), secondary: Color(0xFFF472B6)),
    (name: 'Emerald', primary: Color(0xFF34D399), secondary: Color(0xFFFBBF24)),
    (name: 'Amber', primary: Color(0xFFF59E0B), secondary: Color(0xFFEF4444)),
    (name: 'Ice', primary: Color(0xFF93C5FD), secondary: Color(0xFF67E8F9)),
  ];

  static const darkSurface = Color(0xFF1A1E22);
  static const lightSurface = Color(0xFFF7F9FC);

  static ThemeData light(int accentIndex) {
    final a = accents[accentIndex.clamp(0, accents.length - 1)];
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      scaffoldBackgroundColor: lightSurface,
      colorScheme: ColorScheme.light(
        primary: a.primary,
        secondary: a.secondary,
        surface: lightSurface,
      ),
    );
  }

  static ThemeData dark(int accentIndex) {
    final a = accents[accentIndex.clamp(0, accents.length - 1)];
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: darkSurface,
      colorScheme: ColorScheme.dark(
        primary: a.primary,
        secondary: a.secondary,
        surface: darkSurface,
      ),
    );
  }
}

/// UI strings for supported languages. `system` resolves at runtime.
/// Codes must match the generated AppLocalizations supportedLocales
/// (lib/l10n/app_*.arb): en, ur, hi, ar, es.
class AppStrings {
  static const supportedLanguages = [
    (code: 'system', label: 'System default'),
    (code: 'en', label: 'English'),
    (code: 'ur', label: 'اردو'),
    (code: 'hi', label: 'हिन्दी'),
    (code: 'ar', label: 'العربية'),
    (code: 'es', label: 'Español'),
  ];

  static const _en = {
    'appTitle': 'KRYVNOX VPN',
    'connect': 'Connect',
    'disconnect': 'Disconnect',
    'connected': 'Connected',
    'disconnected': 'Disconnected',
    'connecting': 'Connecting…',
    'settings': 'Settings',
    'profiles': 'Profiles',
    'darkMode': 'Dark mode',
    'accent': 'Accent color',
    'language': 'Language',
    'autoConnect': 'Auto-connect on boot',
    'splitTunnel': 'Split tunneling',
    'trafficToday': 'Today',
    'trafficMonth': 'This month',
    'duration': 'Session',
    'scanQr': 'Scan QR',
    'importQr': 'Import via QR code',
    'ping': 'Ping',
    'noProfiles': 'No saved profiles yet',
  };

  static const _es = {
    'appTitle': 'KRYVNOX VPN',
    'connect': 'Conectar',
    'disconnect': 'Desconectar',
    'connected': 'Conectado',
    'disconnected': 'Desconectado',
    'connecting': 'Conectando…',
    'settings': 'Ajustes',
    'profiles': 'Perfiles',
    'darkMode': 'Modo oscuro',
    'accent': 'Color de acento',
    'language': 'Idioma',
    'autoConnect': 'Autoconectar al arrancar',
    'splitTunnel': 'Túnel dividido',
    'trafficToday': 'Hoy',
    'trafficMonth': 'Este mes',
    'duration': 'Sesión',
    'scanQr': 'Escanear QR',
    'importQr': 'Importar por QR',
    'ping': 'Ping',
    'noProfiles': 'Aún no hay perfiles guardados',
  };

  static const _ru = {
    'appTitle': 'KRYVNOX VPN',
    'connect': 'Подключить',
    'disconnect': 'Отключить',
    'connected': 'Подключено',
    'disconnected': 'Отключено',
    'connecting': 'Подключение…',
    'settings': 'Настройки',
    'profiles': 'Профили',
    'darkMode': 'Тёмная тема',
    'accent': 'Цвет акцента',
    'language': 'Язык',
    'autoConnect': 'Автоподключение при загрузке',
    'splitTunnel': 'Раздельное туннелирование',
    'trafficToday': 'Сегодня',
    'trafficMonth': 'Этот месяц',
    'duration': 'Сессия',
    'scanQr': 'Сканировать QR',
    'importQr': 'Импорт по QR',
    'ping': 'Пинг',
    'noProfiles': 'Пока нет сохранённых профилей',
  };

  static const _de = {
    'appTitle': 'KRYVNOX VPN',
    'connect': 'Verbinden',
    'disconnect': 'Trennen',
    'connected': 'Verbunden',
    'disconnected': 'Getrennt',
    'connecting': 'Verbinden…',
    'settings': 'Einstellungen',
    'profiles': 'Profile',
    'darkMode': 'Dunkelmodus',
    'accent': 'Akzentfarbe',
    'language': 'Sprache',
    'autoConnect': 'Beim Start verbinden',
    'splitTunnel': 'Split-Tunneling',
    'trafficToday': 'Heute',
    'trafficMonth': 'Dieser Monat',
    'duration': 'Sitzung',
    'scanQr': 'QR scannen',
    'importQr': 'Per QR importieren',
    'ping': 'Ping',
    'noProfiles': 'Noch keine gespeicherten Profile',
  };

  static String t(String key, String languageCode) {
    final table = switch (languageCode) {
      'es' => _es,
      'ru' => _ru,
      'de' => _de,
      _ => _en,
    };
    return table[key] ?? _en[key] ?? key;
  }
}
