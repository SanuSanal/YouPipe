import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/data/home_feed.dart';
import 'package:youpipe/data/library_repository.dart';
import 'package:youpipe/data/subscriptions_feed.dart';
import 'package:youpipe/innertube/models.dart';
import 'package:youpipe/ui/widgets/video_tiles.dart';

void main() {
  test('feed view counts retain the number and other metadata in either language', () {
    const spanish = VideoItem(
      id: 'es',
      title: 'Video',
      channelName: 'Canal',
      viewsText: '19,2 K visualizaciones',
      publishedText: 'hace 2 días',
    );
    const english = VideoItem(id: 'en', title: 'Video', viewsText: '2.4M views');
    const zero = VideoItem(id: 'zero', title: 'Video', viewsText: 'No views');
    const live = VideoItem(id: 'live', title: 'Live', viewsText: '1.2K watching');
    expect(videoMeta(spanish, compactViews: true), 'Canal · 19,2 K · hace 2 días');
    expect(videoMeta(english, compactViews: true), '2.4M');
    expect(videoMeta(english), '2.4M views');
    expect(videoMeta(zero, compactViews: true), '0');
    expect(videoMeta(live, compactViews: true), '1.2K watching');
  });

  HistoryEntry watched(String id, String channel) =>
      HistoryEntry(VideoItem(id: id, title: 't', channelName: channel), DateTime(2026), Duration.zero, Duration.zero);
  FeedVideo upload(String id, String channel) =>
      FeedVideo(VideoItem(id: id, title: 't', channelName: channel), DateTime(2026), null);

  test('a topic chip searches its own query', () {
    const chip = HomeChip('Gaming', query: 'gaming');
    expect(homeShortsQueries(chip: chip, history: const [], subscriptionFeed: const []), ['gaming']);
  });

  test('"All" with nothing personal picks three different topics', () {
    final q = homeShortsQueries(chip: HomeChip.all, history: const [], subscriptionFeed: const []);
    expect(q, hasLength(3));
    expect(q.toSet(), hasLength(3));
    expect(discoverTopics, containsAll(q));
  });

  test('"All" mixes two watched or followed channels with one topic', () {
    final q = homeShortsQueries(
      chip: HomeChip.all,
      history: [watched('a', 'Chan A'), watched('b', 'Chan A'), watched('c', '  ')],
      subscriptionFeed: [upload('d', 'Chan B')],
    );
    expect(q.take(2).toSet(), {'Chan A', 'Chan B'});
    expect(discoverTopics, contains(q.last));
  });

  test('"All" varies from one load to the next', () {
    final history = [for (var i = 0; i < 10; i++) watched('v$i', 'Chan $i')];
    final sets = {
      for (var seed = 0; seed < 10; seed++)
        homeShortsQueries(
          chip: HomeChip.all,
          history: history,
          subscriptionFeed: const [],
          random: Random(seed),
        ).join('|'),
    };
    expect(sets.length, greaterThan(1));
  });
}
