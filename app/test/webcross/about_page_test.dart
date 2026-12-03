import 'package:dsh_app/links/page_links.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/star_prompt.dart';
import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/update/version.dart';
import 'package:dsh_app/webcross/config/app_config.dart';
import 'package:dsh_app/webcross/ui/about/about_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';

class _InstalledVersion extends AppUpdateController {
  @override
  AppUpdateState build() => const AppUpdateState(current: AppVersion(2, 3, 4, build: 56));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('苹果手机版本来自原生安装信息', () async {
    SharedPreferences.setMockInitialValues({});
    const deviceChannel = MethodChannel('dsh/usage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(deviceChannel, (call) async {
      expect(call.method, 'device');
      return {'versionName': '2.3.8', 'versionCode': 65};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(deviceChannel, null));

    final container = ProviderContainer(overrides: [operatingSystemProvider.overrideWithValue('ios')]);
    addTearDown(container.dispose);
    await container.read(appUpdateProvider.notifier).ready;

    final update = container.read(appUpdateProvider);
    expect(update.current, const AppVersion(2, 3, 8, build: 65));
    expect(update.checkable, isFalse);
  });

  for (final brightness in Brightness.values) {
    testWidgets('关于深链接在大字体下显示产品版本和上游署名（${brightness.name}）', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        goldenApp(
          home: MediaQuery.withClampedTextScaling(
            minScaleFactor: 1.6,
            maxScaleFactor: 1.6,
            child: pageForId('about', null)!,
          ),
          brightness: brightness,
          overrides: [appUpdateProvider.overrideWith(_InstalledVersion.new)],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(WebCrossAboutPage), findsOneWidget);
      expect(find.text('WebCross Pocket'), findsOneWidget);
      expect(find.text('2.3.4 (56)'), findsOneWidget);
      expect(find.text('派生自上游开源项目'), findsOneWidget);
      expect(find.text('ccch1mneyyy'), findsOneWidget);
      expect(find.text('github.com/Aitheris/webcross-pocket'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('开源许可'), 150);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('外部链接打开各自的地址，开源许可留在应用内', (tester) async {
    usePhoneSurface(tester);
    final opened = <Uri>[];
    await tester.pumpWidget(
      goldenApp(
        home: const WebCrossAboutPage(),
        brightness: Brightness.light,
        overrides: [
          appUpdateProvider.overrideWith(_InstalledVersion.new),
          starLinkOpenerProvider.overrideWithValue((url) async {
            opened.add(url);
            return true;
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final website = const String.fromEnvironment('WEBCROSS_ACCOUNT_URL').isEmpty
        ? null
        : WebCrossAppConfig.fromEnvironment().websiteUrl;
    if (website == null) expect(find.text('官方网站'), findsNothing);

    for (final title in [if (website != null) '官方网站', '项目仓库', 'DSH Go 源码', '原作者', '开源许可']) {
      final row = find.text(title);
      await tester.scrollUntilVisible(row, 150);
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    expect(opened.map((url) => url.toString()), [
      if (website != null) website.toString(),
      'https://github.com/Aitheris/webcross-pocket',
      'https://github.com/ccch1mneyyy/dsh-go',
      'https://github.com/ccch1mneyyy',
    ]);
    expect(find.byType(LicensePage), findsOneWidget);
  });

  testWidgets('无法打开项目仓库时复制 Pocket 仓库地址', (tester) async {
    usePhoneSurface(tester);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
      goldenApp(
        home: const WebCrossAboutPage(),
        brightness: Brightness.light,
        overrides: [
          appUpdateProvider.overrideWith(_InstalledVersion.new),
          starLinkOpenerProvider.overrideWithValue((_) async => false),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('项目仓库'));
    await tester.pumpAndSettle();
    expect(copied, 'https://github.com/Aitheris/webcross-pocket');
  });
}
