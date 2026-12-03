import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../state/desktop_controller.dart';
import '../../account/account_models.dart';
import '../../desktop/browser_models.dart';
import '../../../ui/common/empty_view.dart';
import '../../../ui/common/expand_reveal.dart';
import '../../../ui/common/list_page_row.dart';
import '../../../ui/common/row_marks.dart';
import '../../../ui/common/search_capsule.dart';
import '../../../ui/common/segmented_pill.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/motion.dart';
import '../common/widgets.dart';
import 'browser_page.dart';

enum BrowserFilter { all, open, closed }

class BrowserList extends ConsumerStatefulWidget {
  const BrowserList({
    super.key,
    required this.computer,
    required this.search,
    required this.filter,
    required this.onFilter,
  });

  final Computer computer;
  final TextEditingController search;
  final BrowserFilter filter;
  final ValueChanged<BrowserFilter> onFilter;

  @override
  ConsumerState<BrowserList> createState() => _BrowserListState();
}

class _BrowserListState extends ConsumerState<BrowserList> {
  final _expandedBrowsers = <String>{};
  final _searchExpansion = <String, bool>{};

  Future<void> _close(DesktopController controller, BrowserInstance browser) async {
    final copy = context.l10n;
    final approved = await confirmWebCross(
      context,
      title: copy.webCrossCloseBrowser,
      message: copy.webCrossCloseBrowserHint,
      action: copy.webCrossCloseBrowser,
      destructive: true,
    );
    if (mounted && approved) await controller.closeBrowser(browser.fleetId);
  }

