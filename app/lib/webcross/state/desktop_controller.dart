import 'dart:async';

import 'dart:math';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/account_models.dart';
import 'account_state.dart';
import '../desktop/desktop_link.dart';
import '../desktop/browser_models.dart';
import '../desktop/desktop_snapshot.dart';
import '../desktop/desktop_repository.dart';
import '../protocol/wire.dart';

/// Selects a list structure independently of the summaries displayed in its rows.
class PocketVisibleIds {
  const PocketVisibleIds(this.values);

  final List<String> values;

  @override
  bool operator ==(Object other) => other is PocketVisibleIds && listEquals(values, other.values);

  @override
  int get hashCode => Object.hashAll(values);
}

enum LinkStatus { connecting, online, retrying, disconnected }

enum BrowserOperationStatus {
  opening,
  checkingOpen,
  openFailed,
  limitReached,
  cancelled,
  closing,
  checkingClose,
  closeFailed;

  bool get isChecking => this == checkingOpen || this == checkingClose;

  bool get isPending => this == opening || this == closing || isChecking;

  bool get isClose => this == closing || this == checkingClose || this == closeFailed;
}

const _unchanged = Object();

class DesktopState {
  const DesktopState({
    this.status = LinkStatus.connecting,
    this.snapshot,
    this.syncedAt,
    this.failure,
    this.browserOperations = const {},
  });

  final LinkStatus status;
  final DesktopSnapshot? snapshot;
  final DateTime? syncedAt;
  final DesktopLinkFailure? failure;
  final Map<String, BrowserOperationStatus> browserOperations;

  DesktopState copyWith({
    LinkStatus? status,
    DesktopSnapshot? snapshot,
    DateTime? syncedAt,
    Object? failure = _unchanged,
    Map<String, BrowserOperationStatus>? browserOperations,
  }) => DesktopState(
    status: status ?? this.status,
    snapshot: snapshot ?? this.snapshot,
    syncedAt: syncedAt ?? this.syncedAt,
    failure: failure == _unchanged ? this.failure : failure as DesktopLinkFailure?,
    browserOperations: browserOperations ?? this.browserOperations,
  );
}

final desktopControllerProvider = NotifierProvider.autoDispose.family<DesktopController, DesktopState, Computer>(
  DesktopController.new,
  retry: (_, _) => null,
);

final _foregroundProvider = NotifierProvider.autoDispose<_Foreground, bool>(_Foreground.new);

class _Foreground extends Notifier<bool> {
  static bool _onScreen(AppLifecycleState? lifecycle) =>
      lifecycle == null || lifecycle == AppLifecycleState.resumed || lifecycle == AppLifecycleState.inactive;

  @override
  bool build() {
    final listener = AppLifecycleListener(onStateChange: (lifecycle) => state = _onScreen(lifecycle));
    ref.onDispose(listener.dispose);
    return _onScreen(WidgetsBinding.instance.lifecycleState);
  }
}

class DesktopController extends Notifier<DesktopState> {
  DesktopController(this.computer);

  final Computer computer;
  DesktopRepository? _desktop;
  StreamSubscription<DesktopLinkEvent>? _events;
  Timer? _retry;
  Timer? _refreshTimer;
  bool _foreground = true;
  bool _refreshing = false;
  final _dirty = <String>{};
  final _pendingChanges = <DesktopStateChanged>[];
  bool? _lastLocked;
  int _lockRevision = 0;
  int _failures = 0;

  @override
  DesktopState build() {
    _foreground = ref.read(_foregroundProvider);
    ref.listen(_foregroundProvider, (_, next) => lifecycle(next));
    ref.onDispose(() {
      unawaited(_close());
    });
    unawaited(Future<void>.microtask(connect));
    return const DesktopState();
  }

