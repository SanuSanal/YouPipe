import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/db/app_database.dart';
import 'data/library_repository.dart';
import 'data/video_info.dart';
import 'features.dart';
import 'features/watch/player_view.dart';
import 'features/account/account.dart';
import 'features/account/notifications.dart';
import 'features/account/subscription_alert_sync.dart';
import 'features/update/update.dart';
import 'features/update/update_sheet.dart';
import 'innertube/innertube.dart';
import 'player/video_player_service.dart';
import 'providers.dart';
import 'ui/messenger.dart';
import 'ui/layout.dart';
import 'ui/router.dart';
import 'ui/theme/yt_theme.dart';

@pragma('vm:entry-point')
Future<void> subscriptionAlertsBackground() async {
  WidgetsFlutterBinding.ensureInitialized();
  const worker = MethodChannel('youpipe/subscription-worker');
  var success = false;
  var checked = false;
  try {
    final config = await worker.invokeMapMethod<String, String>('config');
    final prefs = await SharedPreferences.getInstance();
    if (config == null || prefs.getBool('subscriptionAlertsEnabled') != true) {
      success = true;
      return;
    }
    final yt = InnerTube(hl: config['language'] ?? 'en', gl: config['region'] ?? 'US');
    final version = config['clientVersion'];
    if (version != null && version.isNotEmpty) yt.clientVersion = version;
    await restoreYouTubeSession(yt);
    if (!yt.signedIn ||
        yt.channelSession.$1.toString() != config['sessionIndex'] ||
        (yt.channelSession.$2 ?? '') != config['pageId']) {
      success = true;
      return;
    }
    final inbox = await yt.notifications();
    checked = true;
    await syncSubscriptionAlerts(
      prefs: prefs,
      scope: config['scope']!,
      notices: inbox.items,
      yt: yt,
      language: yt.hl,
      isCurrent: () => true,
      subscriptionVideos: () async {
        try {
          final feed = await yt.accountFeed('FEsubscriptions');
          return {for (final video in feed.entries.allItems.whereType<VideoItem>()) video.id: video};
        } catch (_) {
          return {};
        }
      },
      subscriptions: () => subscribedChannelIds(yt, () => true),
      post: (payload) => worker.invokeMethod<bool>('post', payload),
    );
    success = true;
  } catch (error) {
    debugPrint('YouPipe background subscription sync failed: ${error.runtimeType}');
  } finally {
    await worker.invokeMethod<void>('done', {'success': success, 'checked': checked});
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  // The phone follows system rotation outside manually requested fullscreen.
  await DeviceInfo.load();
  // A TV is driven by its remote: always show where focus is.
  if (DeviceInfo.current.tv) FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  if (kDebugMode) {
    // Where the remote's focus goes (adb logcat -s flutter:I | grep FOCUS).
    FocusManager.instance.addListener(() => debugPrint('FOCUS ${FocusManager.instance.primaryFocus}'));
  }
  unawaited(SystemChrome.setPreferredOrientations(appOrientations(formFactorAtStartup())));

  final prefs = await SharedPreferences.getInstance();
  // Home no longer stores a feed between launches.
  for (final key in ['homeCache', 'homeShortsCache']) {
    if (prefs.containsKey(key)) unawaited(prefs.remove(key));
  }
  final innerTube = InnerTube(visitorData: prefs.getString('visitorData'));
  if (kDebugMode) {
    // adb shell run-as com.youpipe.app ls cache/innertube
    final dir = Directory('${(await getTemporaryDirectory()).path}/innertube')..createSync(recursive: true);
    innerTube.debugDump = (endpoint, data) =>
        File('${dir.path}/${endpoint.replaceAll('/', '_')}_${DateTime.now().millisecondsSinceEpoch}.json')
            .writeAsString(jsonEncode(data));
  }
  final infos = VideoInfoService();
  final player = VideoPlayerService(infos);
  // Closing the PiP window stops the video, like the notification's Stop (docs/playback.md).
  Pip.instance.onClosed = () => player.handler?.stop();
  // The PiP window's buttons run like the notification's.
  Pip.instance.onAction = (action) {
    final h = player.handler;
    if (h == null) return;
    unawaited(switch (action) {
      'previous' => h.skipToPrevious(),
      'next' => h.skipToNext(),
      _ => h.playbackState.value.playing ? h.pause() : h.play(),
    });
  };
  // The media session isn't needed until something plays, so it doesn't hold up the first frame (~110 ms).
  unawaited(() async {
    player.handler = await AudioService.init(
      builder: () => YouPipeAudioHandler(player),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.youpipe.app.playback',
        androidNotificationChannelName: 'Playback',
        androidNotificationIcon: 'drawable/ic_stat_youpipe',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
        androidResumeOnClick: false,
      ),
    );
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  }());

  final db = AppDatabase();
  // YouTube always shows Watch later, even when empty.
  unawaited(LibraryRepository(db).watchLaterId());

  registerFeatures();

  runApp(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        innerTubeProvider.overrideWithValue(innerTube),
        videoInfoServiceProvider.overrideWithValue(infos),
        playerServiceProvider.overrideWithValue(player),
        databaseProvider.overrideWithValue(db),
      ],
      child: const YouPipeApp(),
    ),
  );
}

