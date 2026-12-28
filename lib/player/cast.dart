import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'dial.dart';
import 'dlna.dart';
import 'tv_app.dart';

/// Casting to the YouPipe TV app, Chromecast (Google Cast SDK) and DLNA renderers such as smart TVs (docs/cast.md).
enum CastState {
  /// Nothing to cast to.
  none,

  /// Devices found, not casting.
  available,
  connecting,
  connected,
}

@immutable
class CastStatus {
  const CastStatus({
    this.state = CastState.none,
    this.device,
    this.volume = 0,
    this.volumeControl = true,
    this.tvApp = false,
  });

  factory CastStatus.fromMap(Map<Object?, Object?> m) => CastStatus(
    state: CastState.values.byName(m['state'] as String? ?? 'none'),
    device: m['device'] as String?,
    volume: (m['volume'] as num?)?.toDouble() ?? 0,
  );

  final CastState state;

  /// The receiver's name while connected, e.g. "Living Room TV".
  final String? device;

  /// Receiver volume, 0..1.
  final double volume;

  /// Whether the receiver lets us set its volume (many Samsung TVs refuse it over DLNA).
  final bool volumeControl;

  /// The YouPipe TV app plays, so the phone can also be its remote ([CastController.press]).
  final bool tvApp;

  bool get connected => state == CastState.connected;

  CastStatus copyWith({CastState? state, String? device, double? volume, bool? volumeControl}) => CastStatus(
    state: state ?? this.state,
    device: device ?? this.device,
    volume: volume ?? this.volume,
    volumeControl: volumeControl ?? this.volumeControl,
    tvApp: tvApp,
  );

  @override
  bool operator ==(Object other) =>
      other is CastStatus &&
      other.state == state &&
      other.device == device &&
      other.volume == volume &&
      other.volumeControl == volumeControl &&
      other.tvApp == tvApp;

  @override
  int get hashCode => Object.hash(state, device, volume, volumeControl, tvApp);
}

enum RemoteState { idle, buffering, playing, paused }

/// One status update from the receiver's player.
@immutable
class RemotePlayer {
  const RemotePlayer({
    required this.state,
    this.idleReason,
    this.position = Duration.zero,
    this.duration,
    this.url,
    this.videoId,
    this.title,
    this.channel,
  });

  factory RemotePlayer.fromMap(Map<Object?, Object?> m) => RemotePlayer(
    state: RemoteState.values.byName(m['state'] as String? ?? 'idle'),
    idleReason: m['idleReason'] as String?,
    position: Duration(milliseconds: (m['positionMs'] as num?)?.toInt() ?? 0),
    duration: switch ((m['durationMs'] as num?)?.toInt()) {
      final ms? when ms > 0 => Duration(milliseconds: ms),
      _ => null,
    },
    url: m['url'] as String?,
  );

  final RemoteState state;

  /// Why the player went idle: `finished`, `error`, `canceled` or `interrupted`.
  final String? idleReason;
  final Duration position;
  final Duration? duration;

  /// The relay URL of the loaded video (as returned by [RemotePlayback.load]).
  final String? url;

  /// What the YouPipe TV app is playing, which may have been chosen on the TV.
  final String? videoId;
  final String? title;
  final String? channel;

  bool get playing => state == RemoteState.playing;
  bool get finished => state == RemoteState.idle && idleReason == 'finished';
  bool get failed => state == RemoteState.idle && idleReason == 'error';

  /// How the notification and the rest of the app should see this state.
  AudioProcessingState get processingState => switch (state) {
    RemoteState.buffering => AudioProcessingState.buffering,
    RemoteState.playing || RemoteState.paused => AudioProcessingState.ready,
    RemoteState.idle when failed => AudioProcessingState.error,
    RemoteState.idle when finished => AudioProcessingState.completed,
    RemoteState.idle => AudioProcessingState.loading,
  };
}

/// What the audio handler needs from a cast session; [CastController] in the app, a fake in tests.
abstract class RemotePlayback {
  ValueListenable<CastStatus> get status;
  Stream<RemotePlayer> get player;

  /// Loads one video on the receiver; returns its relay URL, which [RemotePlayer.url] repeats.
  Future<String?> load({
    required MediaItem item,
    String? localPath,
    Duration position = Duration.zero,
    bool autoplay = true,
  });
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
}

/// A connection made from Dart: to a DLNA renderer or the YouPipe TV app.
abstract class CastSession implements RemotePlayback {
  Future<void> close();
}

enum CastKind {
  chromecast,
  dlna,

  /// Only the YouPipe TV app (a Fire TV, say, which is neither of the others).
  tvApp,
}

/// A device in the Cast sheet.
@immutable
class CastDevice {
  const CastDevice({
    required this.id,
    required this.name,
    required this.kind,
    this.host,
    this.dlna,
    this.tvApp = false,
    this.tvPort,
    this.tvLaunch,
  });

