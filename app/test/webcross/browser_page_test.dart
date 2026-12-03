import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/common/list_page_row.dart';
import 'package:dsh_app/ui/shell/page_frame.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/webcross/account/account_models.dart';
import 'package:dsh_app/webcross/desktop/browser_models.dart';
import 'package:dsh_app/webcross/desktop/desktop_link.dart';
import 'package:dsh_app/webcross/desktop/desktop_repository.dart';
import 'package:dsh_app/webcross/desktop/desktop_snapshot.dart';
import 'package:dsh_app/webcross/protocol/wire.dart';
import 'package:dsh_app/webcross/state/browser/browser_preview_controller.dart';
import 'package:dsh_app/webcross/state/desktop_controller.dart';
import 'package:dsh_app/webcross/ui/browser/browser_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _computer = Computer(id: 'desktop', name: '测试电脑', platform: 'macos', key: '');
const _previous = '上一个标签页';
const _next = '下一个标签页';

void main() {
  testWidgets('电脑锁屏时仍提交人工确认并展示桌面拒绝原因', (tester) async {
    final link = await _openPage(tester, ['first'], lockedPause: true);
    await tester.tap(find.text('确认已处理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认已处理').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(link.requests, contains(('attention.respond', 'first')));
    expect(find.text('请解锁桌面后重试'), findsOneWidget);
  });

  testWidgets('操作记录统一显示执行时间，单标签隐藏切换控件', (tester) async {
    await _openPage(tester, ['first']);

    final failed = tester.widget<ListPageRow>(find.widgetWithText(ListPageRow, 'first 失败动作'));
    expect(failed.subtitle, '2026年12月1日 13:26');
    expect(failed.meta, '失败');
    expect(failed.danger, isTrue);
    final succeeded = tester.widget<ListPageRow>(find.widgetWithText(ListPageRow, 'first 成功动作'));
    expect(succeeded.subtitle, '2026年12月1日 13:25');
    expect(succeeded.meta, '已完成');
    expect(find.text('打开截图失败'), findsNothing);
    expect(find.text('已返回截图'), findsNothing);
    expect(find.text('切到此标签页'), findsNothing);
    expect(find.byTooltip(_previous), findsNothing);
    expect(find.byTooltip(_next), findsNothing);
  });

  testWidgets('详情内通过箭头和横滑切换标签，记录和全屏入口同步更新', (tester) async {
    final orientations = _captureOrientations();
    final link = await _openPage(tester, ['first', 'second', 'third']);
    GlassIconButton button(String tooltip) => tester.widget<GlassIconButton>(
      find.ancestor(of: find.byTooltip(tooltip), matching: find.byType(GlassIconButton)),
    );
    Future<void> swipe(double dx) async {
      await tester.drag(find.byType(AspectRatio), Offset(dx, 0));
      await tester.pumpAndSettle();
    }

    expect(button(_previous).onPressed, isNull);
    expect(find.text('切到此标签页'), findsNothing);
    await swipe(130);
    expect(find.text('first.example'), findsOneWidget);

    await tester.tap(find.byTooltip(_next));
    await tester.pumpAndSettle();
    expect(find.text('second.example'), findsOneWidget);
    expect(find.text('first 失败动作'), findsNothing);
    expect(find.text('second 失败动作'), findsOneWidget);

    await swipe(-130);
    expect(find.text('third.example'), findsOneWidget);
    expect(find.text('third 失败动作'), findsOneWidget);
    expect(button(_next).onPressed, isNull);
    await swipe(-130);
    expect(find.text('third.example'), findsOneWidget);

    await swipe(130);
    expect(find.text('second.example'), findsOneWidget);
    await tester.tap(find.text('全屏预览'));
    await tester.pumpAndSettle();
    expect(link.previews.last, ('second', PreviewProfile.fullscreen));
    expect(orientations, [
      ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'],
    ]);
    expect(link.requests, [
      ('browser.timeline', 'first'),
      ('browser.timeline', 'second'),
      ('browser.timeline', 'third'),
      ('browser.timeline', 'second'),
    ]);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(orientations.last, isEmpty);
    expect(find.text('second.example'), findsOneWidget);
    await tester.dragFrom(Offset(2, tester.getCenter(find.byType(AspectRatio)).dy), const Offset(280, 0));
    await tester.pumpAndSettle();
    expect(find.text('进入详情'), findsOneWidget);
  });

  testWidgets('全屏操控工具可拖动、展开，未覆盖的画面仍可操作', (tester) async {
    final orientations = _captureOrientations();
    final link = await _openPage(tester, ['first'], live: true, theme: buildDarkTheme());
    await tester.tap(find.text('全屏预览'));
    tester.view.physicalSize = const Size(844, 390);
    tester.view.padding = const FakeViewPadding(left: 44, right: 44, bottom: 21);
    await tester.pumpAndSettle();

    final preview = link.previewInstances['first']!;
    final start = find.byTooltip('开始操控');
    final more = find.byTooltip('更多');
    final collapse = find.byTooltip('收起');
    final stop = find.byTooltip('结束操控');
    final keyboard = find.byTooltip('键盘输入');
    IconButton startButton() => tester.widget(find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '开始操控'));
    expect(find.text('开始操控'), findsNothing);
    expect(stop, findsNothing);
    expect(startButton().style!.backgroundColor!.resolve({}), const Color(0xFFFF8A4A));
    expect(tester.widget<Icon>(find.byIcon(AppIcons.operate)).color, Colors.white);
    expect(tester.getSize(start), const Size.square(48));
    expect(tester.getRect(start).right, lessThan(800));
    expect(tester.getRect(start).bottom, lessThan(369));

    await tester.tap(start);
    await tester.pump();
    expect(preview.changingControl, isTrue);
    expect(startButton().onPressed, isNull);
    expect(startButton().style!.backgroundColor!.resolve({WidgetState.disabled}), const Color(0xFFFF8A4A));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.widget<CircularProgressIndicator>(find.byType(CircularProgressIndicator)).color, Colors.white);
    await tester.pump(AppMotion.quick);
    preview.approval.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(AppIcons.more), findsOneWidget);
    expect(tester.getRect(stop).width, lessThan(48));
    await tester.pumpAndSettle();
    expect(start, findsNothing);
    expect(more, findsOneWidget);
    expect(stop, findsOneWidget);
    expect(keyboard, findsNothing);

    await tester.tap(more);
    await tester.pump();
    expect(keyboard, findsNothing);
    await tester.pump(const Duration(milliseconds: 60));
    final revealing = tester.getCenter(keyboard);
    await tester.pumpAndSettle();
    expect(tester.getCenter(keyboard).dx, lessThan(tester.getCenter(stop).dx));
    expect(tester.getCenter(keyboard).dx, lessThan(revealing.dx));

    await tester.tap(collapse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(keyboard, findsOneWidget);
    expect(keyboard.hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(keyboard, findsNothing);

    await tester.tap(more);
    await tester.pumpAndSettle();

    final drag = await tester.startGesture(tester.getCenter(collapse));
    await drag.moveBy(const Offset(-40, 0));
    await tester.pump();
    await drag.moveBy(const Offset(-560, -50));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(more).left, closeTo(52, 1));
    expect(tester.getCenter(stop).dx, greaterThan(tester.getCenter(more).dx));
    expect(keyboard, findsNothing);

    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(keyboard, findsOneWidget);
    expect(tester.getCenter(keyboard).dx, greaterThan(tester.getCenter(stop).dx));
    expect(tester.getCenter(keyboard).dy, tester.getCenter(stop).dy);
    expect(find.byTooltip('复制'), findsOneWidget);

    final gap = (tester.getRect(collapse).right + tester.getRect(stop).left) / 2;
    await tester.tapAt(Offset(gap, tester.getCenter(stop).dy));
    expect(preview.inputs.single['type'], 'tap');

    await tester.tap(keyboard);
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 190);
    await tester.pumpAndSettle();
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    expect(keyboard, findsNothing);
    expect(orientations, hasLength(1));
    await tester.enterText(find.byType(TextField), '横屏输入');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    expect(preview.inputs.last, {'type': 'text', 'text': '横屏输入'});
    expect(more, findsOneWidget);

    tester.view.padding = FakeViewPadding.zero;
    tester.view.physicalSize = const Size(310, 650);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(tester.getCenter(keyboard).dy, lessThan(tester.getCenter(stop).dy));
    expect(tester.takeException(), isNull);

    await tester.tap(stop);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(stop, findsOneWidget);
    expect(stop.hitTestable(), findsNothing);
    expect(start.hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
    expect(preview.controlling, isFalse);
    expect(keyboard, findsNothing);
    expect(start, findsOneWidget);
    expect(tester.getRect(start).left, closeTo(8, 1));

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(orientations.last, isEmpty);
  });

  testWidgets('系统减少动态效果时直接切换悬浮工具', (tester) async {
    final link = await _openPage(tester, ['first'], live: true, reduceMotion: true);
    await tester.tap(find.text('全屏预览'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('开始操控'));
    link.previewInstances['first']!.approval.complete(true);
    await tester.pump();
    expect(find.byTooltip('结束操控').hitTestable(), findsOneWidget);

    final keyboard = find.byTooltip('键盘输入');
    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    expect(keyboard.hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('收起'));
    await tester.pump();
    expect(keyboard, findsNothing);

    await tester.tap(find.byTooltip('结束操控'));
    await tester.pump();
    expect(find.byTooltip('开始操控').hitTestable(), findsOneWidget);
  });
}

