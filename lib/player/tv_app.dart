import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';

import 'cast.dart';

/// Playing in the YouPipe TV app instead of relaying the video to the TV (docs/cast.md). The TV app gets its streams from
/// YouTube itself, takes the phone's commands on [_channel], and reports its player every second (YouPipe-TV's
/// docs/link.md).
///
/// - A Samsung TV serves both APIs used here on port 8001: opening an app, and message channels between devices.
/// - On Android TV the app itself serves the channel, on a port it announces while it's on screen ([TvApp.find]). Only
///   a Fire TV can open it for us ([DialTv]).
const _port = 8001;
const _appId = 'YouPipeTV1.YouPipe';
const _channel = 'com.youpipe.tv.link';

/// The first version of the TV app that listens to the phone.
const _minVersion = [1, 0, 13];

/// A button of the TV's remote; the name is what the TV app expects.
enum TvKey { up, down, left, right, ok, back }

/// A YouPipe TV app on an Android TV, as it announces itself.
typedef TvAppAddress = ({String name, String host, int port});

abstract final class TvApp {
  static Uri _app(String host) => Uri.http('$host:$_port', '/api/v2/applications/$_appId');

  /// The YouPipe TV apps open on Android TVs on this Wi-Fi. Takes about 3 s, or less when the one at [host]
  /// is found; never throws.
  static Future<List<TvAppAddress>> find({String? host}) async {
    try {
      final found = await CastRelay.channel.invokeListMethod<Map<Object?, Object?>>('findTvApps', {'host': host});
      return [
        for (final f in found ?? const <Map<Object?, Object?>>[])
          (name: f['name'] as String, host: f['host'] as String, port: f['port'] as int),
      ];
    } catch (e) {
      debugPrint('YouPipe: looking for TV apps: $e');
      return const [];
    }
  }

  /// Whether the Samsung TV at [host] has a YouPipe TV app that can take the phone's commands. Never throws.
  static Future<bool> available(String host) async {
    try {
      final app = jsonDecode(await _request('GET', _app(host))) as Map<String, Object?>;
      return supports(app['version'] as String?);
    } catch (_) {
      return false; // Not a Samsung TV, or the app isn't installed.
    }
  }

  /// Opens the app on a Samsung TV, or brings it to the front.
  static Future<void> open(String host) => _request('POST', _app(host));

  @visibleForTesting
  static bool supports(String? version) {
    final m = RegExp(r'^(\d+)\.(\d+)\.(\d+)$').firstMatch(version ?? '');
    if (m == null) return false;
    for (var i = 0; i < 3; i++) {
      final n = int.parse(m.group(i + 1)!);
      if (n != _minVersion[i]) return n > _minVersion[i];
    }
    return true;
  }

  static Future<String> _request(String method, Uri url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final request = await client.openUrl(method, url);
      final response = await request.close().timeout(const Duration(seconds: 4));
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) throw HttpException('HTTP ${response.statusCode}', uri: url);
      return body;
    } finally {
      client.close(force: true);
    }
  }
}

/// A connection to the TV app.
class TvAppSession implements CastSession {
  TvAppSession({required this.host, required String name, required this.onEnded, int? port})
    : port = port ?? _port,
      _status = ValueNotifier(CastStatus(state: CastState.connecting, device: name, tvApp: true));

  final String host;
  final int port;

  /// The app was closed, or the TV was turned off or left the network.
  final VoidCallback onEnded;

  final ValueNotifier<CastStatus> _status;
  final _player = StreamController<RemotePlayer>.broadcast();
  WebSocket? _socket;
  bool _opening = false;
  bool _closed = false;
  Timer? _timer;

  /// Seconds since the TV app's last message. Counted in ticks, so the time the phone was asleep doesn't count.
  int _silence = 0;
  int _ticks = 0;
  static const _reconnectAfter = 8;
  static const _lostAfter = 25;

  /// The last play command, until the TV app confirms it by sending its token back. Status messages before that are
  /// about an earlier video.
  Map<String, Object?>? _pending;
  int _pendingTicks = 0;
  static const _resendEvery = 5;
  static const _giveUpAfter = 20;

  MediaItem? _item;
  RemotePlayer _last = const RemotePlayer(state: RemoteState.idle);
  Completer<void>? _answered;

  @override
  ValueListenable<CastStatus> get status => _status;

  @override
  Stream<RemotePlayer> get player => _player.stream;

  /// Waits for the TV app to answer; false if it doesn't, so the caller can cast some other way.
  Future<bool> connect({Duration timeout = const Duration(seconds: 15)}) async {
    final answered = _answered = Completer<void>();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    unawaited(_openSocket());
    try {
      await answered.future.timeout(timeout);
    } on TimeoutException {
      return false;
    } finally {
      _answered = null;
    }
    if (_closed) return false;
    _status.value = _status.value.copyWith(state: CastState.connected);
    return true;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    if (_status.value.connected) _send({'cmd': 'stop'});
    await _socket?.close().timeout(const Duration(seconds: 1), onTimeout: () {});
    _status.value = const CastStatus();
    await _player.close();
  }

