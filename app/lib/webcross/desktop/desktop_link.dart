import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../account/account_models.dart';
import '../protocol/wire.dart';
import 'browser_models.dart';
import 'desktop_item_change.dart';
import 'task_models.dart';

enum DesktopLinkFailure implements Exception {
  signaling,
  offline,
  revoked,
  authentication,
  verification,
  direct,
  synchronization,
  userDisconnected,
}

sealed class DesktopLinkEvent {
  const DesktopLinkEvent();
}

final class DesktopStateChanged extends DesktopLinkEvent {
  const DesktopStateChanged({
    required this.locked,
    this.sections = const {},
    this.timelinePageId,
    this.tasks,
    this.browsers,
  });

  final bool locked;
  final Set<String> sections;
  final String? timelinePageId;
  final DesktopItemChange<TaskSummary>? tasks;
  final DesktopItemChange<BrowserInstance>? browsers;
}

final class DesktopDisconnected extends DesktopLinkEvent {
  const DesktopDisconnected(this.reason);

  final DesktopLinkFailure reason;
}

final class DesktopDshFrame extends DesktopLinkEvent {
  const DesktopDshFrame(this.frame);

  final Json frame;
}

final class DesktopDshClosed extends DesktopLinkEvent {
  const DesktopDshClosed();
}

class DesktopLink {
  DesktopLink({
    required this.computer,
    required this.origin,
    required this.authorize,
    required this.sign,
    required this.verify,
  });

  final Computer computer;
  Timer? _iceGrace;
  Timer? _signalWatchdog;
  bool _verifiedPeer = false;
  bool _ready = false;
  final Uri origin;
  final Future<String> Function() authorize;
  final Future<String> Function(List<String>) sign;
  final Future<bool> Function(String, String, List<String>) verify;
  final _events = StreamController<DesktopLinkEvent>.broadcast();
  final _previewFrames = StreamController<Uint8List>.broadcast();
  final _requests = <String, Completer<Json>>{};
  final _connected = Completer<void>();
  String? _connectionId;
  final _earlyCandidates = <RTCIceCandidate>[];
  Future<void> _outbound = Future.value();
  BytesBuilder? _incomingChunks;
  int _nextChunk = 0;
  int _chunkCount = 0;
  WebSocket? _socket;
  RTCPeerConnection? _peer;
  RTCDataChannel? _rpc;
  RTCDataChannel? _previewChannel;
  List<Json> _iceServers = const [];
  StreamSubscription<Object?>? _signalSubscription;
  bool _remoteDescription = false;
  bool _closed = false;

  Stream<DesktopLinkEvent> get events => _events.stream;
  Stream<Uint8List> get previewFrames => _previewFrames.stream;
  List<Json> get iceServers => _iceServers;
  bool get isOpen => _ready && !_closed;

  Future<void> acknowledgePreview(String id, int sequence) async {
    final channel = _previewChannel;
    if (_closed || channel == null || channel.state != RTCDataChannelState.RTCDataChannelOpen) {
      return;
    }
    await channel.send(RTCDataChannelMessage(jsonEncode({'subscriptionId': id, 'sequence': sequence})));
  }

  Future<void> open() async {
    await _connect();
    if (_closed) throw DesktopLinkFailure.signaling;
    _ready = true;
  }