  final String id;
  final String name;
  final CastKind kind;

  /// Its address on the Wi-Fi, when known.
  final String? host;

  /// The YouPipe TV app was found on it. Samsung TVs are asked when they're found as DLNA devices, and again by
  /// [CastController.connect].
  final bool tvApp;

  /// The port of the TV app on an Android TV; null on a Samsung TV, where it's always the same.
  final int? tvPort;

  /// Where a Fire TV opens the TV app ([DialTv]).
  final Uri? tvLaunch;

  /// Set for DLNA devices.
  final DlnaRenderer? dlna;

  @override
  bool operator ==(Object other) => other is CastDevice && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

/// The phone-side audio relay (CastProxy.kt), shared by Chromecast and DLNA.
abstract final class CastRelay {
  static const channel = MethodChannel('youpipe/cast');

  /// Starts the relay and keeps Wi-Fi and the CPU awake while casting.
  static Future<void> start() => channel.invokeMethod('relayStart');

  static Future<void> stop() => channel.invokeMethod('relayStop');

  /// A URL on this phone that serves the video to devices on the LAN, and its content type.
  static Future<({String url, String contentType})> url(String videoId, String? localPath) async {
    final r = await channel.invokeMapMethod<String, Object?>('relayUrl', {'videoId': videoId, 'localPath': localPath});
    return (url: r!['url'] as String, contentType: r['contentType'] as String);
  }
}

/// Chromecast through CastChannel.kt.
class _Chromecast {
  _Chromecast() {
    _events.receiveBroadcastStream().listen((e) {
      final m = e as Map<Object?, Object?>;
      switch (m['type']) {
        case 'state':
          status.value = CastStatus.fromMap(m);
        case 'player':
          player.add(RemotePlayer.fromMap(m));
        case 'routes':
          devices.value = [
            for (final r in (m['routes'] as List).cast<Map<Object?, Object?>>())
              CastDevice(
                id: r['id'] as String,
                name: r['name'] as String,
                kind: CastKind.chromecast,
                host: r['host'] as String?,
              ),
          ];
      }
    }, onError: (Object e) => debugPrint('YouPipe: cast events failed: $e'));
  }

  static const _events = EventChannel('youpipe/cast/events');
  static const _methods = CastRelay.channel;

  final status = ValueNotifier(const CastStatus());
  final devices = ValueNotifier<List<CastDevice>>(const []);
  final player = StreamController<RemotePlayer>.broadcast();

  Future<void> connect(CastDevice device) => _methods.invokeMethod('selectRoute', {'id': device.id});
  Future<void> disconnect() => _methods.invokeMethod('disconnect');

  Future<String?> load({
    required MediaItem item,
    String? localPath,
    required Duration position,
    required bool autoplay,
  }) => _methods.invokeMethod<String>('load', {
    'videoId': item.id,
    'localPath': localPath,
    'title': item.title,
    'artist': item.artist,
    'album': item.album,
    'artUrl': httpArt(item),
    'durationMs': item.duration?.inMilliseconds,
    'positionMs': position.inMilliseconds,
    'autoplay': autoplay,
  });

  Future<void> play() => _methods.invokeMethod('play');
  Future<void> pause() => _methods.invokeMethod('pause');
  Future<void> seek(Duration p) => _methods.invokeMethod('seek', {'positionMs': p.inMilliseconds});
  Future<void> setVolume(double v) => _methods.invokeMethod('setVolume', {'volume': v.clamp(0.0, 1.0)});
}

/// Artwork a receiver can fetch (local artwork paths mean nothing to it).
String? httpArt(MediaItem item) => item.artUri?.scheme.startsWith('http') == true ? item.artUri.toString() : null;

/// Everything casting in one place: the device list (Chromecast and DLNA), the connection, and the
/// [RemotePlayback] the cast bridge drives. Only one device is connected at a time.
class CastController with WidgetsBindingObserver implements RemotePlayback {
  CastController() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _chromecast = _Chromecast();
    _chromecast!.status.addListener(_update);
    _chromecast!.devices.addListener(_update);
    _chromecast!.player.stream.listen((p) {
      if (_chromecast!.status.value.connected) _player.add(p);
    });
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
  }

  _Chromecast? _chromecast;
  CastSession? _session;
  StreamSubscription<RemotePlayer>? _sessionPlayer;

  /// Shown while looking for the TV app on the chosen device.
  CastStatus? _opening;

  /// Counts [connect] and [disconnect] calls, so a slow one notices that a later one replaced it.
  int _attempt = 0;
  List<CastDevice> _dlnaDevices = const [];

  /// Android TVs with the YouPipe TV app open.
  List<TvAppAddress> _tvApps = const [];

