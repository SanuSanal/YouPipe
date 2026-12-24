import 'package:shared_preferences/shared_preferences.dart';

import '../../innertube/innertube.dart';

const subscriptionShortsAlertsKey = 'subscriptionShortsAlertsEnabled';

bool subscriptionShortsAlertsEnabled(SharedPreferences prefs) => prefs.getBool(subscriptionShortsAlertsKey) ?? true;

Map<String, String> subscriptionAlertPayload({
  required String id,
  required String scope,
  required VideoItem video,
  required String language,
  YouTubeNotice? notice,
}) => {
  'id': id,
  'scope': scope,
  'video': video.id,
  'title': video.title,
  'channel': video.channelName!,
  'channelId': video.channelId!,
  'short': (video.isShort || notice?.isShort == true).toString(),
  'avatar': notice?.channelAvatar ?? video.channelAvatar ?? '',
  'thumbnail': (notice?.image != notice?.channelAvatar ? notice?.image : null) ?? video.thumbnailOrDefault,
  'language': language,
  'preview': (notice == null).toString(),
};

Future<Set<String>> subscribedChannelIds(InnerTube yt, bool Function() isCurrent) async {
  final ids = <String>{};
  final visited = <String>{};
  var page = await yt.subscribedChannels();
  while (isCurrent()) {
    ids.addAll(page.entries.allItems.whereType<ChannelItem>().map((channel) => channel.id));
    final token = page.continuation;
    if (token == null || !visited.add(token)) break;
    page = await yt.browseContinuation(token);
  }
  return ids;
}

Future<void> syncSubscriptionAlerts({
  required SharedPreferences prefs,
  required String scope,
  required List<YouTubeNotice> notices,
  required InnerTube yt,
  required String language,
  required bool Function() isCurrent,
  required Future<Map<String, VideoItem>> Function() subscriptionVideos,
  required Future<Set<String>> Function() subscriptions,
  required Future<bool?> Function(Map<String, String>) post,
}) async {
  await prefs.reload();
  if (!isCurrent()) return;
  final key = 'seenSubscriptionAlerts.$scope';
  final prior = prefs.getStringList(key);
  if (prior == null) {
    await prefs.setStringList(key, notices.map((notice) => notice.id).toList());
    return;
  }
  final seen = prior.toSet();
  final fresh = notices.where((item) => item.videoId != null && !seen.contains(item.id)).toList();
  if (fresh.isEmpty) return;
  final shortsEnabled = subscriptionShortsAlertsEnabled(prefs);
  Map<String, VideoItem>? videos;
  final muted = prefs.getStringList('mutedSubscriptionAlerts.$scope') ?? [];
  Future<Set<String>>? subscribed;
  for (final notice in fresh.reversed) {
    if (!isCurrent()) break;
    if (notice.isShort && !shortsEnabled) {
      seen.add(notice.id);
      continue;
    }
    videos ??= await subscriptionVideos();
    if (!isCurrent()) break;
    var video = videos[notice.videoId];
    if (video?.channelId == null || video?.channelName == null) {
      try {
        final details = await yt.notificationVideo(notice.videoId!);
        if (details == null || !isCurrent()) continue;
        final ids = await (subscribed ??= subscriptions());
        if (!isCurrent()) break;
        if (!ids.contains(details.channelId)) {
          seen.add(notice.id);
          continue;
        }
        video = details;
      } catch (_) {
        continue;
      }
    }
    if (!isCurrent()) break;
    final resolved = video!;
    if ((!shortsEnabled && resolved.isShort) ||
        muted.contains(resolved.channelId) ||
        await post(
              subscriptionAlertPayload(
                id: notice.id,
                scope: scope,
                video: resolved,
                language: language,
                notice: notice,
              ),
            ) ==
            true) {
      seen.add(notice.id);
    }
  }
  if (!isCurrent()) return;
  await prefs.reload();
  if (!isCurrent()) return;
  final ids = {...?prefs.getStringList(key), ...seen}.toList();
  await prefs.setStringList(key, ids.skip(ids.length > 200 ? ids.length - 200 : 0).toList());
}