  Future<void> connect() async {
    if (!_foreground || !ref.mounted) return;
    if (_desktop != null && state.status == LinkStatus.connecting) return;
    if (state.status == LinkStatus.online) return;
    final account = ref.read(webCrossAccountRepositoryProvider);
    final link = DesktopLink(
      computer: computer,
      origin: account.signalOrigin,
      authorize: account.authorization,
      sign: account.sign,
      verify: account.verify,
    );
    final desktop = DesktopRepository(link);
    final cleanup = _close();
    _desktop = desktop;
    _lastLocked = null;
    state = state.copyWith(
      status: LinkStatus.connecting,
      failure: state.failure == DesktopLinkFailure.userDisconnected ? null : state.failure,
    );
    _events = link.events.listen((event) {
      if (_desktop != desktop || !ref.mounted) return;
      switch (event) {
        case DesktopDisconnected(:final reason):
          _reconnect(desktop, reason);
        case DesktopDshFrame() || DesktopDshClosed():
          break;
        case final DesktopStateChanged change:
          final locked = change.locked;
          if (_lastLocked != locked) {
            _lastLocked = locked;
            _lockRevision++;
            final snapshot = state.snapshot;
            if (snapshot != null && snapshot.locked != locked) {
              state = state.copyWith(snapshot: snapshot.copyWith(locked: locked));
            }
          }
          _dirty.addAll(change.sections);
          if (change.tasks != null || change.browsers != null) {
            final snapshot = state.snapshot;
            if (state.status != LinkStatus.online || _refreshing || snapshot == null) {
              _pendingChanges.add(change);
            } else {
              final next = _applyChanges(snapshot, [change]);
              if (!identical(next, snapshot)) _publish(next, const {}, _lockRevision);
            }
          }
          _scheduleRefresh();
      }
    });
    await cleanup;
    if (_desktop != desktop || !ref.mounted) return;
    try {
      await link.open();
    } catch (error) {
      _reconnect(desktop, error is DesktopLinkFailure ? error : DesktopLinkFailure.signaling);
      return;
    }

    final operationsAtRequest = state.browserOperations;
    final lockAtRequest = _lockRevision;
    try {
      final snapshot = await desktop.snapshot();
      if (_desktop != desktop || !ref.mounted) return;
      if (state.status != LinkStatus.connecting) return;
      _publish(_applyPending(snapshot), operationsAtRequest, lockAtRequest);
      if (_dirty.isNotEmpty) unawaited(_refresh());
    } catch (_) {
      _reconnect(desktop, DesktopLinkFailure.synchronization);
    }
  }

  void lifecycle(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (state.failure == DesktopLinkFailure.userDisconnected) return;
    if (foreground) {
      unawaited(connect());
      return;
    }
    _resetIncident();
    unawaited(_close());
    state = state.copyWith(status: LinkStatus.disconnected, failure: null, browserOperations: const {});
  }

  Future<void> refresh() {
    _dirty.addAll(const {'tasks', 'browsers', 'attentions', 'assistant'});
    return _refresh();
  }

  Future<void> _refresh() async {
    final desktop = _desktop;
    if (desktop == null || state.status != LinkStatus.online || _refreshing || _dirty.isEmpty) return;
    final sections = Set<String>.of(_dirty);
    _dirty.clear();
    _refreshing = true;
    final operationsAtRequest = sections.contains('browsers')
        ? state.browserOperations
        : const <String, BrowserOperationStatus>{};
    final lockAtRequest = _lockRevision;
    try {
      final snapshot = await desktop.snapshot(sections: sections, previous: state.snapshot);
      if (_desktop == desktop && ref.mounted && state.status == LinkStatus.online) {
        _publish(_applyPending(snapshot), operationsAtRequest, lockAtRequest);
      }
    } catch (error) {
      if (error is! RemoteError || error.code != 'desktop-busy') {
        _reconnect(desktop, DesktopLinkFailure.synchronization);
      } else if (_desktop == desktop && ref.mounted) {
        _dirty.addAll(sections);
        _refreshTimer ??= Timer(const Duration(milliseconds: 500), () {
          _refreshTimer = null;
          unawaited(_refresh());
        });
      }
    } finally {
      _refreshing = false;
      if (ref.mounted && _refreshTimer == null && _dirty.isNotEmpty) unawaited(_refresh());
    }
  }

  void _scheduleRefresh() {
    if (_dirty.isEmpty) return;
    _refreshTimer ??= Timer(const Duration(milliseconds: 250), () {
      _refreshTimer = null;
      unawaited(_refresh());
    });
  }

  DesktopSnapshot _applyPending(DesktopSnapshot snapshot) {
    final result = _applyChanges(snapshot, _pendingChanges);
    _pendingChanges.clear();
    return result;
  }

  DesktopSnapshot _applyChanges(DesktopSnapshot snapshot, Iterable<DesktopStateChanged> events) {
    for (final event in events) {
      final tasks = event.tasks;
      if (tasks != null && tasks.revision > snapshot.taskRevision) {
        final rows = tasks.revision == snapshot.taskRevision + 1
            ? tasks.apply(snapshot.tasks, (task) => task.id)
            : null;
        if (rows == null) {
          _dirty.add('tasks');
        } else {
          snapshot = snapshot.copyWith(tasks: rows, taskRevision: tasks.revision);
        }
      }
      final browsers = event.browsers;
      if (browsers != null && browsers.revision > snapshot.browserRevision) {
        final rows = browsers.revision == snapshot.browserRevision + 1
            ? browsers.apply(snapshot.browsers, (browser) => browser.fleetId)
            : null;
        if (rows == null) {
          _dirty.add('browsers');
        } else {
          snapshot = snapshot.copyWith(browsers: rows, browserRevision: browsers.revision);
        }
      }
    }
    return snapshot;
  }