  /// Fire TVs with the YouPipe TV app installed.
  List<DialTv> _dialTvs = const [];
  bool _searching = false;

  final _status = ValueNotifier(const CastStatus());
  final _player = StreamController<RemotePlayer>.broadcast();

  /// Devices for the Cast sheet, Chromecasts first.
  final devices = ValueNotifier<List<CastDevice>>(const []);

  /// The device being cast to, if any.
  final connectedDevice = ValueNotifier<CastDevice?>(null);

  @override
  ValueListenable<CastStatus> get status => _status;

  @override
  Stream<RemotePlayer> get player => _player.stream;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  /// Looks for DLNA renderers and TV apps again (Chromecasts are found by the Cast SDK while the app is open).
  Future<void> refresh() async {
    if (_searching) return;
    _searching = true;
    final apps = TvApp.find();
    final dial = DialTv.discover();
    try {
      final found = await DlnaRenderer.discover();
      CastDevice device(DlnaRenderer r, {bool tvApp = false}) =>
          CastDevice(id: r.udn, name: r.name, kind: CastKind.dlna, host: r.avTransport.host, dlna: r, tvApp: tvApp);
      if (_dlnaDevices.isEmpty) {
        _dlnaDevices = [for (final r in found) device(r)];
        _update();
      }
      _dlnaDevices = await Future.wait(
        found.map((r) async => device(r, tvApp: await TvApp.available(r.avTransport.host))),
      );
      _update();
    } catch (e) {
      debugPrint('YouPipe: DLNA discovery failed: $e');
    } finally {
      _tvApps = await apps;
      _dialTvs = await dial;
      _update();
      _searching = false;
    }
  }

  Future<void> connect(CastDevice device) async {
    if (connectedDevice.value == device) return;
    await disconnect();
    final attempt = ++_attempt;
    connectedDevice.value = device;
    _opening = CastStatus(state: CastState.connecting, device: device.name);
    _update();
    // The YouPipe TV app first; without it, or when it doesn't answer, the phone relays the video.
    if (await _connectTvApp(device, attempt) || attempt != _attempt) return;
    _opening = null;
    if (device.kind == CastKind.tvApp) {
      // Nothing else on this TV to cast to.
      await disconnect();
      return;
    }
    if (device.kind == CastKind.chromecast) {
      await _chromecast?.connect(device);
      return;
    }
    final session = DlnaSession(device.dlna!, onEnded: _onSessionEnded);
    _attach(session);
    await session.connect();
  }

  /// False when [device] has no YouPipe TV app, or it can't be reached.
  Future<bool> _connectTvApp(CastDevice device, int attempt) async {
    final host = device.host;
    if (host == null) return false;
    // Open on an Android TV, unless it was closed since it was found.
    if (device.tvPort case final port?) {
      if (await _joinTvApp(device, host, port, const Duration(seconds: 6), attempt)) return true;
    }
    try {
      if (device.tvLaunch case final launch?) {
        if (attempt != _attempt) return false;
        await DialTv.open(launch);
        // A cold start takes a Fire TV a while; the app announces its port once it's on screen.
        final deadline = DateTime.now().add(const Duration(seconds: 25));
        while (attempt == _attempt && DateTime.now().isBefore(deadline)) {
          final app = (await TvApp.find(host: host)).where((a) => a.host == host).firstOrNull;
          if (app != null && await _joinTvApp(device, host, app.port, const Duration(seconds: 6), attempt)) return true;
        }
        return false;
      }
      if (device.tvPort != null || !await TvApp.available(host) || attempt != _attempt) return false;
      await TvApp.open(host);
    } catch (e) {
      debugPrint('YouPipe: opening the TV app failed: $e');
      return false;
    }
    return _joinTvApp(device, host, null, const Duration(seconds: 15), attempt);
  }

  Future<bool> _joinTvApp(CastDevice device, String host, int? port, Duration timeout, int attempt) async {
    if (attempt != _attempt) return false;
    final session = TvAppSession(host: host, port: port, name: device.name, onEnded: _onSessionEnded);
    _attach(session);
    final connected = await session.connect(timeout: timeout);
    debugPrint('YouPipe: TV app on ${device.name}: ${connected ? 'connected' : 'no answer'}');
    if (!connected && _session == session) await _detach();
    return connected;
  }

  void _attach(CastSession session) {
    _session = session;
    session.status.addListener(_update);
    _sessionPlayer = session.player.listen(_player.add);
    _update();
  }

  Future<void> _detach() async {
    final session = _session;
    _session = null;
    if (session == null) return;
    session.status.removeListener(_update);
    await _sessionPlayer?.cancel();
    _sessionPlayer = null;
    await session.close();
  }

