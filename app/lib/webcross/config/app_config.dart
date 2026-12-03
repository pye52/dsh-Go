import 'dart:io' show InternetAddress;

import 'package:flutter_riverpod/flutter_riverpod.dart';

final webCrossAppConfigProvider = Provider<WebCrossAppConfig?>((ref) {
  try {
    return WebCrossAppConfig.fromEnvironment();
  } on WebCrossConfigException {
    return null;
  }
});

enum WebCrossEnvironment { dev, prod }

final class WebCrossConfigException extends FormatException {
  const WebCrossConfigException(super.message);
}

final class WebCrossAppConfig {
  const WebCrossAppConfig._(this.environment, this.accountOrigin, this.signalOrigin);

  static const repositoryUrl = 'https://github.com/Aitheris/webcross-pocket';

  factory WebCrossAppConfig.fromEnvironment() => WebCrossAppConfig.parse(
    environment: const String.fromEnvironment('environment', defaultValue: 'prod'),
    accountUrl: const String.fromEnvironment('WEBCROSS_ACCOUNT_URL'),
    directUrl: const String.fromEnvironment('WEBCROSS_ACCOUNT_DIRECT_URL'),
    debug: !const bool.fromEnvironment('dart.vm.product') && !const bool.fromEnvironment('dart.vm.profile'),
  );

  factory WebCrossAppConfig.parse({
    required String environment,
    String? accountUrl,
    String? directUrl,
    required bool debug,
  }) {
    final parsedEnvironment = switch (environment) {
      'dev' => WebCrossEnvironment.dev,
      'prod' => WebCrossEnvironment.prod,
      _ => throw const WebCrossConfigException('environment must be dev or prod'),
    };
    final allowLocalHttp = debug && parsedEnvironment == WebCrossEnvironment.dev;
    final accountOrigin = _parseOrigin(accountUrl ?? '', 'WEBCROSS_ACCOUNT_URL', allowLocalHttp);
    final direct = directUrl?.trim();
    final signalOrigin = direct == null || direct.isEmpty
        ? accountOrigin
        : _parseOrigin(direct, 'WEBCROSS_ACCOUNT_DIRECT_URL', allowLocalHttp);
    return WebCrossAppConfig._(parsedEnvironment, accountOrigin, signalOrigin);
  }

  final WebCrossEnvironment environment;
  final Uri accountOrigin;
  final Uri signalOrigin;

  Uri get websiteUrl {
    const accountPrefix = 'account.';
    final host = accountOrigin.host;
    if (!host.startsWith(accountPrefix)) return accountOrigin;
    return accountOrigin.replace(host: host.substring(accountPrefix.length));
  }

  static Uri _parseOrigin(String url, String name, bool allowLocalHttp) {
    final origin = Uri.tryParse(url.trim());
    if (origin == null ||
        !origin.hasAuthority ||
        origin.host.isEmpty ||
        origin.authority.contains('@') ||
        origin.hasQuery ||
        origin.hasFragment ||
        (origin.path.isNotEmpty && origin.path != '/')) {
      throw WebCrossConfigException('$name must be an origin');
    }
    final localHttp = allowLocalHttp && origin.scheme == 'http' && _isLocalHost(origin.host);
    if (origin.scheme != 'https' && !localHttp) {
      throw WebCrossConfigException('$name must use HTTPS outside local development');
    }
    return Uri.parse(origin.origin);
  }
}

bool _isLocalHost(String host) {
  if (host == 'localhost' || host == '127.0.0.1') return true;
  final octets = InternetAddress.tryParse(host)?.rawAddress;
  if (octets == null || octets.length != 4) return false;
  return octets[0] == 10 ||
      (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
      (octets[0] == 192 && octets[1] == 168);
}