List<List<Object?>> _captureOrientations() {
  final calls = <List<Object?>>[];
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'SystemChrome.setPreferredOrientations') calls.add(call.arguments as List<Object?>);
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

Future<_Link> _openPage(
  WidgetTester tester,
  List<String> ids, {
  bool live = false,
  bool lockedPause = false,
  bool reduceMotion = false,
  ThemeData? theme,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  final link = _Link();
  addTearDown(link.close);
  final repository = DesktopRepository(link);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        desktopControllerProvider(_computer).overrideWith(() => _Desktop(repository, ids, lockedPause)),
        liveBrowserPreviewProvider.overrideWith((ref, target) {
          final preview = _Preview(repository, target, link.previews, live: live);
          link.previewInstances[target.pageId] = preview;
          ref.onDispose(preview.dispose);
          return preview;
        }),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        theme: theme ?? buildLightTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true, disableAnimations: reduceMotion),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => openBrowserPage(context, _computer, PageTarget('browser', ids.first)),
              child: const Text('进入详情'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('进入详情'));
  await tester.pumpAndSettle();
  return link;
}

class _Desktop extends DesktopController {
  _Desktop(this.repository, this.ids, this.lockedPause) : super(_computer);

  @override
  final DesktopRepository repository;
  final List<String> ids;
  final bool lockedPause;

