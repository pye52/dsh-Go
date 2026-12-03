import 'package:dsh_app/webcross/config/app_config.dart';
import 'package:dsh_app/webcross/state/account_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uses the configured origins and reuses the account origin for a single entry', () {
    const accountUrl = 'https://account.example.test';
    const directUrl = 'https://direct.example.test/';
    final config = WebCrossAppConfig.parse(
      environment: 'prod',
      accountUrl: accountUrl,
      directUrl: directUrl,
      debug: false,
    );
    expect(config.accountOrigin, Uri.parse(accountUrl));
    expect(config.signalOrigin, Uri.parse('https://direct.example.test'));

    final singleEntry = WebCrossAppConfig.parse(environment: 'prod', accountUrl: accountUrl, debug: false);
    expect(singleEntry.signalOrigin, singleEntry.accountOrigin);
    expect(() => WebCrossAppConfig.parse(environment: 'prod', debug: false), throwsFormatException);
    expect(
      () => WebCrossAppConfig.parse(environment: 'prod', accountUrl: accountUrl, directUrl: 'http://localhost', debug: false),
      throwsFormatException,
    );
  });

  test('derives the website by removing only the leading account label', () {
    for (final (account, website) in [
      ('https://account.webcross.ai', 'https://webcross.ai'),
      ('https://account.webcrossai.cn', 'https://webcrossai.cn'),
      ('https://accounts.example.test', 'https://accounts.example.test'),
      ('https://account.team.example.test:8443', 'https://team.example.test:8443'),
    ]) {
      final config = WebCrossAppConfig.parse(environment: 'prod', accountUrl: account, debug: false);
      expect(config.websiteUrl, Uri.parse(website));
    }
  });

  test('uses a local development server only in debug', () {
    const url = 'http://192.168.10.9:9310/';
    final config = WebCrossAppConfig.parse(environment: 'dev', accountUrl: url, debug: true);
    expect(config.accountOrigin, Uri.parse('http://192.168.10.9:9310'));
    expect(config.websiteUrl, config.accountOrigin);
    expect(() => WebCrossAppConfig.parse(environment: 'dev', accountUrl: url, debug: false), throwsFormatException);
    expect(() => WebCrossAppConfig.parse(environment: 'prod', accountUrl: url, debug: true), throwsFormatException);
  });

  test('rejects a missing or invalid development origin', () {
    for (final url in [null, '', 'http://example.com', 'https://example.com/api/v1', 'https://u@example.com']) {
      expect(() => WebCrossAppConfig.parse(environment: 'dev', accountUrl: url, debug: true), throwsFormatException);
    }
  });

  test('reports configuration errors through the account state', () async {
    final container = ProviderContainer(
      overrides: [
        webCrossAccountRepositoryProvider.overrideWith((_) {
          WebCrossAppConfig.parse(environment: 'dev', debug: true);
          throw StateError('Missing development configuration was accepted');
        }),
      ],
    );
    addTearDown(container.dispose);
    await container.read(webCrossAccountProvider.notifier).initialize();
    expect(container.read(webCrossAccountProvider).error, 'config-invalid');
  });
}
