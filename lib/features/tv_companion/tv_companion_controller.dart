import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'lounge_client.dart';

final tvCompanionProvider = Provider<TvCompanionController>((ref) {
  final controller = TvCompanionController();
  ref.onDispose(controller.dispose);
  return controller;
});

enum CompanionConnection { unlinked, connecting, connected, offline }

class TvPlayback {
  const TvPlayback({required this.videoId, required this.playing, required this.position, this.duration});

  final String videoId;
  final bool playing;
  final Duration position;
  final Duration? duration;

  static Duration? _time(Object? input) {
    final value = double.tryParse('$input');
    if (value == null || !value.isFinite || value < 0 || value > 86400000) return null;
    return Duration(milliseconds: (value * 1000).round());
  }

  static TvPlayback? fromEvent(LoungeEvent event, TvPlayback? previous) {
    final data = event.data;
    final id = data['videoId'];
    final video = id is String
        ? id
        : event.type == 'nowPlaying'
        ? null
        : previous?.videoId;
    if (video == null || !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(video)) return null;
    final same = previous?.videoId == video ? previous : null;
    final state = int.tryParse('${data['state']}');
    final duration = _time(data['duration']) ?? same?.duration;
    final position = _time(data['currentTime']) ?? same?.position ?? Duration.zero;
    return TvPlayback(
      videoId: video,
      playing: state == 1 || (state == null && same?.playing == true),
      position: duration != null && duration > Duration.zero && position > duration ? duration : position,
      duration: duration,
    );
  }
}

/// One optional TV session, separate from the mobile player and the signed-in YouTube account.
class TvCompanionController extends ChangeNotifier with WidgetsBindingObserver {
  TvCompanionController() {
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restore());
  }

  static const _key = 'tv_companion_link';
  static const _enabledKey = 'tv_companion_enabled';
  static const _storage = FlutterSecureStorage();
  final _client = LoungeClient();
  CancelToken? _operation;
  LoungeSession? _session;
  Timer? _retry;
  bool _disposed = false;
  bool _foreground = true;
  bool _restoring = true;
  bool _pairing = false;
  bool _forgetting = false;
  bool _changingEnabled = false;
  bool _enabled = false;
  LinkedTv? _tv;
  TvPlayback? _playback;
  CompanionConnection _connection = CompanionConnection.unlinked;

  LinkedTv? get tv => _tv;
  TvPlayback? get playback => _playback;
  CompanionConnection get connection => _connection;
  bool get enabled => _enabled;
  bool get busy => _restoring || _pairing || _forgetting || _changingEnabled;

  Future<void> _restore() async {
    try {
      final enabled = await _storage.read(key: _enabledKey);
      if (_disposed) return;
      _enabled = enabled == 'true';
      final saved = await _storage.read(key: _key);
      if (_disposed || saved == null) return;
      _tv = LinkedTv(jsonDecode(saved) as Map<String, dynamic>);
    } catch (_) {
      // A missing or invalid local record is equivalent to an unlinked TV.
    } finally {
      _restoring = false;
      if (!_disposed) {
        notifyListeners();
        reconnect();
      }
    }
  }

  Future<bool> setEnabled(bool enabled) async {
    if (_disposed || busy) return false;
    if (_enabled == enabled) return true;
    _changingEnabled = true;
    notifyListeners();
    try {
      await _storage.write(key: _enabledKey, value: enabled.toString());
      if (_disposed) return false;
      _enabled = enabled;
      if (!enabled) {
        _cancelConnection();
        _connection = _tv == null ? CompanionConnection.unlinked : CompanionConnection.offline;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      _changingEnabled = false;
      if (!_disposed) {
        notifyListeners();
        reconnect();
      }
    }
  }

  Future<bool> pair(String code) => _link((operation) => _client.pair(code, operation));

  Future<bool> linkDiscovered(LinkedTv tv) => _link((_) async => tv);

  Future<bool> _link(Future<LinkedTv> Function(CancelToken) resolve) async {
    if (!_enabled || busy || _disposed) return false;
    _pairing = true;
    _cancelConnection();
    final operation = _operation = CancelToken();
    notifyListeners();
    var linked = false;
    try {
      final tv = await resolve(operation);
      if (_disposed || operation.isCancelled) return false;
      await _storage.write(key: _key, value: jsonEncode(tv));
      if (_disposed) return false;
      _tv = tv;
      linked = true;
      return true;
    } catch (_) {
      return false;
    } finally {
      _pairing = false;
      operation.cancel();
      if (identical(_operation, operation)) _operation = null;
      if (!_disposed) {
        notifyListeners();
        if (linked || _tv != null) reconnect();
      }
    }
  }

  Future<bool> forget() async {
    if (busy || _disposed) return false;
    _forgetting = true;
    _cancelConnection();
    notifyListeners();
    try {
      await _storage.delete(key: _key);
      _tv = null;
      _connection = CompanionConnection.unlinked;
      return true;
    } catch (_) {
      return false;
    } finally {
      _forgetting = false;
      if (!_disposed) {
        notifyListeners();
        if (_tv != null) reconnect();
      }
    }
  }

  void reconnect() {
    if (_disposed || !_enabled || !_foreground || busy || _tv == null || _session != null) return;
    if (_operation?.isCancelled == false && _connection == CompanionConnection.connecting) return;
    _cancelConnection();
    final operation = _operation = CancelToken();
    _connection = CompanionConnection.connecting;
    notifyListeners();
    unawaited(_listen(_tv!, operation));
  }

  Future<void> _listen(LinkedTv tv, CancelToken operation) async {
    try {
      final session = await _client.connect(tv, operation);
      if (operation.isCancelled) return;
      _session = session;
      _connection = CompanionConnection.connected;
      notifyListeners();
      unawaited(send(TvCommand.status));
      await for (final event in session.watch()) {
        if (operation.isCancelled) return;
        if (event.type == 'nowPlaying' || event.type == 'onStateChange') {
          _playback = TvPlayback.fromEvent(event, _playback);
          notifyListeners();
        }
      }
    } catch (_) {
      // Transport errors can contain session credentials, so only expose a connection state.
    } finally {
      if (!_disposed && identical(_operation, operation) && !operation.isCancelled) {
        _connectionLost();
      }
    }
  }

  Future<void> send(TvCommand command, {Duration? position}) async {
    final session = _session;
    if (session == null) return;
    try {
      await session.send(command, position: position);
    } catch (_) {
      if (!_disposed && identical(session, _session)) _connectionLost();
    }
  }

  void _connectionLost() {
    _cancelConnection();
    _connection = CompanionConnection.offline;
    notifyListeners();
    if (_foreground) _retry = Timer(const Duration(seconds: 20), reconnect);
  }

  void _cancelConnection() {
    _retry?.cancel();
    _retry = null;
    _operation?.cancel();
    _operation = null;
    _session = null;
    _playback = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      reconnect();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _foreground = false;
      if (!_pairing) _cancelConnection();
      _connection = _tv == null ? CompanionConnection.unlinked : CompanionConnection.offline;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _cancelConnection();
    _client.close();
    super.dispose();
  }
}