  /// The remote's buttons, while [CastStatus.tvApp].
  void press(TvKey key) {
    if (_session case final TvAppSession tv) tv.press(key);
  }

  void goHome() {
    if (_session case final TvAppSession tv) tv.goHome();
  }

  Future<void> disconnect() async {
    _attempt++;
    _opening = null;
    await _detach();
    if (_chromecast?.status.value.state case CastState.connected || CastState.connecting) {
      await _chromecast?.disconnect();
    }
    connectedDevice.value = null;
    _update();
  }

  void _onSessionEnded() => unawaited(disconnect());

  /// [known] with the ones the TV app is on marked, then the TVs that only the app was found on: open ([apps]), or
  /// installed on a Fire TV ([dial]).
  @visibleForTesting
  static List<CastDevice> withTvApps(List<CastDevice> known, List<TvAppAddress> apps, [List<DialTv> dial = const []]) {
    final ports = {for (final a in apps) a.host: a.port};
    final launch = {for (final d in dial) d.host: d.app};
    // The TV's own name rather than the app's.
    final names = {for (final a in apps) a.host: a.name, for (final d in dial) d.host: d.name};
    final hosts = {for (final d in known) d.host};
    return [
      for (final d in known)
        if (names.containsKey(d.host))
          CastDevice(
            id: d.id,
            name: d.name,
            kind: d.kind,
            host: d.host,
            dlna: d.dlna,
            tvApp: true,
            tvPort: ports[d.host],
            tvLaunch: launch[d.host],
          )
        else
          d,
      for (final MapEntry(key: host, value: name) in names.entries)
        if (!hosts.contains(host))
          CastDevice(
            id: 'tv:$host',
            name: name,
            kind: CastKind.tvApp,
            host: host,
            tvApp: true,
            tvPort: ports[host],
            tvLaunch: launch[host],
          ),
    ];
  }

  void _update() {
    final chromecast = _chromecast?.status.value ?? const CastStatus();
    final session = _session?.status.value ?? _opening;
    devices.value = withTvApps([...?_chromecast?.devices.value, ..._dlnaDevices], _tvApps, _dialTvs);
    if (chromecast.state == CastState.connected || chromecast.state == CastState.connecting) {
      _status.value = chromecast;
      if (connectedDevice.value?.kind != CastKind.chromecast) {
        connectedDevice.value = devices.value
            .where((d) => d.kind == CastKind.chromecast && d.name == chromecast.device)
            .firstOrNull;
      }
    } else if (session != null) {
      _status.value = session;
    } else {
      if (connectedDevice.value?.kind == CastKind.chromecast) connectedDevice.value = null;
      _status.value = CastStatus(state: devices.value.isEmpty ? CastState.none : CastState.available);
    }
  }

  RemotePlayback? get _active =>
      _session ?? (_chromecast?.status.value.connected == true ? _ChromecastPlayback(this) : null);

  @override
  Future<String?> load({
    required MediaItem item,
    String? localPath,
    Duration position = Duration.zero,
    bool autoplay = true,
  }) async => _active?.load(item: item, localPath: localPath, position: position, autoplay: autoplay);

  @override
  Future<void> play() => _command('play', (p) => p.play());

  @override
  Future<void> pause() => _command('pause', (p) => p.pause());

  /// Some renderers refuse seeking (Samsung TVs over DLNA); the video then carries on where it was.
  @override
  Future<void> seek(Duration position) => _command('seek', (p) => p.seek(position));

  @override
  Future<void> setVolume(double volume) => _command('volume', (p) => p.setVolume(volume.clamp(0.0, 1.0)));

  /// Transport commands never throw: a device that refuses one just keeps its state, which the
  /// next status update shows.
  Future<void> _command(String name, Future<void> Function(RemotePlayback p) run) async {
    final active = _active;
    if (active == null) return;
    try {
      await run(active);
    } catch (e) {
      debugPrint('YouPipe: cast $name failed: $e');
    }
  }
}

/// The Chromecast side of [CastController] as a [RemotePlayback].
class _ChromecastPlayback implements RemotePlayback {
  _ChromecastPlayback(this._c);

  final CastController _c;

  _Chromecast get _cc => _c._chromecast!;

  @override
  ValueListenable<CastStatus> get status => _cc.status;

  @override
  Stream<RemotePlayer> get player => _cc.player.stream;

  @override
  Future<String?> load({
    required MediaItem item,
    String? localPath,
    Duration position = Duration.zero,
    bool autoplay = true,
  }) => _cc.load(item: item, localPath: localPath, position: position, autoplay: autoplay);

  @override
  Future<void> play() => _cc.play();

  @override
  Future<void> pause() => _cc.pause();

  @override
  Future<void> seek(Duration position) => _cc.seek(position);

  @override
  Future<void> setVolume(double volume) => _cc.setVolume(volume);
}
