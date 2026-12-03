import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../account/account_models.dart';
import '../../desktop/browser_models.dart';
import '../../desktop/task_models.dart';
import '../../state/desktop_controller.dart';
import '../../../ui/common/empty_view.dart';
import '../../../ui/common/list_page_row.dart';
import '../../../ui/common/segmented_pill.dart';
import '../../../ui/common/status_chip.dart';
import '../../../ui/theme/app_icons.dart';
import '../common/widgets.dart';
import '../session/session_handoff.dart';
import 'task_status.dart';

enum TaskFilter { all, attention, running, done }

class TaskList extends ConsumerWidget {
  const TaskList({
    super.key,
    required this.computer,
    required this.filter,
    required this.onFilter,
    required this.onOpenTask,
    required this.onOpenPage,
  });

  final Computer computer;
  final TaskFilter filter;
  final ValueChanged<TaskFilter> onFilter;
  final ValueChanged<String> onOpenTask;
  final ValueChanged<PageTarget> onOpenPage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final copy = context.l10n;
    final desktop = desktopControllerProvider(computer);
    final visible = ref
        .watch(
          desktop.select(
            (state) => PocketVisibleIds([
              for (final task in state.snapshot?.tasks ?? const <TaskSummary>[])
                if (switch (filter) {
                  TaskFilter.all => true,
                  TaskFilter.attention => false,
                  TaskFilter.running => task.status.active,
                  TaskFilter.done => !task.status.active,
                })
                  task.id,
            ]),
          ),
        )
        .values;
    final pending = filter == TaskFilter.all || filter == TaskFilter.attention;
    final (attentions, sessionAttentions) = ref.watch(
      desktop.select(
        (state) => (
          pending ? state.snapshot?.attentions ?? const [] : const [],
          pending ? state.snapshot?.sessionAttentions ?? const [] : const [],
        ),
      ),
    );
    final hasPending = attentions.isNotEmpty || sessionAttentions.isNotEmpty;
    final linked = {for (final item in attentions) ?item.linkedSessionId};
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: SegmentedPill<TaskFilter>(
            height: 44,
            segments: [
              PillSegment(TaskFilter.all, copy.webCrossAll),
              PillSegment(TaskFilter.attention, copy.webCrossAttention),
              PillSegment(TaskFilter.running, copy.webCrossRunning),
              PillSegment(TaskFilter.done, copy.webCrossDone),
            ],
            selected: filter,
            onChanged: onFilter,
          ),
        ),
        if (hasPending)
          ListPageCard(
            title: copy.webCrossAttention,
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              for (final attention in attentions)
                ListPageRow(
                  key: ValueKey(attention.attentionId),
                  icon: AppIcons.paused,
                  title: copy.webCrossPagePaused,
                  subtitle: attention.reason,
                  onTap: attention.page == null ? null : () => onOpenPage(attention.page!),
                ),
              for (final attention in sessionAttentions)
                if (!linked.contains(attention.id))
                  WebCrossChatLink(
                    computer: computer,
                    sessionId: attention.sessionId,
                    title: attention.reason ?? attention.tool ?? copy.webCrossAttention,
                    showUnavailable: true,
                  ),
            ],
          ),
        if (visible.isNotEmpty)
          ListPageCard(
            children: [
              for (final id in visible)
                Consumer(
                  key: ValueKey(id),
                  builder: (context, ref, _) {
                    final task = ref.watch(
                      desktop.select((state) => state.snapshot?.tasks.where((task) => task.id == id).firstOrNull),
                    );
                    if (task == null) return const SizedBox.shrink();
                    return ListPageRow(
                      icon: AppIcons.todo,
                      title: task.title,
                      subtitle: task.objective ?? shortTime(context, task.updatedAt),
                      trailing: _TaskStatusChip(task.status),
                      onTap: () => onOpenTask(id),
                    );
                  },
                ),
            ],
          )
        else if (!hasPending)
          EmptyView(
            icon: AppIcons.todo,
            title: filter == TaskFilter.attention ? copy.webCrossNoAttention : copy.webCrossNoTasks,
          ),
      ],
    );
  }
}

class _TaskStatusChip extends StatelessWidget {
  const _TaskStatusChip(this.status);

  final TaskStatus status;

  @override
  Widget build(BuildContext context) {
    final (label, tone) = taskStatus(context.l10n, status);
    return StatusChip(tone: tone, label: label);
  }
}
