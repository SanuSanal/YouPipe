import 'dart:convert';

import 'package:dio/dio.dart';

import 'auth.dart';
import 'clients.dart';
import 'json_nav.dart';
import 'models.dart';
import 'parsers.dart';

export 'models.dart';

class InnerTubeException implements Exception {
  InnerTubeException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'InnerTubeException($statusCode): $message';
}

/// Search filters, as the `params` blobs youtube.com sends for its filter chips.
enum SearchFilter {
  videos('Videos', 'EgIQAQ%3D%3D'),
  shorts('Shorts', 'EgIQCQ%3D%3D'),
  channels('Channels', 'EgIQAg%3D%3D'),
  playlists('Playlists', 'EgIQAw%3D%3D'),
  live('Live', 'EgJAAQ%3D%3D');

  const SearchFilter(this.label, this.params);
  final String label;
  final String params;
}

/// YouTube (www.youtube.com) InnerTube client for browse/search/next/reel. Pure Dart, no Flutter imports.
class InnerTube {
  InnerTube({Dio? dio, this.hl = 'en', this.gl = 'US', this.visitorData})
    : _dio =
          dio ??
          Dio(BaseOptions(connectTimeout: const Duration(seconds: 15), receiveTimeout: const Duration(seconds: 20)));

  final Dio _dio;
  String hl;
  String gl;

  /// Anonymous session id. Without it YouTube serves degraded/generic responses.
  String? visitorData;

  /// A newer WEB client version from the remote config (docs/remote_config.md); null uses the built-in one.
  String? clientVersion;

  /// Google session cookie (from the sign-in WebView). When set, requests are authenticated (docs/account.md).
  String? cookie;
  (int, String?) channelSession = (0, null);

  bool get signedIn => isSignedInCookie(cookie);

  Map<String, String> _headers({(String, int, String?)? accountOverride}) {
    final headers = _client.headers(visitorData: visitorData, version: clientVersion);
    final c = accountOverride?.$1 ?? cookie;
    if (c != null && isSignedInCookie(c)) {
      headers['Cookie'] = c;
      headers['Authorization'] = sapisidHashHeader(c)!;
      headers['X-Goog-AuthUser'] = (accountOverride?.$2 ?? channelSession.$1).toString();
      final pageId = accountOverride == null ? channelSession.$2 : accountOverride.$3;
      if (pageId != null) headers['X-Goog-PageId'] = pageId;
      headers['X-Origin'] = 'https://www.youtube.com';
    }
    return headers;
  }

  /// Debug builds save raw responses through this, for re-recording fixtures from the device (docs/testing.md).
  void Function(String endpoint, Json data)? debugDump;

  static const _client = YouTubeClient.web;
  static const _base = 'https://www.youtube.com/youtubei/v1/';

  Future<Json> _post(String endpoint, Json body, {(String, int, String?)? accountOverride, bool dump = true}) async {
    try {
      final context = _client.context(hl: hl, gl: gl, visitorData: visitorData, version: clientVersion);
      final pageId = accountOverride == null ? channelSession.$2 : accountOverride.$3;
      if (pageId != null) context['user'] = {'onBehalfOfUser': pageId};
      final res = await _dio.post<Json>(
        '$_base$endpoint',
        queryParameters: {'prettyPrint': 'false'},
        data: {'context': context, ...body},
        options: Options(
          headers: _headers(accountOverride: accountOverride),
          contentType: Headers.jsonContentType,
          responseType: ResponseType.json,
        ),
      );
      final data = res.data ?? const {};
      if (dump) debugDump?.call(endpoint, data);
      visitorData ??= nav<String>(data, ['responseContext', 'visitorData']);
      return data;
    } on DioException catch (e) {
      throw InnerTubeException(e.message ?? e.type.name, statusCode: e.response?.statusCode);
    }
  }

  /// Fetches a fresh anonymous visitorData if we don't have one yet.
  Future<String?> ensureVisitorData() async {
    if (visitorData != null) return visitorData;
    final data = await _post('visitor_id', const {});
    return visitorData = nav<String>(data, ['responseContext', 'visitorData']);
  }

  /// Home. Signed out, YouTube returns no videos until there's watch history (see [HomeFeed.nudge]).
  Future<HomeFeed> home() async => parseHome(await _post('browse', {'browseId': 'FEwhat_to_watch'}));

  /// Search. [params] is a filter option's params (from [SearchPage.filters]) or a [SearchFilter].
  Future<SearchPage> search(String query, {String? params}) async =>
      parseSearch(await _post('search', {'query': query, 'params': ?params}));

  Future<SearchPage> searchContinuation(String token) async =>
      parseSearch(await _post('search', {'continuation': token}));

