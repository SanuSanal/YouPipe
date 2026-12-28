import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import 'dlna.dart';

/// A Fire TV with the YouPipe TV app installed. Its DIAL server can open the app, which then announces its port
/// ([TvApp.find]); everything else goes over the app's own channel (docs/cast.md).
@immutable
class DialTv {
  const DialTv({required this.name, required this.app});

  final String name;

  /// The app on the TV's DIAL server: GET says whether it's installed, POST opens it.
  final Uri app;

  String get host => app.host;

  /// As in YouPipe-TV's whisperplay.xml.
  static const _appName = 'YouPipeTV';
  static const _origin = 'package:com.youpipe.app';

  /// The TVs on this Wi-Fi whose DIAL server knows the app. Takes about 4 s; never throws.
  static Future<List<DialTv>> discover() async {
    try {
      final locations = await ssdpSearch('urn:dial-multiscreen-org:service:dial:1');
      final tvs = await Future.wait(locations.map((l) => describe(Uri.parse(l))));
      return {for (final tv in tvs.nonNulls) tv.host: tv}.values.toList();
    } catch (e) {
      debugPrint('YouPipe: DIAL discovery failed: $e');
      return const [];
    }
  }

  /// The TV whose description is at [location], or null when the app isn't on it.
  @visibleForTesting
  static Future<DialTv?> describe(Uri location) async {
    try {
      final (description, headers) = await _request('GET', location);
      final apps = Uri.parse(headers.value('application-url') ?? '');
      // Only the TV itself, not wherever it points.
      if (apps.scheme != 'http' || apps.host != location.host) return null;
      final base = apps.path.endsWith('/') ? apps.path : '${apps.path}/';
      final app = apps.replace(path: '$base$_appName');
      await _request('GET', app); // 404 without the app
      final name = XmlDocument.parse(description).findAllElements('friendlyName').firstOrNull?.innerText.trim();
      return DialTv(name: name == null || name.isEmpty ? app.host : name, app: app);
    } catch (_) {
      return null;
    }
  }

  /// Opens the app on the TV, or brings it to the front.
  static Future<void> open(Uri app) => _request('POST', app);

  static Future<(String, HttpHeaders)> _request(String method, Uri url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final request = await client.openUrl(method, url);
      request.headers.set('Origin', _origin);
      request.contentLength = 0;
      final response = await request.close().timeout(const Duration(seconds: 6));
      final body = await utf8.decodeStream(response).timeout(const Duration(seconds: 4));
      if (response.statusCode ~/ 100 != 2) throw HttpException('HTTP ${response.statusCode}', uri: url);
      return (body, response.headers);
    } finally {
      client.close(force: true);
    }
  }
}
