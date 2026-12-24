import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

import 'lounge_client.dart';

typedef DialScreen = ({String name, String status, LinkedTv? tv});

class DialDiscovery {
  static const _channel = MethodChannel('youpipe/dial_discovery');

  static Uri? localUri(String? value, String peer) {
    final address = InternetAddress.tryParse(peer);
    if (address == null || address.type != InternetAddressType.IPv4) return null;
    final bytes = address.rawAddress;
    if (bytes[0] != 10 &&
        !(bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) &&
        !(bytes[0] == 192 && bytes[1] == 168)) {
      return null;
    }
    final uri = value == null ? null : Uri.tryParse(value);
    return uri != null && uri.scheme == 'http' && uri.host == peer && uri.userInfo.isEmpty ? uri : null;
  }

  static Future<List<DialScreen>?> discover() async {
    if (await _channel.invokeMethod<bool>('wifi') != true) return null;
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final endpoints = <Uri>{};
    final location = RegExp(r'^location:[ \t]*(\S+)', caseSensitive: false, multiLine: true);
    final sub = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      for (var count = 0; count < 64; count++) {
        final packet = socket.receive();
        if (packet == null) break;
        final url = location.firstMatch(latin1.decode(packet.data))?.group(1);
        final verified = localUri(url, packet.address.address);
        if (verified != null && endpoints.length < 16) endpoints.add(verified);
      }
    });
    try {
      final query = ascii.encode(
        'M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\n'
        'MX: 2\r\nST: urn:dial-multiscreen-org:service:dial:1\r\n\r\n',
      );
      socket.send(query, InternetAddress('239.255.255.250'), 1900);
      await Future<void>.delayed(const Duration(seconds: 3));
    } finally {
      await sub.cancel();
      socket.close();
    }
    final devices = await Future.wait(endpoints.map(_describe));
    final seen = <String>{};
    return [
      for (final device in devices)
        if (seen.add(device.tv?.id ?? device.name)) device,
    ];
  }

  static Future<DialScreen> _describe(Uri location) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2)
      ..findProxy = (_) => 'DIRECT';
    var name = location.host;
    try {
      return await (() async {
        final description = await _get(client, location, location.host);
        if (description.statusCode != 200) {
          return (name: name, status: 'HTTP ${description.statusCode}', tv: null);
        }
        final applicationUrl = localUri(description.headers.value('Application-URL'), location.host);
        name = _field(await _xml(description), 'friendlyName') ?? name;
        if (applicationUrl == null) return (name: name, status: 'No YouTube session shared', tv: null);
        final url = applicationUrl.replace(
          pathSegments: [...applicationUrl.pathSegments.where((part) => part.isNotEmpty), 'YouTube'],
          query: '',
          fragment: '',
        );
        final app = await _get(client, url, location.host);
        if (app.statusCode != 200) return (name: name, status: 'HTTP ${app.statusCode}', tv: null);
        return parseApp(await _xml(app), name);
      })().timeout(const Duration(seconds: 5));
    } catch (_) {
      return (name: name, status: 'Could not read TV status', tv: null);
    } finally {
      client.close(force: true);
    }
  }

  static Future<HttpClientResponse> _get(HttpClient client, Uri uri, String peer) {
    if (localUri(uri.toString(), peer) == null) throw const FormatException('Unexpected DIAL peer');
    // DIAL defines plain HTTP. This exception is scoped to one GET to the verified LAN peer.
    return runZoned(() async {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      return request.close();
    }, zoneValues: {#flutter.io.allow_http: true});
  }

  static Future<XmlDocument> _xml(HttpClientResponse response) async {
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 65536) throw const FormatException('DIAL response too large');
      bytes.addAll(chunk);
    }
    final text = utf8.decode(bytes);
    if (text.contains('<!DOCTYPE')) throw const FormatException('Unexpected DIAL document declaration');
    return XmlDocument.parse(text);
  }

  static String? _field(XmlNode node, String name) => node.descendants
      .whereType<XmlElement>()
      .where((element) => element.name.local == name)
      .firstOrNull
      ?.innerText
      .trim();

  static DialScreen parseApp(XmlDocument app, String name) {
    final root = app.rootElement;
    final state = _field(root, 'state');
    final additional = root.childElements.where((node) => node.name.local == 'additionalData').firstOrNull;
    final id = additional == null ? null : _field(additional, 'screenId');
    final tv =
        root.name.local == 'service' &&
            state == 'running' &&
            id != null &&
            RegExp(r'^[A-Za-z0-9_-]{6,128}$').hasMatch(id)
        ? LinkedTv({'screenId': id, 'name': name})
        : null;
    return (name: name, status: tv == null ? 'No YouTube session shared' : 'YouTube available', tv: tv);
  }
}
