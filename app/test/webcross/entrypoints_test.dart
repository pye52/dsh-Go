import 'package:dsh_app/links/page_links.dart' show pageForId, pageLinkId;
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/engine_settings/web_search_page.dart';
import 'package:dsh_app/ui/settings/index/settings_pages.dart';
import 'package:dsh_app/ui/settings/settings_screen.dart';
import 'package:dsh_app/ui/remote/remote_screen.dart';
import 'package:dsh_app/ui/common/segmented_pill.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/shell/sessions_drawer.dart';
import 'package:dsh_app/ui/theme/motion.dart';
import 'package:dsh_app/webcross/state/account_state.dart';
import 'package:dsh_app/webcross/integration/entrypoints.dart';
import 'package:dsh_app/webcross/ui/workspace/workspace.dart';
import 'package:dsh_app/webcross/integration/app_overrides.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../phone/support.dart' show FixedActiveHost;
import '../shell/golden_harness.dart';

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    registerWebCrossPageLinks();
  });

  for (final host in const [HostRef.local, HostRef.ssh('ssh'), HostRef.relay('relay'), HostRef.webrtc('paired')]) {
    testWidgets('${host.kind.name} 从联网搜索打开浏览器说明和网页操控', (tester) async {
      await tester.pumpWidget(
        goldenApp(
          home: pageForId(pageLinkId(Uri.parse('dshgo://open/web-search'))!, null)!,
          brightness: Brightness.light,
          overrides: [
            ...webCrossAppOverrides(),
            activeHostProvider.overrideWith(() => FixedActiveHost(host)),
            webCrossAccountProvider.overrideWith(_SignedOut.new),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('请用浏览器搜索'), findsOneWidget);
      expect(find.byType(WebSearchSettingsPage), findsNothing);
      await tester.tap(find.text('网页操控'));
      await tester.pumpAndSettle();
      final tabs = tester.widget<SegmentedPill<WebCrossDestination>>(find.byType(SegmentedPill<WebCrossDestination>));
      expect(tabs.selected, WebCrossDestination.browser);
    });
  }

  testWidgets('设置入口通过注册表打开联网搜索说明', (tester) async {
    await tester.pumpWidget(
      goldenApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openSpot(context, SettingsIndex.entry(SettingsPageId.webSearch)),
            child: const Text('联网搜索入口'),
          ),
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.tap(find.text('联网搜索入口'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请用浏览器搜索'), findsOneWidget);
  });

  for (final (destination, title) in [(WebCrossDestination.tasks, '任务'), (WebCrossDestination.browser, '网页操控')]) {
    testWidgets('从浮层侧栏进入$title 后延迟收起侧栏', (tester) async {
      usePhoneSurface(tester);
      await tester.pumpWidget(
        goldenApp(
          home: HomeShell(chatBuilder: (_) => const Center(child: Text('原对话')), initiallyOpen: true),
          brightness: Brightness.light,
          animations: true,
          overrides: [
            localRuntimeProvider.overrideWith(
              () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
            ),
            settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
            sessionsProvider.overrideWith(() => FakeSessions(sampleSessions())),
            currentSessionProvider.overrideWith(() => FakeCurrentSession('s2')),
            operatingSystemProvider.overrideWithValue('android'),
            webCrossAccountProvider.overrideWith(_SignedOut.new),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(AppMotion.slow);

      final drawer = find.byType(SessionsDrawer);
      final motion = tester.widget<SessionsDrawer>(drawer).drawerMotion!;
      expect(motion.value, 1);
      await tester.tap(find.byKey(ValueKey('webcross-drawer-${destination.name}')));
      await tester.pump();
      await tester.pump(AppMotion.push);
      expect(motion.value, 1);
      expect(find.text('登录 WebCross 账号'), findsOneWidget);
      final tabs = tester.widget<SegmentedPill<WebCrossDestination>>(find.byType(SegmentedPill<WebCrossDestination>));
      expect(tabs.selected, destination);

      await tester.pump(AppMotion.slow - AppMotion.push);
      expect(motion.value, 0);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.text('原对话'), findsOneWidget);
      expect(drawer, findsNothing);
    });
  }

  testWidgets('工作台切换主标签时胶囊滑块双向过渡', (tester) async {
    await tester.pumpWidget(
      goldenApp(
        home: const Scaffold(body: WebCrossDrawerLinks()),
        brightness: Brightness.light,
        animations: true,
        overrides: [
          operatingSystemProvider.overrideWithValue('android'),
          webCrossAccountProvider.overrideWith(_SignedOut.new),
        ],
      ),
    );
    await tester.tap(find.byKey(const ValueKey('webcross-drawer-tasks')));
    await tester.pumpAndSettle();

    final tabs = find.byType(SegmentedPill<WebCrossDestination>);
    final thumb = find.descendant(of: tabs, matching: find.byType(AnimatedPositioned));
    double thumbLeft() => tester.getTopLeft(thumb).dx;

    final left = thumbLeft();
    await tester.tap(find.descendant(of: tabs, matching: find.text('网页操控')));
    await tester.pump();
    await tester.pump(AppMotion.standard ~/ 2);
    final movingRight = thumbLeft();
    await tester.pumpAndSettle();
    final right = thumbLeft();
    expect(movingRight, allOf(greaterThan(left), lessThan(right)));

    await tester.tap(find.descendant(of: tabs, matching: find.text('任务')));
    await tester.pump();
    await tester.pump(AppMotion.standard ~/ 2);
    expect(thumbLeft(), allOf(greaterThan(left), lessThan(right)));
    await tester.pumpAndSettle();
    expect(thumbLeft(), left);
  });

  testWidgets('苹果手机设置页隐藏本机引擎和 DeepSeek 登录并显示 WebCross 登录', (tester) async {
    await tester.pumpWidget(
      goldenApp(
        home: const SettingsScreen(),
        brightness: Brightness.dark,
        overrides: [
          operatingSystemProvider.overrideWithValue('ios'),
          ...webCrossAppOverrides(),
          webCrossAccountProvider.overrideWith(_SignedOut.new),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SettingsOverview), findsNothing);
    expect(find.text('登录 DeepSeek 账号'), findsNothing);
    expect(find.text('本机引擎'), findsNothing);
    expect(find.text('登录 WebCross 账号'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('webcross-account')));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
  });

  testWidgets('远程主机页使用 WebCross 登录并隐藏第三方控制台', (tester) async {
    await tester.pumpWidget(
      goldenApp(
        home: const RemoteScreen(),
        brightness: Brightness.light,
        overrides: [
          operatingSystemProvider.overrideWithValue('ios'),
          ...webCrossAppOverrides(),
          webCrossAccountProvider.overrideWith(_SignedOut.new),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('登录 WebCross 账号'), findsOneWidget);
    expect(find.text('登录 DSH Remote'), findsNothing);
    expect(find.textContaining('liguobao/ds-harness-remote', findRichText: true), findsNothing);
    expect(find.text('添加 SSH 主机'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('对话备份'), 200);
    expect(find.text('网页版远程控制台'), findsNothing);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('webcross-account')), -200);
    await tester.tap(find.byKey(const ValueKey('webcross-account')));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
  });

  testWidgets('鸿蒙侧栏和设置页隐藏 WebCross 入口', (tester) async {
    await tester.pumpWidget(
      goldenApp(
        home: const Scaffold(
          body: Column(children: [WebCrossDrawerLinks(), WebCrossRailLinks(), WebCrossSettingsEntry()]),
        ),
        brightness: Brightness.light,
        overrides: [operatingSystemProvider.overrideWithValue('ohos')],
      ),
    );
    expect(find.text('任务'), findsNothing);
    expect(find.byKey(const ValueKey('webcross-rail-tasks')), findsNothing);
    expect(find.byKey(const ValueKey('webcross-account')), findsNothing);
  });
}

class _SignedOut extends WebCrossAccountController {
  @override
  WebCrossAccountState build() => const WebCrossAccountState(ready: true);

  @override
  Future<void> loadProviders() async {}
}