  void _publish(DesktopSnapshot snapshot, Map<String, BrowserOperationStatus> operationsAtRequest, int lockAtRequest) {
    _resetIncident();
    final browserOperations = <String, BrowserOperationStatus>{};
    for (final browser in snapshot.browsers) {
      final id = browser.fleetId;
      final operation = state.browserOperations[id];
      if (operation == null) continue;
      final closing = browser.runtimePhase == BrowserRuntimePhase.closing;
      final relevant = operation.isClose ? browser.canClose || closing : browser.canOpen;
      if (!relevant) continue;
      // Only a snapshot requested after an uncertain receipt can clear it.
      if (operation.isChecking && operationsAtRequest[id] == operation) {
        continue;
      }
      browserOperations[id] = operation;
    }
    // A lock notification takes effect before a snapshot already in flight.
    final locked = lockAtRequest == _lockRevision ? snapshot.locked : _lastLocked!;
    _lastLocked = locked;
    state = state.copyWith(
      status: LinkStatus.online,
      snapshot: snapshot.copyWith(locked: locked),
      browserOperations: browserOperations,
      syncedAt: DateTime.now(),
      failure: null,
    );
  }

  void _reconnect(DesktopRepository desktop, DesktopLinkFailure reason) {
    if (_desktop != desktop || !_foreground || !ref.mounted) return;
    final needsAccount = reason == DesktopLinkFailure.authentication || reason == DesktopLinkFailure.revoked;
    final retry =
        !needsAccount && reason != DesktopLinkFailure.userDisconnected && reason != DesktopLinkFailure.verification;
    state = state.copyWith(
      status: retry ? LinkStatus.retrying : LinkStatus.disconnected,
      failure: reason,
      browserOperations: const {},
    );
    unawaited(_close());
    if (needsAccount) {
      unawaited(ref.read(webCrossAccountProvider.notifier).refreshComputers());
    } else if (retry) {
      final delay = Duration(seconds: min(30, 1 << min(_failures++, 5)));
      _retry = Timer(delay, () => unawaited(connect()));
    }
  }

  void _resetIncident() => _failures = 0;

  DesktopRepository get repository {
    final desktop = _desktop;
    if (desktop == null || state.status != LinkStatus.online) {
      throw const RemoteError('desktop-disconnected');
    }
    return desktop;
  }

  Future<PocketFileDownload> openTaskFile(String taskId, int fileId) => repository.openFile(taskId, fileId);

  Future<ActivePause?> inspectPause(String pageId) => repository.inspectPause(pageId);

  Future<void> openBrowser(String fleetId) =>
      _runBrowserOperation(fleetId, BrowserOperationStatus.opening, (desktop) async {
        final result = await desktop.openBrowser(fleetId);
        return switch (result.outcome) {
          BrowserOpenOutcome.opened || BrowserOpenOutcome.pending => BrowserOperationStatus.checkingOpen,
          BrowserOpenOutcome.cancelled => BrowserOperationStatus.cancelled,
          BrowserOpenOutcome.failed when result.code == 'browser-limit-reached' => BrowserOperationStatus.limitReached,
          BrowserOpenOutcome.failed => BrowserOperationStatus.openFailed,
        };
      });

  Future<void> closeBrowser(String fleetId) => _runBrowserOperation(
    fleetId,
    BrowserOperationStatus.closing,
    (desktop) async => switch (await desktop.closeBrowser(fleetId)) {
      BrowserCloseOutcome.closed || BrowserCloseOutcome.pending => BrowserOperationStatus.checkingClose,
      BrowserCloseOutcome.failed => BrowserOperationStatus.closeFailed,
    },
  );

  Future<void> _runBrowserOperation(
    String fleetId,
    BrowserOperationStatus operation,
    Future<BrowserOperationStatus> Function(DesktopRepository) perform,
  ) async {
    final desktop = _desktop;
    final snapshot = state.snapshot;
    if (desktop == null ||
        state.status != LinkStatus.online ||
        snapshot == null ||
        snapshot.locked ||
        state.browserOperations[fleetId]?.isPending == true ||
        !snapshot.browsers.any(
          (item) => item.fleetId == fleetId && (operation.isClose ? item.canClose : item.canOpen),
        )) {
      return;
    }
    state = state.copyWith(browserOperations: {...state.browserOperations, fleetId: operation});
    var next = operation.isClose ? BrowserOperationStatus.checkingClose : BrowserOperationStatus.checkingOpen;
    try {
      next = await perform(desktop);
    } catch (_) {
      // A missing receipt leaves the desktop operation's outcome unknown.
    }
    if (!ref.mounted || _desktop != desktop) return;
    if (state.browserOperations[fleetId] == operation) {
      state = state.copyWith(browserOperations: {...state.browserOperations, fleetId: next});
    }
    await refresh();
  }

  Future<void> respondToPause(String pageId, String pauseId) async {
    await repository.respondToPause(pageId, pauseId);
    _dirty.add('attentions');
    await _refresh();
  }

  Future<void> _closing = Future.value();

  Future<void> _close() {
    _retry?.cancel();
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _dirty.clear();
    _pendingChanges.clear();
    final desktop = _desktop;
    final events = _events;
    _desktop = null;
    _events = null;
    return _closing = _closing.then((_) async {
      await events?.cancel();
      await desktop?.link.close();
    });
  }
}
