// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Spanish Castilian (`es`).
class AppLocalizationsEs extends AppLocalizations {
  AppLocalizationsEs([String locale = 'es']) : super(locale);

  @override
  String get appTitle => 'Kryvnox VPN';

  @override
  String get settings => 'Configuración';

  @override
  String get connect => 'Conectar';

  @override
  String get disconnect => 'Desconectar';

  @override
  String get automatic => 'Automático';

  @override
  String get manual => 'Manual';

  @override
  String get threeHop => '3 saltos';

  @override
  String get publicPool => 'POOL PÚBLICO';

  @override
  String get runLeakTest => 'Ejecutar prueba de fugas';

  @override
  String get leakTest => 'Prueba de fugas';

  @override
  String get noLeaks => 'SIN FUGAS';

  @override
  String get leakDetected => 'FUGA DETECTADA';

  @override
  String get failedTunnelNotRouting => 'FALLIDO - TÚNEL NO ENRUTA';

  @override
  String get dns => 'DNS';

  @override
  String get webRtc => 'WebRTC';

  @override
  String get notTested => 'No probado';

  @override
  String get trafficStats => 'Estadísticas de tráfico';

  @override
  String get connectFirstToSeeTraffic => 'Conecta primero para ver el tráfico.';

  @override
  String get killSwitch => 'Interruptor de emergencia (aplicado)';

  @override
  String get killSwitchSubtitle =>
      'Bloquea todo el tráfico si se desconecta la VPN';

  @override
  String get doh => 'DNS over HTTPS (solo sing-box)';

  @override
  String get dohSubtitle => 'El DNS de WireGuard se controla por su config';

  @override
  String get blockIpv6 => 'Bloquear IPv6 (aplicado)';

  @override
  String get blockIpv6Subtitle =>
      'El tráfico IPv6 se bloquea cuando la VPN está activa';

  @override
  String get accentColor => 'Color de acento';

  @override
  String get accentColorSubtitle => 'Personaliza el color de la interfaz';

  @override
  String get language => 'Idioma';

  @override
  String get languageSubtitle => 'Idioma de la interfaz';

  @override
  String get splitTunneling => 'Túnel dividido';

  @override
  String get splitTunnelingSubtitle => 'Elige qué apps evitan la VPN';

  @override
  String get memoryClean => 'Limpiar memoria';

  @override
  String get memoryCleanSubtitle => 'Limpiar caché y liberar memoria';

  @override
  String get rotateKeys => 'Rotar claves de cifrado';

  @override
  String get rotateKeysSubtitle =>
      'Re-sellar todos los datos con una nueva clave maestra';

  @override
  String get clearAllData => 'Borrar todos los datos';

  @override
  String get clearAllDataSubtitle =>
      'Eliminar todos los configs, gateways y ajustes';

  @override
  String get autoConnectOnBoot => 'Auto-conectar al arrancar';

  @override
  String get autoConnectOnBootSubtitle =>
      'Restaurar el último túnel tras reiniciar';

  @override
  String get trustedApps => 'Apps de confianza';

  @override
  String get forceHttps => 'Force HTTPS';

  @override
  String get stickyIp => 'IP fija';

  @override
  String get warningBanner => 'Banner de aviso';

  @override
  String get connectSelectedVpn => 'Conectar VPN seleccionada';

  @override
  String get autoPickBestServer => 'Auto-seleccionar mejor servidor';

  @override
  String get exportCrashLogs => 'Exportar logs de crash';

  @override
  String get darkModeText => 'Modo oscuro';

  @override
  String get darkModeSubtitle => 'Tema claro disponible para leer de dia';

  @override
  String get stickyIpSubtitle =>
      'Mantener la misma IP de salida durante 30 minutos para que las sesiones de banca y WhatsApp sobrevivan a la rotacion.';

  @override
  String get trustedAppsHeader => 'Apps de confianza (siempre fuera de la VPN)';

  @override
  String get trustedAppsExplanation =>
      'Nombres de paquete que siempre se enrutan fuera de la VPN, independientes de las reglas de bypass/only.';

  @override
  String get killSwitchSubtitle2 =>
      'Bloquea todo el trafico de red si la VPN se desconecta';

  @override
  String get dohSubtitle2 =>
      'El DNS de WireGuard sigue controlado por su configuracion';

  @override
  String get blockIpv6Subtitle2 =>
      'El trafico IPv6 se bloquea cuando la VPN esta activa';

  @override
  String get forceHttpsSubtitle =>
      'Obtener configs del pool publico solo por fuentes HTTPS.';

  @override
  String get leakTestPill => 'PRUEBA DE FUGAS';

  @override
  String get debugPill => 'DEPURAR';

  @override
  String get settingsPill => 'AJUSTES';

  @override
  String get publicPoolLabel => 'POOL P�BLICO';
}
