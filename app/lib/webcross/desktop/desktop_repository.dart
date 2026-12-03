import 'dart:convert';
import 'dart:typed_data';

import 'browser_models.dart';
import 'desktop_snapshot.dart';
import 'task_models.dart';
import 'desktop_link.dart';
import '../protocol/wire.dart';

class DesktopRepository {
  DesktopRepository(this.link);

  final DesktopLink link;

  Future<ActivePause?> inspectPause(String pageId) async {
    final result = await link.call('attention.inspect', {'pageId': pageId});
    final value = result['pause'];
    if (value == null) return null;
    final pause = object(value);
    return (pauseId: string(pause, 'pauseId'), reason: string(pause, 'reason'));
  }

  Future<void> respondToPause(String pageId, String pauseId) async {
    await link.call('attention.respond', {'pageId': pageId, 'pauseId': pauseId});
  }

  Future<PreviewFrame?> preview(String fleetId, String pageId) async {
    final result = await link.call('preview.snapshot', {'fleetId': fleetId, 'pageId': pageId});
    if (result['state'] == 'unavailable') return null;
    return PreviewFrame(
      base64Decode(string(result, 'jpeg')),
      DateTime.fromMillisecondsSinceEpoch(result['capturedAt'] as int),
    );
  }

  Future<DesktopSnapshot> snapshot({Set<String>? sections, DesktopSnapshot? previous}) async =>
      DesktopSnapshot.fromJson(
        await link.call('state.open', sections == null ? const {} : {'sections': sections.toList(growable: false)}),
        previous: previous,
      );

  Future<TaskTimeline> taskTimeline(String taskId, {String? cursor, String? locale}) async {
    return TaskTimeline.fromJson(
      await link.call('tasks.detail', {'taskId': taskId, 'cursor': ?cursor, 'locale': ?locale}),
    );
  }

  Future<TaskTimeline> taskExecutionPage(
    String taskId, {
    required String locale,
    int page = 1,
    int? parentId,
    int? snapshot,
  }) async {
    final timeline = TaskTimeline.fromJson(
      await link.call('tasks.detail', {
        'taskId': taskId,
        'locale': locale,
        'execution': {'order': 'desc', 'page': page, 'parentId': ?parentId, 'snapshot': ?snapshot},
      }),
    );
    if (timeline.execution == null) {
      throw const FormatException('任务执行记录缺少分页信息');
    }
    return timeline;
  }

  Future<TaskFilesPage> taskFiles(String taskId, {required String locale, int? cursor}) async =>
      TaskFilesPage.fromJson(await link.call('tasks.files', {'taskId': taskId, 'cursor': ?cursor, 'locale': locale}));

  Future<PocketFileDownload> openFile(String taskId, int fileId) => _openFile({'taskId': taskId, 'fileId': fileId});

  Future<PocketFileDownload> _openFile(Json reference) async {
    final response = await link.call('files.open', reference);
    final id = string(response, 'id');
    final size = response['bytes'];
    final chunkSize = response['chunkBytes'];
    if (size is! int ||
        size < 0 ||
        size > 256 * 1024 * 1024 ||
        chunkSize is! int ||
        chunkSize <= 0 ||
        chunkSize > 2 * 1024 * 1024) {
      await _closeFile(id);
      throw const FormatException('Invalid preview size');
    }
    return PocketFileDownload._(
      this,
      id,
      string(response, 'name'),
      response['mimeType'] as String?,
      size,
      chunkSize,
      response['version'] as String? ?? '',
    );
  }

  Future<void> _closeFile(String id) async {
    try {
      await link.call('files.close', {'id': id});
    } catch (_) {
      // Releasing the connection also releases its preview handles.
    }
  }

  Future<BrowserOpenResult> openBrowser(String fleetId) async =>
      BrowserOpenResult.fromJson(await link.call('browser.open', {'fleetId': fleetId}));

  Future<BrowserCloseOutcome> closeBrowser(String fleetId) async {
    final result = await link.call('browser.close', {'fleetId': fleetId});
    return BrowserCloseOutcome.values.byName(string(result, 'outcome'));
  }

  Future<BrowserTimeline> browserTimeline(String fleetId, String pageId, {String? cursor}) async {
    return BrowserTimeline.fromJson(
      await link.call('browser.timeline', {'fleetId': fleetId, 'pageId': pageId, 'cursor': ?cursor}),
    );
  }
}

class PocketFileDownload {
  static const memoryLimit = 32 * 1024 * 1024;

  PocketFileDownload._(this._repository, this._id, this.name, this.mimeType, this.size, this._chunkSize, this.version);

  final DesktopRepository _repository;
  final String _id;
  final String name;
  final String? mimeType;
  final int size;
  final String version;
  final int _chunkSize;
  bool _closed = false;

  Stream<Uint8List> read({int offset = 0}) async* {
    while (!_closed && offset < size) {
      final response = await _repository.link.call('files.read', {'id': _id, 'offset': offset});
      if (_closed) return;
      final data = base64Decode(string(response, 'data'));
      final remaining = size - offset;
      final expected = remaining < _chunkSize ? remaining : _chunkSize;
      if (response['offset'] != offset || data.length != expected) {
        throw const FormatException('Invalid preview chunk');
      }
      offset += data.length;
      yield data;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _repository._closeFile(_id);
  }
}