  Future<void> _connect() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    final uri = origin.replace(
      scheme: origin.scheme == 'https' ? 'wss' : 'ws',
      path: '/api/v1/pocket/signal',
      queryParameters: {'device': 'phone'},
    );
    try {
      final authorization = await authorize();
      _socket = await WebSocket.connect(
        uri.toString(),
        headers: {'Authorization': authorization},
        customClient: client,
      ).timeout(const Duration(seconds: 12));
    } on RemoteError catch (error) {
      if (error.status == 401) throw DesktopLinkFailure.authentication;
      rethrow;
    } on WebSocketException catch (error) {
      if (error.httpStatusCode == 401 || error.httpStatusCode == 403) {
        throw DesktopLinkFailure.authentication;
      }
      rethrow;
    } finally {
      client.close();
    }
    if (_closed) {
      await _socket?.close();
      throw DesktopLinkFailure.signaling;
    }
    final socket = _socket!;
    _watchSignal();
    var queued = Future<void>.value();
    void fail(Object error) =>
        _end(error is DesktopLinkFailure ? error : DesktopLinkFailure.signaling);
    _signalSubscription = socket.listen(
      (message) {
        try {
          final frame = decode(message as String);
          _watchSignal();
          if (frame['type'] == 'heartbeat.ping') {
            final sequence = field<int>(frame, 'sequence');
            socket.add(jsonEncode({'type': 'heartbeat.pong', 'sequence': sequence}));
            return;
          }
          queued = queued.then((_) => _onSignal(frame)).catchError(fail);
        } catch (error) {
          fail(error);
        }
      },
      onError: fail,
      onDone: () {
        final code = _socket?.closeCode;
        _end(switch (code) {
          4003 => DesktopLinkFailure.revoked,
          4001 => DesktopLinkFailure.authentication,
          _ => DesktopLinkFailure.signaling,
        });
      },
    );
    await _connected.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => throw _verifiedPeer ? DesktopLinkFailure.direct : DesktopLinkFailure.signaling,
    );
  }

  Future<void> _onSignal(Json frame) async {
    if (_closed) return;
    if (frame['type'] == 'ready') {
      _iceServers = [
        for (final server in objects(frame, 'iceServers'))
          for (final url in field<List<Object?>>(server, 'urls'))
            if (url is String && RegExp(r'^stuns?:', caseSensitive: false).hasMatch(url))
              {
                'urls': [url],
              },
      ];
      _signal('connect');
      return;
    }

    if (frame['bindingId'] != computer.id) return;
    if (frame['type'] == 'connect.accepted') {
      if (_connectionId != null) return;
      _connectionId = string(frame, 'connectionId');
      final peer = await createPeerConnection({'iceServers': _iceServers});
      if (_closed) {
        await peer.close();
        await peer.dispose();
        return;
      }
      _peer = peer;
      peer.onDataChannel = _setChannel;
      peer.onIceConnectionState = _onIceConnectionState;
      peer.onIceCandidate = (candidate) {
        if (candidate.candidate?.isNotEmpty ?? false) {
          _signal('ice', {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          });
        }
      };
      return;
    }

    final connectionId = _connectionId;
    final frameId = frame['connectionId'];
    if (frameId != null && frameId != connectionId) return;
    if (frame['type'] == 'offline' || frame['type'] == 'revoked') {
      _end(frame['type'] == 'offline' ? DesktopLinkFailure.offline : DesktopLinkFailure.revoked);
      return;
    }
    if (connectionId == null || frameId != connectionId) return;
    final peer = _peer;
    if (peer == null) {
      throw const FormatException('Signaling peer is not ready');
    }
    switch (frame['type']) {
      case 'offer':
        final sdp = string(frame, 'sdp');
        if (!await verify(computer.key, string(frame, 'proof'), [
          'pocket-sdp-v1',
          computer.id,
          connectionId,
          'offer',
          sdp,
        ])) {
          throw DesktopLinkFailure.verification;
        }
        _verifiedPeer = true;
        await peer.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
        _remoteDescription = true;
        for (final candidate in _earlyCandidates) {
          await peer.addCandidate(candidate);
        }
        _earlyCandidates.clear();
        final answer = await peer.createAnswer();
        await peer.setLocalDescription(answer);
        final local = (await peer.getLocalDescription())!.sdp!;
        _signal('answer', {
          'sdp': local,
          'proof': await sign(['pocket-sdp-v1', computer.id, connectionId, 'answer', local]),
        });
      case 'ice':
        final candidate = RTCIceCandidate(
          string(frame, 'candidate'),
          frame['sdpMid'] as String?,
          frame['sdpMLineIndex'] as int?,
        );
        if (_remoteDescription) {
          await peer.addCandidate(candidate);
        } else if (_earlyCandidates.length < 64) {
          _earlyCandidates.add(candidate);
        }
      case 'close':
        _end(DesktopLinkFailure.offline);
    }
  }

  void _watchSignal() {
    if (_closed) return;
    _signalWatchdog?.cancel();
    // Allow the maximum idle interval, response deadline and network slack.
    _signalWatchdog = Timer(const Duration(seconds: 45), () => _end(DesktopLinkFailure.signaling));
  }

  void _onIceConnectionState(RTCIceConnectionState state) {
    if (_closed) return;
    switch (state) {
      case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
        if (!_ready) return;
        _iceGrace ??= Timer(const Duration(seconds: 3), () {
          _end(DesktopLinkFailure.direct);
        });
      case RTCIceConnectionState.RTCIceConnectionStateConnected:
      case RTCIceConnectionState.RTCIceConnectionStateCompleted:
        _iceGrace?.cancel();
        _iceGrace = null;
      case RTCIceConnectionState.RTCIceConnectionStateFailed:
        if (_verifiedPeer) _end(DesktopLinkFailure.direct);
      default:
        break;
    }
  }

  void _setChannel(RTCDataChannel channel) {
    if (_closed) return;
    if (channel.label == 'pocket-frames' && _previewChannel == null) {
      _previewChannel = channel;
      channel.onMessage = (message) {
        if (!_closed && message.isBinary) _previewFrames.add(message.binary);
      };
      return;
    }
    if (channel.label != 'pocket-rpc' || _rpc != null) return;
    _rpc = channel;
    channel.onMessage = (message) {
      if (_closed || message.isBinary) return;
      try {
        final frame = _decodeFrame(message.text);
        if (frame == null) return;
        if (frame['type'] == 'event') {
          if (frame['method'] == 'connection.disconnected') {
            _end(DesktopLinkFailure.userDisconnected);
            return;
          }
          if (frame['method'] == 'dsh.frame') {
            final item = object(frame['value']);
            string(item, 'streamId');
            _events.add(DesktopDshFrame(item));
          } else if (frame['method'] == 'dsh.closed') {
            _events.add(const DesktopDshClosed());
          } else if (frame['method'] == 'state.changed') {
            final value = object(frame['value']);
            final changes = value['changes'] == null ? const <String, Object?>{} : object(value['changes']);
            _events.add(
              DesktopStateChanged(
                locked: field<bool>(value, 'locked'),
                sections: field<List<Object?>?>(value, 'sections')?.cast<String>().toSet() ?? const {},
                timelinePageId: field<String?>(value, 'timelinePageId'),
                tasks: changes['tasks'] == null
                    ? null
                    : DesktopItemChange.fromJson(object(changes['tasks']), TaskSummary.fromJson),
                browsers: changes['browsers'] == null
                    ? null
                    : DesktopItemChange.fromJson(object(changes['browsers']), BrowserInstance.fromJson),
              ),
            );
          }
          return;
        }
        final request = _requests.remove(frame['id']);
        if (request == null) return;
        if (frame['ok'] == true) {
          request.complete(object(frame['value']));
        } else {
          request.completeError(RemoteError(string(frame, 'code')));
        }
      } catch (_) {
        _end(DesktopLinkFailure.synchronization);
      }
    };
    channel.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen && !_connected.isCompleted) {
        _connected.complete();
      } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
        _end(DesktopLinkFailure.direct);
      }
    };
    if (channel.state == RTCDataChannelState.RTCDataChannelOpen && !_connected.isCompleted) {
      _connected.complete();
    }
  }

  Future<Json> call(String method, [Json input = const {}]) async {
    if (_closed || _rpc?.state != RTCDataChannelState.RTCDataChannelOpen) {
      throw const RemoteError('desktop-disconnected');
    }
    final id = newWireId();
    final args = input['args'];
    final compaction =
        method == 'dsh.call' &&
        input['endpoint'] == 'commands/execute' &&
        args is Json &&
        args['line'] is String &&
        RegExp(r'^/compact(?:\s|$)').hasMatch((args['line']! as String).trim());
    final timeout = compaction ? const Duration(minutes: 30) : const Duration(seconds: 30);
    final result = Completer<Json>();
    _requests[id] = result;
    final send = _outbound.then((_) => _sendRequest({'id': id, 'method': method, 'input': input}));
    _outbound = send.then<void>((_) {}, onError: (Object _, StackTrace _) => _end(DesktopLinkFailure.direct));
    try {
      final outcomes = await Future.wait<Object?>([result.future.timeout(timeout), send], eagerError: true);
      return outcomes.first as Json;
    } finally {
      _requests.remove(id);
    }
  }

  Future<void> _sendRequest(Json payload) async {
    if (_closed) throw const RemoteError('desktop-disconnected');
    final channel = _rpc!;
    final encoded = jsonEncode(payload);
    final bytes = utf8.encode(encoded);
    const chunkSize = 12 * 1024;
    if (bytes.length <= chunkSize) {
      await channel.send(RTCDataChannelMessage(encoded));
      return;
    }
    final count = (bytes.length + chunkSize - 1) ~/ chunkSize;
    for (var index = 0; index < count; index++) {
      final start = index * chunkSize;
      final end = index + 1 == count ? bytes.length : start + chunkSize;
      await channel.send(
        RTCDataChannelMessage(
          jsonEncode({
            'type': 'chunk',
            'index': index,
            'count': count,
            'data': base64Encode(Uint8List.sublistView(bytes, start, end)),
          }),
        ),
      );
    }
  }

  Json? _decodeFrame(String message) {
    final frame = decode(message);
    if (frame['type'] != 'chunk') {
      if (_incomingChunks != null) {
        throw const FormatException('Interrupted Pocket packet');
      }
      return frame;
    }
    final index = frame['index'] as int;
    final count = frame['count'] as int;
    if (index != _nextChunk || count < 2 || count > 128 || (_incomingChunks != null && count != _chunkCount)) {
      throw const FormatException('Invalid Pocket packet sequence');
    }
    final bytes = base64Decode(string(frame, 'data'));
    if (bytes.isEmpty || bytes.length > 32 * 1024) {
      throw const FormatException('Invalid Pocket packet size');
    }
    final chunks = _incomingChunks ??= BytesBuilder(copy: false);
    _chunkCount = count;
    chunks.add(bytes);
    _nextChunk++;
    if (_nextChunk < count) return null;
    _incomingChunks = null;
    _nextChunk = 0;
    _chunkCount = 0;
    return decode(utf8.decode(chunks.takeBytes()));
  }

  void _signal(String type, [Json body = const {}]) {
    final socket = _socket;
    if (_closed || socket == null || socket.readyState != WebSocket.open) return;
    final connectionId = _connectionId;
    if (type != 'connect' && connectionId == null) return;
    socket.add(jsonEncode({
      'type': type,
      'bindingId': computer.id,
      if (type != 'connect') 'connectionId': connectionId,
      ...body,
    }));
  }

  void _end(DesktopLinkFailure reason) {
    if (_closed) return;
    if (!_connected.isCompleted) _connected.completeError(reason);
    _events.add(DesktopDisconnected(reason));
    unawaited(close());
  }

  Future<void> close() async {
    if (_closed) return;
    _signal('close');
    _closed = true;
    _iceGrace?.cancel();
    _signalWatchdog?.cancel();
    if (!_connected.isCompleted) _connected.complete();
    for (final request in _requests.values) {
      request.completeError(const RemoteError('desktop-disconnected'));
    }
    _requests.clear();
    await _signalSubscription?.cancel();
    await _rpc?.close();
    await _previewChannel?.close();
    await _peer?.close();
    await _peer?.dispose();
    await _events.close();
    await _previewFrames.close();
    await _socket?.close();
  }
}
