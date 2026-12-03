import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../state/account_state.dart';
import '../../state/desktop_controller.dart';
import '../../desktop/desktop_link.dart';
import '../../../ui/common/empty_view.dart';
import '../../../ui/common/segmented_pill.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../account/account_error.dart';
import '../account/account_page.dart';
import '../browser/browser_list.dart';
import '../browser/browser_page.dart';
import '../tasks/task_list.dart';
import '../tasks/task_page.dart';
import 'computer_picker.dart';

enum WebCrossDestination {
  tasks,
  browser;

  String label(L10n copy) => switch (this) {
    tasks => copy.webCrossTasks,
    browser => copy.webCrossBrowser,
  };
}

Future<void> openWebCrossWorkspace(BuildContext context, WebCrossDestination destination) =>
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => _Workspace(destination: destination)));

class _Workspace extends ConsumerStatefulWidget {
  const _Workspace({required this.destination});

  final WebCrossDestination destination;

  @override
  ConsumerState<_Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends ConsumerState<_Workspace> {
  late WebCrossDestination _destination = widget.destination;
  TaskFilter _taskFilter = TaskFilter.all;
  BrowserFilter _browserFilter = BrowserFilter.all;
  final _browserSearch = TextEditingController();
  // 页面按标签保存滚动位置，分段控件跨页面重建时保留滑块状态。
  final _destinationPillKey = GlobalKey();
  bool _checkedBindings = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(webCrossAccountProvider.select((state) => state.signedIn), (_, next) {
      if (next) {
        unawaited(_refreshBindings());
      } else if (_checkedBindings) {
        setState(() => _checkedBindings = false);
      }
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _browserSearch.dispose();
    super.dispose();
  }

  Future<void> _refreshBindings() async {
    await ref.read(webCrossAccountProvider.notifier).refreshComputers();
    if (mounted) setState(() => _checkedBindings = true);
  }

  @override
  Widget build(BuildContext context) {
    final copy = context.l10n;
    final account = ref.watch(webCrossAccountProvider);
    final computer = account.selected;
    final controller = computer == null || !_checkedBindings ? null : desktopControllerProvider(computer);
    final desktop = controller == null
        ? null
        : ref.watch(
            controller.select(
              (state) => (
                status: state.status,
                locked: state.snapshot?.locked,
                hasSnapshot: state.snapshot != null,
                failure: state.failure,
              ),
            ),
          );
    final stateLabel = switch ((desktop?.status, desktop?.locked)) {
      (LinkStatus.online, true) => copy.webCrossLocked,
      (LinkStatus.online, _) => copy.webCrossConnected,
      (LinkStatus.connecting || LinkStatus.retrying, _) => copy.webCrossConnecting,
      _ => copy.webCrossOffline,
    };
    final destination = _destination;
    return AppPage.list(
      key: PageStorageKey((destination, computer?.id)),
      title: destination.label(copy),
      subtitle: computer == null || desktop == null ? null : Text('${computer.name} · $stateLabel'),
      actions: [
        if (account.ready && account.signedIn)
          GlassIconButton(
            icon: AppIcons.computer,
            tooltip: copy.webCrossComputers,
            onPressed: () => showWebCrossComputers(context),
          ),
        if (desktop?.status == LinkStatus.online)
          GlassIconButton(
            icon: AppIcons.refresh,
            tooltip: MaterialLocalizations.of(context).refreshIndicatorSemanticLabel,
            onPressed: () => ref.read(controller!.notifier).refresh(),
          ),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: SegmentedPill<WebCrossDestination>(
            key: _destinationPillKey,
            height: 44,
            segments: [for (final item in WebCrossDestination.values) PillSegment(item, item.label(copy))],
            selected: destination,
            onChanged: (value) => setState(() => _destination = value),
          ),
        ),
        if (!account.ready || (account.signedIn && !_checkedBindings))
          if (account.error != null)
            EmptyView(
              icon: AppIcons.warning,
              title: accountError(copy, account.error),
              actionLabel: copy.commonRetry,
              onAction: () => ref.read(webCrossAccountProvider.notifier).initialize(),
            )
          else
            const _Loading()
        else if (!account.signedIn)
          EmptyView(
            icon: AppIcons.account,
            title: copy.webCrossSignIn,
            message: account.error == null ? copy.webCrossSignInHint : accountError(copy, account.error),
            actionLabel: copy.webCrossLogIn,
            onAction: () => openWebCrossAccount(context),
          )
        else if (computer == null)
          ComputerList(account: account, onRefresh: _refreshBindings)
        else if (desktop != null) ...[
          if (desktop.status != LinkStatus.online)
            _ConnectionStatus(
              status: desktop.status,
              failure: desktop.failure,
              onConnect: () => ref.read(controller!.notifier).connect(),
            )
          else if (desktop.locked == true)
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: Text(copy.webCrossLocked)),
          if (desktop.hasSnapshot)
            switch (destination) {
              WebCrossDestination.tasks => TaskList(
                computer: computer,
                filter: _taskFilter,
                onFilter: (filter) => setState(() => _taskFilter = filter),
                onOpenTask: (id) => openTaskPage(
                  context,
                  computer,
                  id,
                  onOpenPage: (detailContext, page) => openBrowserPage(detailContext, computer, page),
                ),
                onOpenPage: (page) => openBrowserPage(context, computer, page),
              ),
              WebCrossDestination.browser => BrowserList(
                computer: computer,
                search: _browserSearch,
                filter: _browserFilter,
                onFilter: (filter) => setState(() => _browserFilter = filter),
              ),
            },
        ],
      ],
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(28),
    child: Center(child: SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2))),
  );
}

class _ConnectionStatus extends StatelessWidget {
  const _ConnectionStatus({required this.status, required this.failure, required this.onConnect});

  final LinkStatus status;
  final DesktopLinkFailure? failure;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    if (failure == null && status == LinkStatus.connecting) return const _Loading();
    final copy = context.l10n;
    final retrying = status == LinkStatus.retrying;
    return EmptyView(
      compact: true,
      icon: AppIcons.disconnected,
      title: switch (failure) {
        DesktopLinkFailure.verification => copy.webCrossVerifyFailed,
        DesktopLinkFailure.offline || DesktopLinkFailure.userDisconnected || null => copy.webCrossOffline,
        _ => copy.webCrossLinkUnavailable,
      },
      message: retrying ? copy.webCrossConnecting : null,
      actionLabel: retrying ? null : copy.commonRetry,
      onAction: onConnect,
    );
  }
}