class YouPipeApp extends ConsumerStatefulWidget {
  const YouPipeApp({super.key});

  @override
  ConsumerState<YouPipeApp> createState() => _YouPipeAppState();
}

class _YouPipeAppState extends ConsumerState<YouPipeApp> with WidgetsBindingObserver {
  final _router = buildRouter();

  late final AppLifecycleListener _lifecycle;
  bool _hostDetached = false;
  DateTime? _lastVersionCheck;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = AppLifecycleListener(
      onDetach: () => _hostDetached = true,
      onResume: () {
        if (ref.read(updateProvider) is UpdateIdle) _checkVersion();
        if (!_hostDetached) return;
        _hostDetached = false;
        // The background audio engine can outlive the Android activity.
        ref.invalidate(homeProvider, asReload: true);
        ref.invalidate(homeShortsProvider, asReload: true);
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkVersion());
  }

  void _checkVersion() {
    if (!mounted) return;
    final now = DateTime.now();
    final last = _lastVersionCheck;
    if (last != null && now.difference(last) < const Duration(minutes: 15)) return;
    _lastVersionCheck = now;
    unawaited(ref.read(updateProvider.notifier).checkRequired());
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (locales != null) ref.read(settingsProvider.notifier).updateDeviceLocales(locales);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final updatePending = ref.watch(updateProvider.select((state) => state is! UpdateIdle));
    final signedOut = ref.watch(authProvider.select((auth) => auth.value?.signedIn == false));
    if (signedOut) {
      ref.watch(subscriptionFeedProvider.select((_) => null));
    } else {
      ref.watch(accountSubscriptionUploadsProvider.select((_) => null));
    }
    ref.listen(updateProvider, (previous, current) {
      if (current is UpdateAvailable && previous is! UpdateDownloading && previous is! UpdateInstalling) {
        unawaited(ref.read(playbackProvider.notifier).stop());
      }
    });
    // Creating the playback controller wires autoplay and notification next/previous at startup.
    ref.watch(playbackProvider.select((_) => null));
    for (final p in rootProviders) {
      ref.watch(p);
    }
    return MaterialApp.router(
      title: 'YouPipe',
      locale: Locale(settings.hl),
      supportedLocales: const [Locale('en'), Locale('es')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      theme: buildYtTheme(Brightness.light),
      darkTheme: buildYtTheme(Brightness.dark),
      themeMode: settings.themeMode,
      scaffoldMessengerKey: scaffoldMessengerKey,
      routerConfig: _router,
      // In picture-in-picture the window shows only the video, whatever page is open (Settings and the other
      // full-screen pages sit above the shell). The pages stay mounted underneath, so nothing loses its state.
      builder: (context, child) => ValueListenableBuilder<bool>(
        valueListenable: Pip.instance.active,
        builder: (context, pip, _) => Stack(
          fit: StackFit.expand,
          children: [
            SubscriptionAlertHost(
              child: Offstage(
                offstage: pip || updatePending,
                child: ExcludeFocus(excluding: pip || updatePending, child: child!),
              ),
            ),
            if (updatePending) const RequiredUpdateScreen(),
            if (pip && !updatePending) const ColoredBox(color: Colors.black, child: VideoSurface()),
          ],
        ),
      ),
    );
  }
}
