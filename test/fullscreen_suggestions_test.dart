import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';
import 'package:youpipe/data/video_info.dart';
import 'package:youpipe/features/watch/fullscreen_suggestions.dart';
import 'package:youpipe/innertube/models.dart';
import 'package:youpipe/player/video_player_service.dart';
import 'package:youpipe/providers.dart';
import 'package:youpipe/ui/navigation.dart';
import 'package:youpipe/ui/theme/yt_theme.dart';

const _current = VideoItem(id: 'current', title: 'Current video');
const _related = VideoItem(id: 'related', title: 'Related video', durationText: '2:00');
const _queued = VideoItem(id: 'queued', title: 'Queued video');

class _Settings extends SettingsController {
  _Settings(this.autoplay, this.swipeDownExits, this.moreVideos);

  final bool autoplay;
  final bool swipeDownExits;
  final bool moreVideos;

  @override
  AppSettings build() => AppSettings(
    autoplay: autoplay,
    resume: false,
    saveHistory: false,
    swipeDownExitsFullscreen: swipeDownExits,
    fullscreenMoreVideos: moreVideos,
  );
}

class _Related extends RelatedController {
  _Related(super.videoId);

  @override
  Future<PagedList<YtItem>> build() async =>
      const PagedList([_current, _related, _related, VideoItem(id: 'short', title: 'Short', isShort: true)]);
}

class _Service extends VideoPlayerService {
  _Service() : super(VideoInfoService());

  final completions = StreamController<String>.broadcast();
  String? opened;

  @override
  Stream<String> get completed => completions.stream;

  @override
  Future<bool> open(
    String id, {
    int? maxHeight,
    Duration start = Duration.zero,
    bool autoplay = true,
    double speed = 1,
    bool recovering = false,
    int recoveries = 0,
    bool keepInfo = false,
  }) async {
    opened = id;
    return true;
  }
}

class _ChapterController extends VideoPlayerController {
  _ChapterController() : super.networkUrl(Uri.parse('https://example.com/video'));

  int playCalls = 0;

  @override
  Future<void> seekTo(Duration position) async => value = value.copyWith(position: position);

  @override
  Future<void> play() async {
    playCalls++;
    value = value.copyWith(isPlaying: true);
  }
}

