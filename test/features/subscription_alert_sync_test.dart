import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youpipe/features/account/subscription_alert_sync.dart';
import 'package:youpipe/innertube/innertube.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('disabling Shorts only suppresses their Android alerts, with no backlog when re-enabled', () async {
    const scope = 'shorts-test';
    SharedPreferences.setMockInitialValues({
      subscriptionShortsAlertsKey: false,
      'seenSubscriptionAlerts.$scope': <String>[],
    });
    final prefs = await SharedPreferences.getInstance();
    final posted = <String>[];
    final notices = [
      const YouTubeNotice(id: 'reel', message: 'Short notice', videoId: 'reel', isShort: true),
      const YouTubeNotice(id: 'short', message: 'Short from feed', videoId: 'short'),
      const YouTubeNotice(id: 'long', message: 'Long upload', videoId: 'long'),
    ];
    Future<void> check() => syncSubscriptionAlerts(
      prefs: prefs,
      scope: scope,
      notices: notices,
      yt: InnerTube(),
      language: 'es',
      isCurrent: () => true,
      subscriptionVideos: () async => {
        'short': const VideoItem(
          id: 'short',
          title: 'Short',
          channelName: 'Channel',
          channelId: 'UC-test',
          isShort: true,
        ),
        'long': const VideoItem(id: 'long', title: 'Long upload', channelName: 'Channel', channelId: 'UC-test'),
      },
      subscriptions: () async => {'UC-test'},
      post: (payload) async {
        posted.add(payload['id']!);
        return true;
      },
    );
    await check();
    expect(posted, ['long']);
    await prefs.setBool(subscriptionShortsAlertsKey, true);
    await check();
    expect(posted, ['long']);
  });

  test('an empty baseline and repeated checks deliver a new read notice only once', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final posted = <String>[];
    final yt = InnerTube();
    Future<void> check(List<YouTubeNotice> notices) => syncSubscriptionAlerts(
      prefs: prefs,
      scope: 'active-channel',
      notices: notices,
      yt: yt,
      language: 'es',
      isCurrent: () => true,
      subscriptionVideos: () async => {
        'video': const VideoItem(id: 'video', title: 'New upload', channelName: 'Channel', channelId: 'UC-test'),
      },
      subscriptions: () async => {'UC-test'},
      post: (payload) async {
        posted.add(payload['id']!);
        return true;
      },
    );

    const notice = YouTubeNotice(id: 'new', message: 'New upload', videoId: 'video');
    await check([]);
    await check([notice]);
    await check([notice]);
    expect(posted, ['new']);
  });
}
