import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../../l10n/l10n.dart';
import '../../protocol/wire.dart';
import '../../../ui/common/brief_notice.dart';
import '../../../ui/common/empty_view.dart';
import '../../../ui/common/list_page_row.dart';
import '../../../ui/common/page_hero.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../account/account_models.dart';
import 'browser_fullscreen.dart';
import '../../state/browser/browser_preview_controller.dart';
import '../../state/desktop_controller.dart';
import '../../desktop/browser_models.dart';
import '../session/session_handoff.dart';
import '../../state/browser/browser_timeline_state.dart';
import '../common/widgets.dart';

Future<void> openBrowserPage(BuildContext context, Computer computer, PageTarget page) => Navigator.of(context)
    .push<void>(
      MaterialPageRoute(
        builder: (_) => _BrowserPage(computer: computer, page: page),
      ),
    );

class _BrowserPage extends ConsumerStatefulWidget {
  const _BrowserPage({required this.computer, required this.page});

  final Computer computer;
  final PageTarget page;

  @override
  ConsumerState<_BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends ConsumerState<_BrowserPage> {
  late String _pageId = widget.page.pageId;
  LiveBrowserPreview? _preview;
  bool _checkingPause = false;

  Future<void> _finishPause(DesktopController controller, String pageId, String? expected) async {
    if (_checkingPause) return;
    setState(() => _checkingPause = true);
    try {
      final pause = await controller.inspectPause(pageId);
      if (!mounted || _pageId != pageId) return;
      final copy = context.l10n;
      if (pause == null || (expected != null && pause.pauseId != expected)) {
        showBriefNotice(context, copy.webCrossPauseHandled);
        await controller.refresh();
        return;
      }
      final approved = await confirmWebCross(
        context,
        title: copy.webCrossFinishPause,
        message: pause.reason.isEmpty
            ? copy.webCrossFinishPauseHint
            : '${pause.reason}\n\n${copy.webCrossFinishPauseHint}',
        action: copy.webCrossFinishPause,
      );
      if (approved && mounted) await controller.respondToPause(pageId, pause.pauseId);
    } catch (error) {
      if (mounted) {
        final copy = context.l10n;
        final message = switch (error) {
          RemoteError(code: 'desktop-locked') => copy.webCrossUnlockAndRetry,
          RemoteError(code: 'desktop-busy') => copy.webCrossDesktopBusy,
          _ => copy.webCrossRequestFailed,
        };
        showBriefNotice(context, message);
      }
      await controller.refresh();
    } finally {
      if (mounted) setState(() => _checkingPause = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = context.l10n;
    final page = widget.page;
    final target = (computer: widget.computer, fleetId: page.fleetId, pageId: _pageId);
    final desktop = desktopControllerProvider(widget.computer);
    final (online, locked, browser, attention, session) = ref.watch(
      desktop.select((state) {
        final snapshot = state.snapshot;
        final item = snapshot?.attentions
            .where((item) => item.page?.fleetId == target.fleetId && item.page?.pageId == target.pageId)
            .firstOrNull;
        return (
          state.status == LinkStatus.online,
          snapshot?.locked == true,
          snapshot?.browsers.where((browser) => browser.fleetId == page.fleetId).firstOrNull,
          item,
          snapshot?.sessionAttentions.where((session) => session.id == item?.linkedSessionId).firstOrNull,
        );
      }),
    );
    final controller = ref.read(desktop.notifier);
    final tabs = browser?.pages ?? const <BrowserTab>[];
    final index = tabs.indexWhere((tab) => tab.pageId == target.pageId);
    final tab = index < 0 ? null : tabs[index];
    final previousTab = index > 0 ? tabs[index - 1] : null;
    final nextTab = index >= 0 && index + 1 < tabs.length ? tabs[index + 1] : null;
    final historyProvider = browserTimelineProvider(target);
    final history = ref.watch(historyProvider);
    final preview = ModalRoute.isCurrentOf(context) == true ? ref.watch(liveBrowserPreviewProvider(target)) : null;
    if (_preview != preview) {
      _preview = preview;
      if (preview != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _preview == preview) preview.show(PreviewProfile.detail);
        });
      }
    }
    final entryPauseId = target.pageId == page.pageId ? page.pauseId : null;
    final pauseId = entryPauseId ?? attention?.page?.pauseId;
    final title = tab == null || tab.title.isEmpty ? copy.webCrossBrowserTab : tab.title;
    final subtitle = tab?.url.host.isEmpty == false ? tab!.url.host : browser?.name;
    return AppPage(
      title: title,
      hero: PageHero(
        title: title,
        subtitle: subtitle == null ? null : Text(subtitle),
        leading: const Icon(AppIcons.browser, size: 28),
      ),
      actions: [
        if (online)
          GlassIconButton(
            icon: AppIcons.refresh,
            tooltip: MaterialLocalizations.of(context).refreshIndicatorSemanticLabel,
            onPressed: () {
              _preview?.refresh();
              ref.invalidate(historyProvider);
            },
          ),
      ],
      slivers: [
        SliverList.list(
          children: [
            if (!online || locked)
              EmptyView(
                compact: true,
                icon: locked ? AppIcons.taskBlocked : AppIcons.disconnected,
                title: locked ? copy.webCrossLocked : copy.webCrossOffline,
              )
            else
              ListenableBuilder(
                listenable: Listenable.merge([preview]),
                builder: (context, _) => _PagePreview(
                  preview: preview,
                  onFullscreen: preview == null ? null : () => openBrowserFullscreen(context, target, pauseId: pauseId),
                  onPrevious: previousTab == null ? null : () => setState(() => _pageId = previousTab.pageId),
                  onNext: nextTab == null ? null : () => setState(() => _pageId = nextTab.pageId),
                ),
              ),
            if (attention != null)
              ListPageCard(
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                title: copy.webCrossPagePaused,
                children: [
                  ListPageRow(
                    icon: AppIcons.paused,
                    title: copy.webCrossFinishPause,
                    subtitle: attention.reason,
                    onTap: online && !_checkingPause ? () => _finishPause(controller, target.pageId, pauseId) : null,
                  ),
                  if (session != null)
                    WebCrossChatLink(computer: widget.computer, sessionId: session.sessionId, showUnavailable: true),
                ],
              ),
            _BrowserHistory(
              history: history,
              loadMore: online ? ref.read(historyProvider.notifier).loadOlder : null,
              retry: online ? () => ref.invalidate(historyProvider) : null,
            ),
          ],
        ),
      ],
    );
  }
}

