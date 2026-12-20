import 'gateway.dart';

/// A gateway candidate plus its encoded sing-box config, carrying the
/// previous active gateway's config so a failed connect can be rolled back.
class ValidatedGateway {
  final Gateway key;
  final String value;
  final String previousConfig;

  ValidatedGateway({
    required this.key,
    required this.value,
    required this.previousConfig,
  });
}