  @override
  Future<String?> load({
    required MediaItem item,
    String? localPath,
    Duration position = Duration.zero,
    bool autoplay = true,
  }) async {
    _item = item;
    _pendingTicks = 0;
    _pending = {
      'cmd': 'play',
      'id': item.id,
      'start': item.isLive == true ? 0 : position.inMilliseconds / 1000,
      'title': item.title,
      'channel': item.artist,
      'token': '${DateTime.now().microsecondsSinceEpoch}',
    };
    _emit(RemotePlayer(state: RemoteState.buffering, position: position, duration: item.duration, videoId: item.id));
    _send(_pending!);
    return null;
  }

  /// After the player was closed on the TV, or the video ended, Play starts it again.
  @override
  Future<void> play() async {
    final item = _item;
    if (_last.state == RemoteState.idle && item != null) {
      await load(item: item, position: _last.finished ? Duration.zero : _last.position);
      return;
    }
    _send({'cmd': 'resume'});
  }

  @override
  Future<void> pause() async => _send({'cmd': 'pause'});

  @override
  Future<void> seek(Duration position) async => _send({'cmd': 'seek', 't': position.inMilliseconds / 1000});

  @override
  Future<void> setVolume(double volume) async {
    _send({'cmd': 'volume', 'volume': volume});
    _status.value = _status.value.copyWith(volume: volume);
  }

  void press(TvKey key) => _send({'cmd': 'key', 'key': key.name});

  void goHome() => _send({'cmd': 'home'});

  Future<void> _openSocket() async {
    if (_opening || _closed) return;
    _opening = true;
    try {
      final old = _socket;
      _socket = null;
      unawaited(old?.close().catchError((_) {}));
      final url = Uri(
        scheme: 'ws',
        host: host,
        port: port,
        path: '/api/v2/channels/$_channel',
        queryParameters: {'name': base64Encode(utf8.encode('YouPipe'))},
      );
      final socket = await WebSocket.connect(
        '$url',
        compression: CompressionOptions.compressionOff,
      ).timeout(const Duration(seconds: 4));
      if (_closed) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.listen(_onMessage, onError: (_) {}, cancelOnError: true);
      _send({'cmd': 'hello'});
    } catch (e) {
      debugPrint('YouPipe: TV app channel: $e');
    } finally {
      _opening = false;
    }
  }

  void _tick() {
    _ticks++;
    _silence++;
    if (_silence >= _lostAfter && _status.value.connected) {
      debugPrint('YouPipe: lost the TV app');
      onEnded();
      return;
    }
    if (_socket == null || _socket!.readyState != WebSocket.open || _silence % _reconnectAfter == 0) {
      unawaited(_openSocket());
    } else if (_ticks % 5 == 0 || _silence > 2) {
      // The TV app reports only while it hears from a phone.
      _send({'cmd': 'hello'});
    }
    final pending = _pending;
    if (pending == null) return;
    _pendingTicks++;
    if (_pendingTicks >= _giveUpAfter) {
      _pending = null;
      _emit(RemotePlayer(state: RemoteState.idle, idleReason: 'error', videoId: pending['id'] as String));
    } else if (_pendingTicks % _resendEvery == 0) {
      _send(pending);
    }
  }

  void _send(Map<String, Object?> command) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    socket.add(
      jsonEncode({
        'method': 'ms.channel.emit',
        'params': {'event': 'cmd', 'to': 'broadcast', 'data': command},
      }),
    );
  }

  void _onMessage(Object? message) {
    if (_closed || message is! String) return;
    try {
      final m = jsonDecode(message);
      if (m is! Map || m['event'] != 'status') return;
      _onStatus((m['data'] as Map).cast<String, Object?>());
    } catch (e) {
      debugPrint('YouPipe: TV app message: $e');
    }
  }

  void _onStatus(Map<String, Object?> s) {
    _silence = 0;
    if (_answered case final answered? when !answered.isCompleted) answered.complete();
    final volume = (s['volume'] as num?)?.toDouble();
    _status.value = _status.value.copyWith(volume: volume ?? 0, volumeControl: volume != null);
    final pending = _pending;
    if (pending != null) {
      if (s['token'] != pending['token']) return;
      _pending = null;
    }
    Duration? time(Object? v) => v is num ? Duration(milliseconds: (v * 1000).round()) : null;
    final (state, reason) = switch (s['state']) {
      'playing' => (RemoteState.playing, null),
      'paused' => (RemoteState.paused, null),
      'loading' => (RemoteState.buffering, null),
      'ended' => (RemoteState.idle, 'finished'),
      'error' => (RemoteState.idle, 'error'),
      _ => (RemoteState.idle, 'canceled'),
    };
    final id = s['id'] as String?;
    // Once the player is closed the TV reports no position: keep the last one, to go on from there.
    final same = id == null || id == _last.videoId;
    _emit(
      RemotePlayer(
        state: state,
        idleReason: reason,
        position: time(s['t']) ?? (same ? _last.position : Duration.zero),
        duration: time(s['d']) ?? (same ? _last.duration : null),
        videoId: id,
        title: s['title'] as String?,
        channel: s['channel'] as String?,
      ),
    );
  }

  void _emit(RemotePlayer update) {
    _last = update;
    if (!_closed) _player.add(update);
  }
}
