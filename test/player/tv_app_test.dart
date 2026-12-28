import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/player/cast.dart';
import 'package:youpipe/player/tv_app.dart';

/// The TV's message channel with the TV app on it: records commands, and answers what a test tells it to.
class _FakeTv {
  _FakeTv._(this._server);

  static Future<_FakeTv> start() async {
    final tv = _FakeTv._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    tv._server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      tv._socket = socket;
      socket.listen((m) {
        final command = ((jsonDecode(m as String) as Map)['params'] as Map)['data'] as Map;
        tv.commands.add(command);
        if (command['cmd'] == 'hello' && tv.answers) tv.status({'state': 'idle', 'volume': 0.4});
      });
    });
    return tv;
  }

  final HttpServer _server;
  WebSocket? _socket;
  bool answers = true;
  final commands = <Map<Object?, Object?>>[];

  int get port => _server.port;

  Map<Object?, Object?> last(String cmd) => commands.lastWhere((c) => c['cmd'] == cmd);

  void status(Map<String, Object?> data) => _socket!.add(jsonEncode({'event': 'status', 'data': data}));

  Future<void> stop() => _server.close(force: true);
}

void main() {
  late _FakeTv tv;
  late TvAppSession session;

  setUp(() async {
    tv = await _FakeTv.start();
    session = TvAppSession(host: '127.0.0.1', port: tv.port, name: 'TV', onEnded: () {});
  });
  tearDown(() async {
    await session.close();
    await tv.stop();
  });

  const item = MediaItem(id: 'aqz-KE-bpKQ', title: 'Big Buck Bunny', artist: 'Blender');
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 100));

  test('only TV app versions with the phone link are used', () {
    expect(TvApp.supports('1.0.13'), isTrue);
    expect(TvApp.supports('1.1.0'), isTrue);
    expect(TvApp.supports('2.0.0'), isTrue);
    expect(TvApp.supports('1.0.12'), isFalse);
    expect(TvApp.supports('0.9.99'), isFalse);
    expect(TvApp.supports(null), isFalse);
  });

  test('an Android TV with the app open is one device, whether or not it also casts', () {
    const known = [
      CastDevice(id: 'c1', name: 'Living Room', kind: CastKind.chromecast, host: '192.168.1.5'),
      CastDevice(id: 'c2', name: 'Bedroom', kind: CastKind.chromecast),
    ];
    final all = CastController.withTvApps(known, const [
      (name: 'BRAVIA', host: '192.168.1.5', port: 4000),
      (name: 'Fire TV', host: '192.168.1.6', port: 4001),
    ]);
    expect(
      [for (final d in all) (d.name, d.kind, d.tvPort)],
      const [
        ('Living Room', CastKind.chromecast, 4000),
        ('Bedroom', CastKind.chromecast, null),
        ('Fire TV', CastKind.tvApp, 4001),
      ],
    );
  });

  test('a TV app that never answers is given up on, so casting can fall back', () async {
    tv.answers = false;
    expect(await session.connect(timeout: const Duration(milliseconds: 300)), isFalse);
    expect(session.status.value.connected, isFalse);
  });

  test('plays from the position, and ignores status messages about the video before', () async {
    expect(await session.connect(), isTrue);
    expect(session.status.value.volume, 0.4);
    final updates = <RemotePlayer>[];
    session.player.listen(updates.add);
    await session.load(item: item, position: const Duration(seconds: 60));
    await settle();
    final play = tv.last('play');
    expect((play['id'], play['start']), ('aqz-KE-bpKQ', 60));

    tv.status({'state': 'ended', 'id': 'old45678901', 'token': 'old'});
    await settle();
    expect(updates.where((u) => u.finished), isEmpty);

    tv.status({'state': 'playing', 'id': item.id, 't': 61.5, 'd': 634, 'token': play['token']});
    await settle();
    expect(updates.last.playing, isTrue);
    expect(updates.last.position, const Duration(milliseconds: 61500));

    // Chosen on the TV: the same token, another video.
    tv.status({'state': 'playing', 'id': 'other678901', 'title': 'Other', 't': 1, 'token': play['token']});
    await settle();
    expect((updates.last.videoId, updates.last.title), ('other678901', 'Other'));
  });

  test('Play after the player was closed on the TV opens the video again where it was', () async {
    await session.connect();
    await session.load(item: item);
    await settle();
    final token = tv.last('play')['token'];
    tv.status({'state': 'playing', 'id': item.id, 't': 100, 'd': 634, 'token': token});
    tv.status({'state': 'idle', 'token': token});
    await settle();
    await session.play();
    await settle();
    expect(tv.last('play')['start'], 100);
    expect(tv.commands.where((c) => c['cmd'] == 'resume'), isEmpty);
  });

  test('the remote sends its buttons', () async {
    await session.connect();
    session
      ..press(TvKey.ok)
      ..goHome();
    await settle();
    expect(tv.last('key')['key'], 'ok');
    expect(tv.commands.last['cmd'], 'home');
  });
}
