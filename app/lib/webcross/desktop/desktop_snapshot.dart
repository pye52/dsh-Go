import '../protocol/wire.dart';
import 'browser_models.dart';
import 'task_models.dart';

class DesktopSnapshot {
  const DesktopSnapshot({
    required this.locked,
    required this.hasHarness,
    this.assistantReady = false,
    this.assistantEndpoints = const {},
    required this.tasks,
    required this.browsers,
    required this.attentions,
    required this.sessionAttentions,
    this.taskRevision = 0,
    this.browserRevision = 0,
  });

  factory DesktopSnapshot.fromJson(Json json, {DesktopSnapshot? previous}) => DesktopSnapshot(
    locked: field<bool>(json, 'locked'),
    taskRevision: _revision(json, 'tasks') ?? previous?.taskRevision ?? 0,
    browserRevision: _revision(json, 'browsers') ?? previous?.browserRevision ?? 0,
    hasHarness: previous == null || json.containsKey('hasHarness')
        ? field<bool>(json, 'hasHarness')
        : previous.hasHarness,
    assistantReady: field<bool?>(json, 'assistantReady') ?? previous?.assistantReady ?? false,
    assistantEndpoints:
        field<List<Object?>?>(json, 'assistantEndpoints')?.cast<String>().toSet() ??
        previous?.assistantEndpoints ??
        const {},
    tasks: previous == null || json.containsKey('tasks') ? rows(json, 'tasks', TaskSummary.fromJson) : previous.tasks,
    browsers: previous == null || json.containsKey('browsers')
        ? rows(json, 'browsers', BrowserInstance.fromJson)
        : previous.browsers,
    attentions: previous == null || json.containsKey('attentions')
        ? rows(json, 'attentions', Attention.fromJson)
        : previous.attentions,
    sessionAttentions: previous == null || json.containsKey('sessionAttentions')
        ? rows(json, 'sessionAttentions', SessionAttention.fromJson)
        : previous.sessionAttentions,
  );

  final bool locked;
  final bool hasHarness;
  final bool assistantReady;
  final Set<String> assistantEndpoints;
  final List<TaskSummary> tasks;
  final List<BrowserInstance> browsers;
  final List<Attention> attentions;
  final List<SessionAttention> sessionAttentions;

  final int taskRevision;
  final int browserRevision;

  static int? _revision(Json json, String key) {
    final revisions = json['revisions'];
    return revisions == null ? null : field<int?>(object(revisions), key);
  }

  DesktopSnapshot copyWith({
    bool? locked,
    List<TaskSummary>? tasks,
    List<BrowserInstance>? browsers,
    int? taskRevision,
    int? browserRevision,
  }) => DesktopSnapshot(
    locked: locked ?? this.locked,
    hasHarness: hasHarness,
    assistantReady: assistantReady,
    assistantEndpoints: assistantEndpoints,
    tasks: tasks ?? this.tasks,
    browsers: browsers ?? this.browsers,
    taskRevision: taskRevision ?? this.taskRevision,
    browserRevision: browserRevision ?? this.browserRevision,
    attentions: attentions,
    sessionAttentions: sessionAttentions,
  );
}

class Attention {
  const Attention(this.attentionId, this.linkedSessionId, this.reason, this.page);

  factory Attention.fromJson(Json json) {
    final pageId = field<String?>(json, 'pageId');
    final fleetId = field<String?>(json, 'fleetId');
    return Attention(
      string(json, 'attentionId'),
      field<String?>(json, 'linkedSessionAttentionId'),
      field<String?>(json, 'reason'),
      pageId == null || fleetId == null ? null : PageTarget(fleetId, pageId, pauseId: field<String?>(json, 'pauseId')),
    );
  }

  final String attentionId;
  final String? linkedSessionId;
  final String? reason;
  final PageTarget? page;
}

class SessionAttention {
  const SessionAttention(this.id, this.sessionId, this.tool, this.reason);

  factory SessionAttention.fromJson(Json json) => SessionAttention(
    string(json, 'id'),
    string(json, 'sessionId'),
    field<String?>(json, 'tool'),
    field<String?>(json, 'reason'),
  );

  final String id;
  final String sessionId;
  final String? tool;
  final String? reason;
}