  @override
  Widget build(BuildContext context) {
    final copy = context.l10n;
    final desktop = desktopControllerProvider(widget.computer);
    final query = widget.search.text.trim().toLowerCase();
    final (hasBrowsers, visible) = ref.watch(
      desktop.select((state) {
        final browsers = state.snapshot?.browsers ?? const <BrowserInstance>[];
        return (
          browsers.isNotEmpty,
          PocketVisibleIds([
            for (final browser in browsers)
              if (_matchesFilter(browser) &&
                  (_matchesBrowser(browser, query) || browser.pages.any((page) => _matchesPage(page, query))))
                browser.fleetId,
          ]),
        );
      }),
    );
    if (!hasBrowsers) return EmptyView(icon: AppIcons.browser, title: copy.webCrossNoBrowsers);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: SearchCapsule(
            controller: widget.search,
            hint: copy.webCrossSearchBrowsers,
            onChanged: (_) => setState(_searchExpansion.clear),
            onClear: () {
              widget.search.clear();
              setState(_searchExpansion.clear);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: SegmentedPill<BrowserFilter>(
            height: 44,
            segments: [
              PillSegment(BrowserFilter.all, copy.webCrossAll),
              PillSegment(BrowserFilter.open, copy.webCrossStatusOpen),
              PillSegment(BrowserFilter.closed, copy.webCrossBrowserStopped),
            ],
            selected: widget.filter,
            onChanged: widget.onFilter,
          ),
        ),
        if (visible.values.isEmpty) EmptyView(icon: AppIcons.search, title: copy.webCrossNoMatchingBrowsers),
        for (final id in visible.values)
          Consumer(
            key: ValueKey(id),
            builder: (context, ref, _) {
              final (browser, operation, connected) = ref.watch(
                desktop.select(
                  (state) => (
                    state.snapshot?.browsers.where((browser) => browser.fleetId == id).firstOrNull,
                    state.browserOperations[id],
                    state.status == LinkStatus.online && state.snapshot?.locked == false,
                  ),
                ),
              );
              if (browser == null) return const SizedBox.shrink();
              return _browserCard(browser, query, operation, connected);
            },
          ),
      ],
    );
  }

  bool _matchesFilter(BrowserInstance browser) {
    final open = switch (browser.runtimePhase) {
      BrowserRuntimePhase.running || BrowserRuntimePhase.closing => true,
      null => browser.hasLivePages || browser.canClose,
      _ => false,
    };
    return switch (widget.filter) {
      BrowserFilter.all => true,
      BrowserFilter.open => open,
      BrowserFilter.closed => !open,
    };
  }

  bool _matchesBrowser(BrowserInstance browser, String query) =>
      browser.name.toLowerCase().contains(query) || browser.fleetId.toLowerCase().contains(query);

  bool _matchesPage(BrowserTab page, String query) =>
      page.title.toLowerCase().contains(query) || page.url.toString().toLowerCase().contains(query);

  Widget _browserCard(BrowserInstance browser, String query, BrowserOperationStatus? operation, bool connected) {
    final searching = query.isNotEmpty;
    final matched = searching
        ? browser.pages.where((page) => _matchesPage(page, query)).toList()
        : const <BrowserTab>[];
    final pages = _matchesBrowser(browser, query) ? browser.pages : matched;
    final copy = context.l10n;
    final fleetId = browser.fleetId;
    final disclosureColor = Theme.of(context).colorScheme.onSurfaceVariant;
    final controller = ref.read(desktopControllerProvider(widget.computer).notifier);
    final canRunAction = connected && operation?.isPending != true;
    final canExpand = browser.hasLivePages && pages.isNotEmpty;
    final defaultExpanded = matched.isNotEmpty || _expandedBrowsers.contains(fleetId);
    final expanded = canExpand && (_searchExpansion[fleetId] ?? defaultExpanded);
    final status = _browserStatus(copy, browser, operation);
    final detail = canExpand
        ? (expanded ? copy.webCrossCollapseTabs : copy.webCrossExpandTabs)
        : (browser.hasLivePages ? copy.webCrossNoTabs : null);

    return ListPageCard(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                container: canExpand,
                button: canExpand ? true : null,
                expanded: canExpand ? expanded : null,
                child: ListPageRow(
                  icon: AppIcons.browser,
                  title: browser.name,
                  subtitle: detail == null ? status : '$status  $detail',
                  subtitleColor: canExpand ? disclosureColor : null,
                  trailing: canExpand ? RowExpandArrow(open: expanded) : null,
                  onTap: canExpand ? () => _toggleExpansion(fleetId, searching, expanded) : null,
                ),
              ),
            ),
            if (browser.canOpen || browser.canClose)
              Padding(
                padding: const EdgeInsets.only(right: ListPageRow.horizontal),
                child: Row(
                  children: [
                    if (browser.canOpen)
                      GlassIconButton(
                        icon: AppIcons.play,
                        tooltip: copy.webCrossStartBrowser,
                        onPressed: canRunAction ? () => controller.openBrowser(fleetId) : null,
                      ),
                    if (browser.canClose)
                      GlassIconButton(
                        icon: AppIcons.stop,
                        tooltip: copy.webCrossCloseBrowser,
                        onPressed: canRunAction ? () => _close(controller, browser) : null,
                      ),
                  ],
                ),
              ),
          ],
        ),
        ExpandReveal(
          open: expanded,
          duration: AppMotion.standard,
          child: ExcludeSemantics(
            excluding: !expanded,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final tab in pages)
                  ListPageRow(
                    icon: AppIcons.webApp,
                    title: tab.title.isEmpty ? copy.webCrossBrowserTab : tab.title,
                    subtitle: tab.url.host.isEmpty ? null : tab.url.host,
                    trailing: tab.active ? const Icon(AppIcons.selected, size: 16) : null,
                    chevron: !tab.active,
                    onTap: expanded
                        ? () => openBrowserPage(context, widget.computer, PageTarget(fleetId, tab.pageId))
                        : null,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _toggleExpansion(String fleetId, bool searching, bool expanded) {
    setState(() {
      if (searching) {
        _searchExpansion[fleetId] = !expanded;
      } else if (expanded) {
        _expandedBrowsers.remove(fleetId);
      } else {
        _expandedBrowsers.add(fleetId);
      }
    });
  }
}

String _browserStatus(L10n copy, BrowserInstance browser, BrowserOperationStatus? operation) => switch (operation) {
  BrowserOperationStatus.opening => copy.webCrossBrowserStarting,
  BrowserOperationStatus.closing => copy.webCrossBrowserClosing,
  BrowserOperationStatus.checkingOpen || BrowserOperationStatus.checkingClose => copy.webCrossBrowserChecking,
  BrowserOperationStatus.openFailed => copy.webCrossBrowserOpenFailed,
  BrowserOperationStatus.limitReached => copy.webCrossBrowserLimit,
  BrowserOperationStatus.closeFailed => copy.webCrossBrowserCloseFailed,
  BrowserOperationStatus.cancelled => copy.webCrossTaskStatusCancelled,
  null => switch (browser.runtimePhase) {
    BrowserRuntimePhase.starting => copy.webCrossBrowserStarting,
    BrowserRuntimePhase.closing => copy.webCrossBrowserClosing,
    BrowserRuntimePhase.running => copy.webCrossStatusOpen,
    BrowserRuntimePhase.stopped => copy.webCrossBrowserStopped,
    BrowserRuntimePhase.failed => copy.webCrossBrowserOffline,
    null => browser.hasLivePages ? copy.webCrossStatusOpen : copy.webCrossBrowserOffline,
  },
};
