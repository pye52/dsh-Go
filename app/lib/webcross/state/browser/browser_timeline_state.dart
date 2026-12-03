import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../desktop/browser_models.dart';
import '../../desktop/desktop_link.dart';
import '../desktop_controller.dart';

final browserTimelineProvider = AsyncNotifierProvider.autoDispose
    .family<BrowserTimelineController, BrowserTimeline, BrowserLocation>(
      BrowserTimelineController.new,
      retry: (_, _) => null,
    );

class BrowserTimelineController extends AsyncNotifier<BrowserTimeline> {
  BrowserTimelineController(this.target);

  final BrowserLocation target;
  bool _paging = false;
  bool _loadedOlder = false;

  @override
  Future<BrowserTimeline> build() {
    final desktop = desktopControllerProvider(target.computer);
    ref.watch(desktop.select((value) => value.status));
    _loadedOlder = false;
    final repository = ref.read(desktop.notifier).repository;
    Timer? refresh;
    final subscription = repository.link.events.listen((event) {
      if (event is! DesktopStateChanged || event.timelinePageId != target.pageId) return;
      refresh ??= Timer(const Duration(milliseconds: 250), () async {
        refresh = null;
        if (_paging || state.isLoading || !ref.mounted) return;
        if (!_loadedOlder) {
          ref.invalidateSelf();
          return;
        }
        final current = state.value;
        if (current == null) return;
        try {
          final recent = await repository.browserTimeline(target.fleetId, target.pageId);
          if (!ref.mounted || !identical(current, state.value)) return;
          final ids = recent.actions.map((item) => item.executionId).toSet();
          state = AsyncData(BrowserTimeline(
            actions: [...recent.actions, ...current.actions.where((item) => ids.add(item.executionId))],
            nextCursor: current.nextCursor,
          ));
        } on Exception {
          // Keep the loaded history available when an automatic refresh fails.
        }
      });
    });
    ref.onDispose(() {
      refresh?.cancel();
      unawaited(subscription.cancel());
    });
    return repository.browserTimeline(target.fleetId, target.pageId);
  }

  Future<void> loadOlder() async {
    final current = state.value;
    if (current == null || _paging || state.isLoading) return;
    final cursor = current.nextCursor;
    if (cursor == null) return;

    _paging = true;
    try {
      final older = await ref
          .read(desktopControllerProvider(target.computer).notifier)
          .repository
          .browserTimeline(target.fleetId, target.pageId, cursor: cursor);
      if (!ref.mounted || state.isLoading || !identical(state.value, current)) {
        return;
      }
      _loadedOlder = true;
      final loaded = current.actions.map((item) => item.executionId).toSet();
      state = AsyncData(
        BrowserTimeline(
          actions: [...current.actions, ...older.actions.where((item) => loaded.add(item.executionId))],
          nextCursor: older.nextCursor,
        ),
      );
    } finally {
      _paging = false;
    }
  }
}