  /// Autocomplete, from Google's suggest service (the same one youtube.com uses).
  Future<List<String>> suggestions(String input) async {
    try {
      final res = await _dio.get<List<int>>(
        'https://suggestqueries.google.com/complete/search',
        queryParameters: {'client': 'firefox', 'ds': 'yt', 'hl': hl, 'gl': gl, 'q': input},
        options: Options(responseType: ResponseType.bytes),
      );
      final data = jsonDecode(utf8.decode(res.data ?? const [], allowMalformed: true));
      return (data is List && data.length > 1 && data[1] is List) ? (data[1] as List).whereType<String>().toList() : [];
    } on DioException catch (e) {
      throw InnerTubeException(e.message ?? e.type.name, statusCode: e.response?.statusCode);
    }
  }

  /// The watch page's related videos.
  Future<Paged<YtItem>> related(String videoId) async => parseNextRelated(await _post('next', {'videoId': videoId}));

  Future<({Paged<YtItem> related, List<Chapter> chapters})> watchPage(String videoId) async {
    final data = await _post('next', {'videoId': videoId});
    return (related: parseNextRelated(data), chapters: parseWatchChapters(data));
  }

  Future<Paged<YtItem>> nextContinuation(String token) async => parseList(await _post('next', {'continuation': token}));

  /// The first page of a video's comments (Top comments).
  Future<CommentsPage> comments(String videoId) async {
    final token = findCommentsToken(await _post('next', {'videoId': videoId}));
    if (token == null) return const CommentsPage([], null);
    return commentsContinuation(token);
  }

  /// More comments, a reply thread, or the list re-sorted by a sort chip's token.
  Future<CommentsPage> commentsContinuation(String token) async =>
      parseComments(await _post('next', {'continuation': token}));

  Future<CommentData?> postComment(String params, String text, {bool reply = false}) async {
    final sessionCookie = cookie;
    if (sessionCookie == null || !isSignedInCookie(sessionCookie)) {
      throw InnerTubeException('Sign-in required', statusCode: 401);
    }
    final content = text.trim();
    if (params.isEmpty || content.isEmpty) throw ArgumentError('A comment token and text are required');
    final result = await _post(
      reply ? 'comment/create_comment_reply' : 'comment/create_comment',
      {if (reply) 'createReplyParams': params else 'createCommentParams': params, 'commentText': content},
      accountOverride: (sessionCookie, channelSession.$1, channelSession.$2),
      dump: false,
    );
    final created = parseCreatedComment(result, content);
    if (result['status'] == 'STATUS_SUCCEEDED' || (result['status'] == null && created != null)) return created;
    throw InnerTubeException('YouTube did not confirm the comment');
  }

  Future<void> editComment(String videoId, CommentData comment, String text) async {
    final session = _commentOwnerSession(comment);
    final content = text.trim();
    if (content.isEmpty) throw ArgumentError('A comment needs text');
    final params = comment.editParams ?? base64Encode([..._commentField(1, comment.id), ..._commentField(4, videoId)]);
    final result = await _post(
      'comment/update_comment',
      {'updateCommentParams': params, 'commentText': content},
      accountOverride: session,
      dump: false,
    );
    if (result['status'] != 'STATUS_SUCCEEDED' && parseCreatedComment(result, content)?.id != comment.id) {
      throw InnerTubeException('YouTube did not confirm the edit');
    }
  }

  Future<void> deleteComment(String videoId, CommentData comment) async {
    final session = _commentOwnerSession(comment);
    final action =
        comment.deleteAction ??
        Uri.encodeComponent(base64Encode([8, 6, 16, 2, ..._commentField(3, comment.id), ..._commentField(5, videoId)]));
    final result = await _post(
      'comment/perform_comment_action',
      {
        'actions': [action],
      },
      accountOverride: session,
      dump: false,
    );
    if (result['status'] != 'STATUS_SUCCEEDED' && !commentRemovalConfirmed(result, comment.id)) {
      throw InnerTubeException('YouTube did not confirm the deletion');
    }
  }

  (String, int, String?) _commentOwnerSession(CommentData comment) {
    final sessionCookie = cookie;
    if (sessionCookie == null || !isSignedInCookie(sessionCookie) || !comment.isOwn || comment.id.isEmpty) {
      throw InnerTubeException('The active channel does not own this comment', statusCode: 403);
    }
    return (sessionCookie, channelSession.$1, channelSession.$2);
  }

  // Length-delimited fields in the WEB comment action parameters.
  List<int> _commentField(int field, String value) {
    final bytes = utf8.encode(value);
    var length = bytes.length;
    final output = [field << 3 | 2];
    while (length > 127) {
      output.add(length & 127 | 128);
      length >>= 7;
    }
    return [...output, length, ...bytes];
  }

  Future<String?> resolveChannelHandle(String handle) async {
    if (!handle.startsWith('@') || handle.length < 2) return null;
    final url = Uri.https('www.youtube.com', '/$handle');
    final data = await _post('navigation/resolve_url', {'url': url.toString()});
    final id = nav<String>(data, ['endpoint', 'browseEndpoint', 'browseId']);
    return id != null && RegExp(r'^UC[A-Za-z0-9_-]{22}$').hasMatch(id) ? id : null;
  }