Future<({ProviderContainer container, _Service service})> _setup(
  WidgetTester tester, {
  bool queue = false,
  bool autoplay = false,
  bool swipeDownExits = false,
  bool moreVideos = true,
  bool startWithVideo = true,
  Future<VideoItem?>? nextLookup,
  VideoPlayerController? chapterController,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 320));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final service = _Service();
  final container = ProviderContainer.test(
    overrides: [
      playerServiceProvider.overrideWithValue(service),
      settingsProvider.overrideWith(() => _Settings(autoplay, swipeDownExits, moreVideos)),
      relatedProvider(_current.id).overrideWith(() => _Related(_current.id)),
      upNextProvider.overrideWith((ref, id) async => nextLookup == null ? _related : await nextLookup),
      watchProgressProvider.overrideWith((ref) => Stream.value(const {})),
      if (chapterController != null) ...[
        playerControllerProvider.overrideWithValue(chapterController),
        currentChaptersProvider.overrideWithValue(const [
          Chapter('Chapter one', Duration.zero, null),
          Chapter('Chapter two', Duration(seconds: 42), null),
        ]),
      ],
    ],
  );
  addTearDown(() async {
    await service.completions.close();
    await tester.binding.setSurfaceSize(null);
  });
  if (startWithVideo) {
    container.read(fullscreenProvider.notifier).set(true);
    await container.read(playbackProvider.notifier).play(_current, queue: queue ? const [_current, _queued] : null);
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildYtTheme(Brightness.dark),
        home: Scaffold(
          body: startWithVideo
              ? const FullscreenVideoLayer(
                  child: ColoredBox(
                    color: Colors.black,
                    child: Center(child: Text('Video surface')),
                  ),
                )
              : Consumer(
                  builder: (context, ref, _) => Center(
                    child: TextButton(onPressed: () => playVideo(context, ref, _current), child: const Text('Play')),
                  ),
                ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container: container, service: service);
}

void main() {
  testWidgets('the fullscreen chapters panel sits to the right of the video and seeks in place', (tester) async {
    final controller = _ChapterController();
    addTearDown(controller.dispose);
    final (:container, service: _) = await _setup(tester, chapterController: controller);
    container.read(fullscreenChaptersProvider.notifier).set(true);
    await tester.pumpAndSettle();
    final surface = find.text('Video surface');
    final chapter = find.text('Chapter two');
    expect(tester.getCenter(surface).dx, lessThan(400));
    expect(tester.getCenter(chapter).dx, greaterThan(400));
    await tester.tap(chapter);
    await tester.pumpAndSettle();
    expect(controller.value.position, const Duration(seconds: 42));
    expect(controller.value.isPlaying, isTrue);
    expect(controller.playCalls, 1);
    expect(chapter, findsNothing);
    expect(container.read(fullscreenProvider), isTrue);

    container.read(fullscreenChaptersProvider.notifier).set(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chapter one'));
    await tester.pumpAndSettle();
    expect(controller.value.position, Duration.zero);
    expect(controller.value.isPlaying, isTrue);
    expect(controller.playCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('opening a video in landscape goes fullscreen without a video controller', (tester) async {
    final (:container, service: _) = await _setup(tester, startWithVideo: false);
    expect(container.read(fullscreenProvider), isFalse);
    await tester.tap(find.text('Play'));
    expect(container.read(fullscreenProvider), isTrue);
    expect(container.read(playerControllerProvider), isNull);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('swiping down stays in fullscreen by default', (tester) async {
    final (:container, service: _) = await _setup(tester);
    await tester.drag(find.text('Video surface'), const Offset(0, 110));
    await tester.pumpAndSettle();
    expect(container.read(fullscreenProvider), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('both fullscreen options work independently', (tester) async {
    final (:container, :service) = await _setup(tester, swipeDownExits: true, moreVideos: false);
    final surface = find.text('Video surface');
    await tester.drag(surface, const Offset(0, -110));
    service.completions.add(_current.id);
    await tester.pumpAndSettle();
    expect(find.text('More videos'), findsNothing);
    expect(container.read(fullscreenProvider), isTrue);
    await tester.drag(surface, const Offset(0, 110));
    await tester.pumpAndSettle();
    expect(container.read(fullscreenProvider), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('cards sit near the bottom and slide in both directions', (tester) async {
    final (container: container, service: _) = await _setup(tester);
    final gesture = await tester.startGesture(tester.getCenter(find.text('Video surface')));
    await gesture.moveBy(const Offset(0, -30));
    await gesture.moveBy(const Offset(0, -55));
    await tester.pump();
    await tester.pump();

    final title = find.text('Related video');
    final heading = find.text('More videos');
    final entering = tester.getBottomLeft(title).dy;
    final headingWhileDragging = tester.getTopLeft(heading).dy;
    expect(container.read(fullscreenSuggestionsProvider), isFalse);
    await gesture.up();
    await tester.pumpAndSettle();
    final settled = tester.getBottomLeft(title).dy;
    expect(320 - settled, inInclusiveRange(24.0, 58.0));
    expect(entering, greaterThan(settled));
    expect(headingWhileDragging, lessThan(tester.getTopLeft(heading).dy));

    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getBottomLeft(title).dy, greaterThan(settled));
    expect(title.hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(container.read(fullscreenProvider), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('swipe up opens suggestions, and picking one keeps fullscreen', (tester) async {
    final (container: container, service: service) = await _setup(tester);
    final surface = find.text('Video surface');
    await tester.drag(surface, const Offset(0, -105));
    await tester.pumpAndSettle();

    expect(find.text('More videos'), findsOneWidget);
    expect(find.text('Related video'), findsOneWidget);
    expect(find.text('Current video'), findsNothing);
    expect(find.text('Short'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.drag(find.text('More videos'), const Offset(0, 95));
    await tester.pumpAndSettle();
    expect(find.text('More videos'), findsNothing);
    expect(container.read(fullscreenProvider), isTrue);

    await tester.drag(surface, const Offset(0, -105));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Related video'));
    await tester.pumpAndSettle();
    expect(service.opened, _related.id);
    expect(container.read(fullscreenProvider), isTrue);
    expect(find.text('More videos'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('completion opens suggestions with autoplay off', (tester) async {
    final (container: container, service: service) = await _setup(tester);
    service.completions.add(_current.id);
    await tester.pumpAndSettle();
    expect(find.text('More videos'), findsOneWidget);
    expect(find.text('Play now'), findsNothing);
    expect(container.read(fullscreenSuggestionsProvider), isTrue);
    expect(service.opened, _current.id);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('the queued next video counts down in the center and can be cancelled', (tester) async {
    final (container: container, service: service) = await _setup(tester, queue: true);
    service.completions.add(_current.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.text('More videos'), findsNothing);
    expect(find.text('Queued video'), findsOneWidget);
    expect(find.byTooltip('Play now').hitTestable(), findsOneWidget);
    expect(tester.getCenter(find.text('Queued video')).dx, 400);

    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('More videos'), findsNothing);
    expect(container.read(upNextCountdownProvider), isNull);
    expect(service.opened, _current.id);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('autoplay shows the centered countdown and advances without opening suggestions', (tester) async {
    final (container: container, service: service) = await _setup(tester, autoplay: true);
    service.completions.add(_current.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.byTooltip('Play now').hitTestable(), findsOneWidget);
    expect(find.text('More videos'), findsNothing);
    expect(container.read(fullscreenSuggestionsProvider), isFalse);
    expect(service.opened, _current.id);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(container.read(fullscreenProvider), isTrue);
    expect(find.text('More videos'), findsNothing);
    expect(service.opened, _related.id);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('the suggestions gesture pauses autoplay and closing restores it after the exit animation', (
    tester,
  ) async {
    final (:container, :service) = await _setup(tester, autoplay: true);
    service.completions.add(_current.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byTooltip('Play now'), findsOneWidget);

    await tester.dragFrom(const Offset(400, 210), const Offset(0, -110));
    await tester.pumpAndSettle();
    expect(find.text('More videos'), findsOneWidget);
    expect(find.byTooltip('Play now'), findsNothing);
    expect(container.read(upNextCountdownProvider)?.pausedRemaining, isNotNull);
    await tester.pump(const Duration(seconds: 8));
    expect(service.opened, _current.id);

    await tester.drag(find.text('More videos'), const Offset(0, 95));
    await tester.pump();
    expect(find.byTooltip('Play now'), findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('More videos'), findsNothing);
    expect(find.byTooltip('Play now').hitTestable(), findsOneWidget);
    expect(container.read(upNextCountdownProvider)?.pausedRemaining, isNull);
    await tester.tap(find.byTooltip('Play now'));
    await tester.pumpAndSettle();
    expect(service.opened, _related.id);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('a next video fetched while suggestions are open starts with its countdown paused', (tester) async {
    final result = Completer<VideoItem?>();
    final (container: container, service: service) = await _setup(tester, autoplay: true, nextLookup: result.future);
    service.completions.add(_current.id);
    await tester.pumpAndSettle();
    expect(find.text('More videos'), findsNothing);
    await tester.drag(find.text('Video surface'), const Offset(0, -105));
    await tester.pumpAndSettle();
    expect(find.text('More videos'), findsOneWidget);

    result.complete(_related);
    await tester.pump(const Duration(seconds: 6));
    expect(container.read(upNextCountdownProvider)?.pausedRemaining, UpNextCountdownController.length);
    expect(service.opened, _current.id);
    expect(find.byTooltip('Play now'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('More videos'), findsNothing);
    expect(find.byTooltip('Play now').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(container.read(fullscreenProvider), isTrue);
    expect(service.opened, _related.id);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });
}