  @override
  DesktopState build() => DesktopState(
    status: LinkStatus.online,
    snapshot: DesktopSnapshot(
      locked: lockedPause,
      hasHarness: true,
      tasks: const [],
      attentions: lockedPause
          ? [Attention('active', null, '测试暂停', PageTarget('browser', ids.first, pauseId: 'pause'))]
          : const [],
      sessionAttentions: const [],
      browsers: [
        BrowserInstance(
          fleetId: 'browser',
          name: '测试浏览器',
          state: 'online',
          pages: [for (final id in ids) BrowserTab(id, '标签 $id', Uri.https('$id.example'), false)],
        ),
      ],
    ),
  );
}

class _Link extends DesktopLink {
  _Link()
    : super(
        computer: _computer,
        origin: Uri.https('example.org'),
        authorize: () async => '',
        sign: (_) async => '',
        verify: (_, _, _) async => true,
      );

  final requests = <(String, Object?)>[];
  final previews = <(String, PreviewProfile)>[];
  final previewInstances = <String, _Preview>{};

  @override
  Future<Json> call(String method, [Json input = const {}]) async {
    final page = input['pageId'];
    requests.add((method, page));
    if (method == 'attention.inspect') return {'pause': {'pauseId': 'pause', 'reason': '测试暂停'}};
    if (method == 'attention.respond') throw const RemoteError('desktop-locked');
    expect(method, 'browser.timeline');
    expect(input['fleetId'], 'browser');
    final createdAt = DateTime(2026, 12, 1, 13, 25).millisecondsSinceEpoch;
    return {
      'actions': [
        {
          'executionId': '$page-failed',
          'method': 'Page.screenshot',
          'purpose': '$page 失败动作',
          'status': 'failed',
          'createdAt': createdAt,
          'startedAt': createdAt + 60000,
          'errorSummary': '打开截图失败',
        },
        {
          'executionId': '$page-succeeded',
          'method': 'Page.screenshot',
          'purpose': '$page 成功动作',
          'status': 'succeeded',
          'createdAt': createdAt,
          'resultSummary': '已返回截图',
        },
      ],
    };
  }
}

class _Preview extends LiveBrowserPreview {
  _Preview(DesktopRepository repository, BrowserLocation target, this.previews, {required this.live})
    : super(repository, target.fleetId, target.pageId);

  @override
  final bool live;

  final List<(String, PreviewProfile)> previews;
  final approval = Completer<bool>();
  final inputs = <Json>[];
  bool _changingControl = false;
  bool _controlling = false;
  PreviewProfile? _profile;

  @override
  late final PreviewFrame? frame = live
      ? PreviewFrame(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAEklEQVR4nGPwTt/yHxkzkC4AAAPnJlH/osXzAAAAAElFTkSuQmCC',
          ),
          DateTime(2026, 12, 2),
        )
      : null;

  @override
  bool get loading => !live;

  @override
  bool get canControl => live && _profile == PreviewProfile.fullscreen;

  @override
  bool get changingControl => _changingControl;

  @override
  bool get controlling => _controlling;

  @override
  void show(PreviewProfile profile) {
    previews.add((pageId, profile));
    _profile = profile;
    if (live) notifyListeners();
  }

  @override
  Future<bool> requestControl({String? pauseId}) async {
    _changingControl = true;
    notifyListeners();
    _controlling = await approval.future;
    _changingControl = false;
    notifyListeners();
    return _controlling;
  }

  @override
  void releaseControl() {
    if (!_controlling) return;
    _controlling = false;
    notifyListeners();
  }

  @override
  int? input(Json event) {
    inputs.add(event);
    return inputs.length;
  }
}