class _PagePreview extends StatefulWidget {
  const _PagePreview({required this.preview, this.onFullscreen, this.onPrevious, this.onNext});

  final LiveBrowserPreview? preview;
  final VoidCallback? onFullscreen;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  State<_PagePreview> createState() => _PagePreviewState();
}

class _PagePreviewState extends State<_PagePreview> {
  double _dragStartX = 0;

  void _finishSwipe(DragEndDetails details) {
    final distance = details.globalPosition.dx - _dragStartX;
    if (distance < -32) widget.onNext?.call();
    if (distance > 32) widget.onPrevious?.call();
  }

  @override
  Widget build(BuildContext context) {
    final copy = context.l10n;
    final preview = widget.preview;
    final renderer = preview?.renderer;
    final frame = preview?.frame;
    final canSwitchTabs = widget.onPrevious != null || widget.onNext != null;
    return ListPageCard(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: ClipRSuperellipse(
            borderRadius: AppShape.radiusLg,
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainer,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: canSwitchTabs ? (details) => _dragStartX = details.globalPosition.dx : null,
                onHorizontalDragEnd: canSwitchTabs ? _finishSwipe : null,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      switch ((renderer, frame)) {
                        (final renderer?, _) => RTCVideoView(renderer),
                        (_, final frame?) => PreviewStill(frame, onDecoded: () => preview?.frameDisplayed(frame)),
                        _ => Center(child: Text(previewLabel(copy, preview))),
                      },
                      if (canSwitchTabs)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              GlassIconButton(
                                icon: AppIcons.back,
                                tooltip: copy.webCrossPreviousTab,
                                grouped: false,
                                onPressed: widget.onPrevious,
                              ),
                              GlassIconButton(
                                icon: AppIcons.forward,
                                tooltip: copy.webCrossNextTab,
                                grouped: false,
                                onPressed: widget.onNext,
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (widget.onFullscreen != null)
          ListPageRow(
            icon: AppIcons.openExternal,
            title: copy.webCrossFullscreen,
            subtitle: [
              previewLabel(copy, preview),
              if (frame != null) shortTime(context, frame.capturedAt.millisecondsSinceEpoch),
            ].join(' · '),
            onTap: widget.onFullscreen,
          ),
      ],
    );
  }
}

class _BrowserHistory extends StatelessWidget {
  const _BrowserHistory({required this.history, this.loadMore, this.retry});

  final AsyncValue<BrowserTimeline> history;
  final Future<void> Function()? loadMore;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) {
    final copy = context.l10n;
    final data = history.value;
    return ListPageCard(
      title: copy.webCrossBrowserHistory,
      children: [
        if (data == null)
          if (history.hasError)
            ListPageRow(title: copy.webCrossRequestFailed, icon: AppIcons.warning, onTap: retry)
          else
            const Center(child: CircularProgressIndicator()),
        if (data != null)
          if (data.actions.isEmpty)
            ListPageRow(title: copy.webCrossNoSteps)
          else
            for (final action in data.actions)
              ListPageRow(
                key: ValueKey(action.executionId),
                icon: AppIcons.history,
                title: action.purpose ?? action.method,
                subtitle: _actionTime(context, action.startedAt ?? action.createdAt),
                danger: action.status == 'failed' || action.status == 'error',
                meta: switch (action.status) {
                  'success' || 'succeeded' => copy.webCrossTaskStatusSucceeded,
                  'failed' || 'error' => copy.webCrossTaskStatusFailed,
                  'running' => copy.webCrossTaskStatusRunning,
                  'cancelled' => copy.webCrossTaskStatusCancelled,
                  _ => action.status,
                },
              ),
        if (data?.nextCursor != null && loadMore != null) LoadMore(loadMore!),
      ],
    );
  }
}

String _actionTime(BuildContext context, int timestamp) {
  final value = DateTime.fromMillisecondsSinceEpoch(timestamp);
  final material = MaterialLocalizations.of(context);
  final date = material.formatShortDate(value);
  final time = material.formatTimeOfDay(
    TimeOfDay.fromDateTime(value),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return '$date $time';
}
