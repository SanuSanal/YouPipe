import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
import 'package:youpipe/features/tv_companion/dial_discovery.dart';
import 'package:youpipe/features/tv_companion/lounge_client.dart';
import 'package:youpipe/features/tv_companion/tv_companion_controller.dart';

String _frame(Object data) {
  final json = jsonEncode(data);
  return '${json.length}\n$json';
}

class _TvAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.uri.path;
    if (path.endsWith('/get_screen')) {
      return _json({
        'screen': {'screenId': 'sample-tv', 'name': 'Sala'},
      });
    }
    if (path.endsWith('/get_lounge_token_batch')) {
      return _json({
        'screens': [
          {'screenId': 'sample-tv', 'loungeToken': 'fake-session-token'},
        ],
      });
    }
    final rid = options.queryParameters['RID'];
    if (rid == '1') {
      return ResponseBody.fromString(
        _frame([
          [
            0,
            ['c', 'sample-session'],
          ],
          [
            1,
            ['S', 'sample-gsession'],
          ],
          [
            2,
            [
              'nowPlaying',
              {'videoId': 'sample_1234', 'state': '1', 'currentTime': '26.5', 'duration': '90'},
            ],
          ],
        ]),
        200,
      );
    }
    if (rid == 'rpc') {
      final bytes = utf8.encode(
        _frame([
          [
            3,
            [
              'onStateChange',
              {'state': '2', 'currentTime': '27.25'},
            ],
          ],
        ]),
      );
      return ResponseBody(Stream.fromIterable(bytes.map((byte) => Uint8List.fromList([byte]))), 200);
    }
    return ResponseBody.fromString(_frame([0, -1, 0]), 200);
  }

  ResponseBody _json(Object data) => ResponseBody.fromString(
    jsonEncode(data),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

void main() {
  test('DIAL accepts only HTTP addresses on the responding private peer', () {
    expect(DialDiscovery.localUri('http://192.168.1.8:8008/apps', '192.168.1.8'), isNotNull);
    expect(DialDiscovery.localUri('http://192.168.1.9/apps', '192.168.1.8'), isNull);
    expect(DialDiscovery.localUri('http://example.com/apps', '192.168.1.8'), isNull);
    expect(DialDiscovery.localUri('http://8.8.8.8/apps', '8.8.8.8'), isNull);
  });

  test('DIAL only links a running YouTube session with a screen identifier', () {
    final active = DialDiscovery.parseApp(
      XmlDocument.parse(
        '<service xmlns="urn:dial-multiscreen-org:schemas:dial"><state>running</state>'
        '<additionalData><screenId>screen_123</screenId></additionalData></service>',
      ),
      'TV de prueba',
    );
    expect(active.tv?.id, 'screen_123');
    final stopped = DialDiscovery.parseApp(
      XmlDocument.parse(
        '<service><state>stopped</state><additionalData><screenId>screen_123</screenId></additionalData></service>',
      ),
      'TV de prueba',
    );
    expect(stopped.tv, isNull);
  });

  test('Lounge framing accepts split and consecutive messages with Unicode', () {
    final frames = LoungeFrames();
    final results = <Object?>[];
    final payload = _frame(['Sala 🛋']) + _frame(['play']);
    for (var index = 0; index < payload.length; index++) {
      results.addAll(frames.add(payload.substring(index, index + 1)));
    }
    expect(results, [
      ['Sala 🛋'],
      ['play'],
    ]);
  });

  test('TV code links a screen, reads remote playback and sends controls to its session', () async {
    final adapter = _TvAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = LoungeClient(client: dio);
    final cancel = CancelToken();
    addTearDown(client.close);

    final tv = await client.pair('123 456 789 012', cancel);
    final session = await client.connect(tv, cancel);
    final events = await session.watch().take(2).toList();
    await session.send(TvCommand.seek, position: const Duration(milliseconds: 34500));
    await session.send(TvCommand.pause);
    cancel.cancel();

    expect(tv.name, 'Sala');
    final starting = TvPlayback.fromEvent(events.first, null)!;
    expect(starting.videoId, 'sample_1234');
    expect(starting.playing, isTrue);
    expect(starting.position, const Duration(milliseconds: 26500));
    final updated = TvPlayback.fromEvent(events.last, starting)!;
    expect(updated.videoId, starting.videoId);
    expect(updated.playing, isFalse);
    expect(updated.duration, const Duration(seconds: 90));
    expect(updated.position, const Duration(milliseconds: 27250));
    expect(adapter.requests.first.data, {'pairing_code': '123456789012'});
    final commands = adapter.requests.where((request) => request.queryParameters['RID'] is int).toList();
    expect(commands.map((command) => command.data['req0__sc']), ['seekTo', 'pause']);
    expect(commands.first.data['req0_newTime'], 34.5);
    expect(commands.last.queryParameters['SID'], 'sample-session');
    expect(adapter.requests.every((request) => request.uri.host == 'www.youtube.com'), isTrue);
    expect(adapter.requests.every((request) => request.headers['cookie'] == null), isTrue);
  });

  test('commands issued while the initial status request is pending are sent in order', () async {
    final adapter = _TvAdapter();
    final client = LoungeClient(client: Dio()..httpClientAdapter = adapter);
    final cancel = CancelToken();
    addTearDown(client.close);

    final session = await client.connect(LinkedTv({'screenId': 'sample-tv'}), cancel);
    await Future.wait([session.send(TvCommand.status), session.send(TvCommand.pause), session.send(TvCommand.play)]);

    final commands = adapter.requests.where((request) => request.queryParameters['RID'] is int);
    expect(commands.map((request) => request.data['req0__sc']), ['getNowPlaying', 'pause', 'play']);
    expect(commands.map((request) => request.queryParameters['RID']), [2, 3, 4]);
  });

  test('a malformed pairing code is rejected before a network request', () async {
    final adapter = _TvAdapter();
    final client = LoungeClient(client: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    await expectLater(client.pair('https://example.com', CancelToken()), throwsFormatException);
    expect(adapter.requests, isEmpty);
  });
}
