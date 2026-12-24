import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

typedef LoungeEvent = ({String type, Map<String, dynamic> data});

class LinkedTv {
  LinkedTv(Map<String, dynamic> data)
    : id = data['screenId'] as String,
      name = data['name'] as String? ?? 'YouTube TV' {
    if (id.isEmpty) throw const FormatException('Missing TV identifier');
  }

  final String id;
  final String name;

  Map<String, String> toJson() => {'screenId': id, 'name': name};
}

enum TvCommand {
  status('getNowPlaying'),
  play('play'),
  pause('pause'),
  previous('previous'),
  next('next'),
  seek('seekTo');

  const TvCommand(this.wireName);
  final String wireName;
}

/// The TV-code flow uses its own client so account cookies and account headers never enter this session.
class LoungeClient {
  LoungeClient({Dio? client}) : _client = client ?? Dio();

  final Dio _client;
  static const _base = 'https://www.youtube.com/api/lounge';
  static const _bind = '$_base/bc/bind';
  static const _requestTimeout = Duration(seconds: 12);
  static const _name = 'YouPipe';

  Options _form() => Options(
    contentType: Headers.formUrlEncodedContentType,
    followRedirects: false,
    receiveTimeout: _requestTimeout,
    sendTimeout: _requestTimeout,
  );

  Future<LinkedTv> pair(String code, CancelToken cancel) async {
    final digits = code.replaceAll(RegExp(r'\s+'), '');
    if (!RegExp(r'^[0-9]{6,16}$').hasMatch(digits)) throw const FormatException('Invalid TV code');
    final reply = await _client.post<Map<String, dynamic>>(
      '$_base/pairing/get_screen',
      data: {'pairing_code': digits},
      options: _form(),
      cancelToken: cancel,
    );
    final screen = reply.data?['screen'];
    if (screen is! Map<String, dynamic> || screen['screenId'] is! String) {
      throw const FormatException('Missing TV pairing data');
    }
    return LinkedTv(screen);
  }

  Future<LoungeSession> connect(LinkedTv tv, CancelToken cancel) async {
    final response = await _client.post<Map<String, dynamic>>(
      '$_base/pairing/get_lounge_token_batch',
      data: {'screen_ids': tv.id},
      options: _form(),
      cancelToken: cancel,
    );
    final screens = response.data?['screens'];
    final screen = screens is List
        ? screens.whereType<Map<String, dynamic>>().where((item) => item['screenId'] == tv.id).firstOrNull
        : null;
    final token = screen?['loungeToken'];
    if (token is! String || token.isEmpty) throw const FormatException('Missing TV session');

    final random = Random.secure();
    final deviceId = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final reply = await _client.post<String>(
      _bind,
      queryParameters: {'RID': '1', 'VER': '8', 'CVER': '1', 'auth_failure_option': 'send_error'},
      data: {
        'app': 'web',
        'mdx-version': '3',
        'name': _name,
        'id': deviceId,
        'device': 'REMOTE_CONTROL',
        'magnaKey': 'cloudPairedDevice',
        'ui': 'false',
        'loungeIdToken': token,
      },
      options: _form().copyWith(responseType: ResponseType.plain),
      cancelToken: cancel,
    );
    final session = LoungeSession._(this, token, cancel);
    for (final frame in LoungeFrames().add(reply.data ?? '')) {
      session._initialEvents.addAll(session._events(frame));
    }
    if (session._sid == null || session._gsession == null) throw const FormatException('TV session was not accepted');
    return session;
  }

  void close() => _client.close(force: true);
}

/// BrowserChannel responses are a decimal length, a line break, and a JSON payload of that length.
class LoungeFrames {
  String _pending = '';
  int? _length;

  Iterable<Object?> add(String text) sync* {
    _pending += text;
    while (_pending.isNotEmpty) {
      if (_length == null) {
        final end = _pending.indexOf('\n');
        if (end < 0 && _pending.length < 16) return;
        final length = end < 0 ? null : int.tryParse(_pending.substring(0, end).trim());
        if (length == null || length < 1 || length > 1024 * 1024) {
          throw const FormatException('Invalid TV response frame');
        }
        _length = length;
        _pending = _pending.substring(end + 1);
      }
      final length = _length!;
      if (_pending.length < length) return;
      final payload = _pending.substring(0, length);
      _pending = _pending.substring(length);
      _length = null;
      yield jsonDecode(payload);
    }
  }
}

class LoungeSession {
  LoungeSession._(this._lounge, this._token, this.cancel);

  final LoungeClient _lounge;
  final String _token;
  final CancelToken cancel;
  final _initialEvents = <LoungeEvent>[];
  String? _sid;
  String? _gsession;
  int _eventId = 0;
  int _nextRequest = 2;
  Future<void> _pendingCommand = Future<void>.value();

  Map<String, Object?> get _parameters => {
    'VER': '8',
    'v': '2',
    'SID': _sid,
    'gsessionid': _gsession,
    'AID': _eventId,
    'loungeIdToken': _token,
    'name': LoungeClient._name,
    'device': 'REMOTE_CONTROL',
    'app': 'youtube-desktop',
  };

  Iterable<LoungeEvent> _events(Object? frame) sync* {
    if (frame is! List) return;
    for (final entry in frame) {
      if (entry is! List || entry.length < 2 || entry[0] is! int) continue;
      final id = entry[0] as int;
      if (id < _eventId) continue;
      _eventId = id;
      final event = entry[1];
      if (event is! List || event.isEmpty || event[0] is! String) continue;
      final type = event[0] as String;
      final arg = event.length > 1 ? event[1] : null;
      if (type == 'c' && arg is String) {
        _sid = arg;
      } else if (type == 'S' && arg is String) {
        _gsession = arg;
      } else if (type == 'stop' || type == 'loungeScreenDisconnected') {
        throw StateError('TV disconnected');
      } else if (arg is Map<String, dynamic>) {
        yield (type: type, data: arg);
      }
    }
  }

  Stream<LoungeEvent> watch() async* {
    yield* Stream.fromIterable(_initialEvents);
    _initialEvents.clear();
    while (!cancel.isCancelled) {
      final reply = await _lounge._client.get<ResponseBody>(
        LoungeClient._bind,
        queryParameters: {..._parameters, 'RID': 'rpc', 'CI': '0', 'TYPE': 'xmlhttp'},
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          receiveTimeout: const Duration(seconds: 95),
        ),
        cancelToken: cancel,
      );
      final frames = LoungeFrames();
      final stream = reply.data!.stream.cast<List<int>>().transform(utf8.decoder);
      var received = false;
      await for (final text in stream) {
        received = true;
        for (final frame in frames.add(text)) {
          yield* Stream.fromIterable(_events(frame));
        }
      }
      if (!received) await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  Future<void> send(TvCommand command, {Duration? position}) {
    final result = _pendingCommand.then((_) async {
      if (cancel.isCancelled) return;
      final request = _nextRequest++;
      await _lounge._client.post<String>(
        LoungeClient._bind,
        queryParameters: {..._parameters, 'RID': request, 'CVER': '1'},
        data: {
          'count': '1',
          'ofs': request - 1,
          'req0__sc': command.wireName,
          if (command == TvCommand.seek && position != null) 'req0_newTime': position.inMilliseconds / 1000,
        },
        options: _lounge._form().copyWith(responseType: ResponseType.plain),
        cancelToken: cancel,
      );
    });
    _pendingCommand = result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }
}