  /// A channel page; [params] picks a tab (from [ChannelPage.tabs]), Home when null.
  Future<ChannelPage> channel(String channelId, {String? params}) async =>
      parseChannel(await _post('browse', {'browseId': channelId, 'params': ?params}, dump: !signedIn), channelId);

  static const videosTabParams = 'EgZ2aWRlb3PyBgQKAjoA';

  /// Duration badges from the first page of a channel's Videos tab.
  Future<Map<String, String>> channelVideoDurations(String channelId) async {
    // The WEB Videos tab params from the channel browse response.
    final page = await channel(channelId, params: videosTabParams);
    return {
      for (final video in page.content.entries.allItems.whereType<VideoItem>())
        if (!video.isLive) video.id: ?video.durationText,
    };
  }

  /// More of a browse list (channel tab, playlist), or a channel tab re-sorted by a [SortChip.token].
  Future<FeedPage> browseContinuation(String token) async =>
      parseFeedPage(await _post('browse', {'continuation': token}));

  Future<PlaylistPage> playlist(String playlistId) async =>
      parsePlaylist(await _post('browse', {'browseId': 'VL$playlistId'}), playlistId);

  // Signed in -----------------------------------------------------------------------------------------------------

  Future<AccountInfo?> accountInfo({(String, int, String?)? accountOverride}) async =>
      parseAccountMenu(await _post('account/account_menu', const {}, accountOverride: accountOverride));

  Future<List<AccountChannel>> accountChannels({(String, int, String?)? accountOverride}) async => parseAccountChannels(
    await _post('account/accounts_list', {
      'requestType': 'ACCOUNTS_LIST_REQUEST_TYPE_CHANNEL_SWITCHER',
      'callCircumstance': 'SWITCHING_USERS_FULL',
    }, accountOverride: accountOverride),
  );

  /// An account feed as entries: `FEhistory`, `FElibrary`, `FEchannels` (subscriptions list), `FEsubscriptions`…
  Future<FeedPage> accountFeed(String browseId) async => parseFeedPage(await _post('browse', {'browseId': browseId}));

  Future<Paged<YouTubeNotice>> notifications({String? continuation}) async {
    final sessionCookie = cookie;
    if (sessionCookie == null || !isSignedInCookie(sessionCookie)) return const Paged([], null);
    return parseNotifications(
      await _post(
        'browse',
        {if (continuation == null) 'browseId': 'FEnotifications_inbox' else 'continuation': continuation},
        accountOverride: (sessionCookie, channelSession.$1, channelSession.$2),
        dump: false,
      ),
    );
  }

  Future<VideoItem?> notificationVideo(String videoId) async =>
      parseNotificationVideo(await _post('next', {'videoId': videoId}, dump: false), videoId);

  /// The account's subscribed channels (`FEchannels`: a shelf of `channelRenderer`s). When it has none, the page
  /// holds only its sort menu, so the web sidebar (`guide`) is checked as well before reporting none.
  Future<FeedPage> subscribedChannels() async {
    final page = parseFeedPage(await _post('browse', {'browseId': 'FEchannels'}));
    if (page.entries.allItems.whereType<ChannelItem>().isNotEmpty) return page;
    return FeedPage([for (final c in parseGuideSubscriptions(await _post('guide', const {}))) ItemEntry(c)], null);
  }

  Future<void> like(String videoId, {bool liked = true}) => _post(liked ? 'like/like' : 'like/removelike', {
    'target': {'videoId': videoId},
  });

  Future<void> subscribe(String channelId, {bool subscribe = true, String? params}) =>
      _post(subscribe ? 'subscription/subscribe' : 'subscription/unsubscribe', {
        'channelIds': [channelId],
        'params': ?params,
      }, dump: false);

  Future<void> setChannelBell(String params) =>
      _post('notification/modify_channel_preference', {'params': params}, dump: false);

  /// Adds to or removes from an account playlist (`WL` is Watch later).
  Future<void> editPlaylist(String playlistId, String videoId, {bool add = true}) => _post('browse/edit_playlist', {
    'playlistId': playlistId,
    'actions': [
      add
          ? {'action': 'ACTION_ADD_VIDEO', 'addedVideoId': videoId}
          : {'action': 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID', 'removedVideoId': videoId},
    ],
  });

  /// The Shorts feed. Without a token it starts a fresh sequence.
  Future<ShortsPage> shorts([String? continuation]) async {
    final page = parseShortsSequence(
      await _post('reel/reel_watch_sequence', {'sequenceParams': continuation ?? 'CA8%3D'}),
    );
    // A fresh sequence holds a single Short; the real feed starts at its continuation.
    final next = page.continuation;
    if (continuation != null || page.videoIds.length > 3 || next == null) return page;
    final more = await shorts(next);
    return ShortsPage([
      ...page.videoIds,
      ...more.videoIds.where((id) => !page.videoIds.contains(id)),
    ], more.continuation);
  }
}
