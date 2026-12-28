import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/player/cast.dart';
import 'package:youpipe/player/dial.dart';

/// A Fire TV's DIAL server.
void main() {
  late HttpServer server;
  late Uri description;
  var installed = true;
  late String apps;
  final requests = <String>[];

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final root = 'http://127.0.0.1:${server.port}';
    description = Uri.parse('$root/dd.xml');
    apps = '$root/apps/';
    installed = true;
    requests.clear();
    server.listen((r) async {
      requests.add('${r.method} ${r.uri.path} ${r.headers.value('origin')}');
      if (r.uri.path == '/dd.xml') {
        r.response.headers.set('Application-URL', apps);
        r.response.write('<root><device><friendlyName>Fire TV</friendlyName></device></root>');
      } else {
        r.response.statusCode = !installed ? 404 : (r.method == 'POST' ? 201 : 200);
      }
      await r.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  test('a TV with the app is found, and opens it for this app', () async {
    final tv = (await DialTv.describe(description))!;
    expect(tv.name, 'Fire TV');
    await DialTv.open(tv.app);
    expect(requests.last, 'POST /apps/YouPipeTV package:com.youpipe.app');
  });

  test("a TV without the app isn't offered, nor one pointing somewhere else", () async {
    installed = false;
    expect(await DialTv.describe(description), isNull);
    installed = true;
    apps = 'http://example.com/apps/';
    expect(await DialTv.describe(description), isNull);
  });

  test('a Fire TV is listed once, with the port when the app is open', () {
    final launch = Uri.parse('http://192.168.1.6:8009/apps/YouPipeTV');
    final dial = [DialTv(name: 'Fire TV', app: launch)];
    for (final port in [null, 4001]) {
      final d = CastController.withTvApps(const [], [
        if (port != null) (name: 'AFTKM', host: '192.168.1.6', port: port),
      ], dial).single;
      expect((d.name, d.kind, d.tvPort, d.tvLaunch), ('Fire TV', CastKind.tvApp, port, launch));
    }
  });
}
