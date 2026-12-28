import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../innertube/models.dart';
import '../../player/cast.dart';
import '../../player/tv_app.dart';
import '../../providers.dart';
import '../../ui/messenger.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../../util/format.dart';

/// Casting (docs/cast.md): the YouPipe TV app plays by itself with the phone as its remote; for a Chromecast or a DLNA
/// TV the phone relays the video.
final castControllerProvider = Provider<CastController>((ref) => CastController());

final castStatusProvider = Provider<CastStatus>((ref) {
  final status = ref.watch(castControllerProvider).status;
  void changed() => ref.invalidateSelf();
  status.addListener(changed);
  ref.onDispose(() => status.removeListener(changed));
  return status.value;
});

/// The receiver's latest player state.
final remotePlayerProvider = StreamProvider<RemotePlayer>((ref) => ref.watch(castControllerProvider).player);

/// The current video couldn't be played on the receiver; the player shows this with a Retry button.
final castFailedProvider = NotifierProvider<CastFailed, bool>(CastFailed.new);

class CastFailed extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool failed) => state = failed;
}

/// Retry taps; [castBridgeProvider] loads the current video on the receiver again.
final _castRetries = StreamController<void>.broadcast();

/// Hands the current video to the receiver while connected and keeps the phone paused; continues the queue when
/// the receiver finishes; and hands playback back to the phone (at the same spot) when casting stops.
/// Watched from the app root.
final castBridgeProvider = Provider<void>((ref) {
  final cast = ref.watch(castControllerProvider);
  String? loadedId;
  // The receiver repeats "finished" with every status update; the next video must start only once.
  var ended = false;
  Duration lastPosition = Duration.zero;

  Future<void> loadCurrent() async {
    final now = ref.read(playbackProvider);
    final svc = ref.read(playerServiceProvider);
    if (now == null || !cast.status.value.connected) return;
    final c = svc.controller.value;
    // Right after a new video is chosen the controller may still be the last one's.
    final position = svc.videoId.value == now.video.id ? c?.value.position ?? Duration.zero : Duration.zero;
    await c?.pause();
    if (loadedId == now.video.id) return;
    loadedId = now.video.id;
    ref.read(castFailedProvider.notifier).set(false);
    final v = now.video;
    try {
      await cast.load(
        item: MediaItem(
          id: v.id,
          title: v.title,
          artist: v.channelName,
          artUri: Uri.parse(v.thumbnailOrDefault),
          duration: c?.value.duration,
          isLive: v.isLive,
        ),
        localPath: svc.localVideo?.call(v.id)?.path,
        position: position,
      );
    } catch (e) {
      debugPrint('YouPipe: casting ${v.id} failed: $e');
      // Another video may have been chosen meanwhile.
      if (loadedId != v.id) return;
      loadedId = null;
      ref.read(castFailedProvider.notifier).set(true);
      showGlobalSnack("Couldn't cast this video");
    }
  }

  ref.listen(castStatusProvider, (prev, next) {
    if (next.connected && prev?.connected != true) {
      unawaited(loadCurrent());
    } else if (!next.connected && prev?.connected == true) {
      // Back to the phone, where the TV left off (paused, like YouTube).
      loadedId = null;
      ref.read(castFailedProvider.notifier).set(false);
      final c = ref.read(playerServiceProvider).controller.value;
      if (lastPosition > Duration.zero) unawaited(c?.seekTo(lastPosition));
    }
  });
  // A new video (next in queue, autoplay, a tap) goes to the receiver too.
  ref.listen(playbackProvider.select((p) => p?.video.id), (_, _) => unawaited(loadCurrent()));
  ref.listen(playerControllerProvider, (_, c) {
    if (c != null && cast.status.value.connected) unawaited(c.pause());
  });
  final sub = cast.player.listen((p) {
    lastPosition = p.position;
    // Another video was chosen on the TV: follow it. (Not while a video chosen here is still on its way there.)
    final now = ref.read(playbackProvider);
    final failed = ref.read(castFailedProvider);
    if (p.videoId case final id?
        when id != now?.video.id && id != loadedId && (now == null || loadedId != null || failed)) {
      loadedId = id;
      ended = false;
      ref.read(castFailedProvider.notifier).set(false);
      final video = VideoItem(id: id, title: p.title ?? '', channelName: p.channel);
      unawaited(ref.read(playbackProvider.notifier).play(video));
      return;
    }
    if (p.playing) {
      ended = false;
      ref.read(castFailedProvider.notifier).set(false);
    } else if (p.failed && loadedId != null) {
      loadedId = null;
      ref.read(castFailedProvider.notifier).set(true);
    }
    if (p.finished && !ended && cast.status.value.connected) {
      ended = true;
      loadedId = null;
      unawaited(ref.read(playbackProvider.notifier).next(force: false, countdown: false));
    }
  });
  ref.onDispose(sub.cancel);
  final retries = _castRetries.stream.listen((_) => unawaited(loadCurrent()));
  ref.onDispose(retries.cancel);
});

/// The Cast button: only shown when there's a device to cast to, or while casting.
class CastButton extends ConsumerWidget {
  const CastButton({super.key, this.color});

  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(castStatusProvider);
    if (status.state == CastState.none) return const SizedBox.shrink();
    return IconButton(
      tooltip: status.connected ? 'Casting to ${status.device ?? 'a device'}' : 'Cast',
      icon: Icon(
        status.connected ? Symbols.cast_connected : Symbols.cast,
        color: color,
        weight: 300,
        fill: status.connected ? 1 : 0,
      ),
      onPressed: () => showCastSheet(context),
    );
  }
}

Future<void> showCastSheet(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (_) => const _CastSheet(),
);

class _CastSheet extends ConsumerStatefulWidget {
  const _CastSheet();

  @override
  ConsumerState<_CastSheet> createState() => _CastSheetState();
}

class _CastSheetState extends ConsumerState<_CastSheet> {
  @override
  void initState() {
    super.initState();
    ref.read(castControllerProvider).refresh();
  }

  @override
  Widget build(BuildContext context) {
    final cast = ref.watch(castControllerProvider);
    final status = ref.watch(castStatusProvider);
    final c = context.yt;
    return SafeArea(
      child: ValueListenableBuilder(
        valueListenable: cast.devices,
        builder: (context, devices, _) => ValueListenableBuilder(
          valueListenable: cast.connectedDevice,
          builder: (context, connected, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  status.connected ? 'Casting to ${status.device ?? 'a device'}' : 'Select a device',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
                ),
              ),
              if (status.connected && status.volumeControl)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Icon(Symbols.volume_down, color: c.textSecondary),
                      Expanded(
                        child: Slider(value: status.volume.clamp(0.0, 1.0), onChanged: cast.setVolume),
                      ),
                      Icon(Symbols.volume_up, color: c.textSecondary),
                    ],
                  ),
                ),
              for (final device in devices)
                ListTile(
                  leading: Icon(
                    device.kind == CastKind.chromecast ? Symbols.cast : Symbols.tv,
                    color: device == connected ? c.link : null,
                  ),
                  title: Text(device.name),
                  subtitle: Text(
                    device == connected
                        ? (status.connected ? 'Connected' : 'Connecting…')
                        : device.tvApp
                        ? 'YouPipe TV'
                        : device.kind == CastKind.chromecast
                        ? 'Chromecast'
                        : 'Smart TV (DLNA)',
                  ),
                  onTap: device == connected
                      ? null
                      : () {
                          Navigator.of(context).pop();
                          cast.connect(device);
                        },
                ),
              if (devices.isEmpty)
                const ListTile(
                  leading: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
                  title: Text('Looking for devices on your Wi-Fi…'),
                  subtitle: Text('Your phone and TV need to be on the same Wi-Fi'),
                ),
              if (connected != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (status.connected && status.tvApp)
                        TextButton(
                          onPressed: () {
                            Navigator.of(context).pop();
                            showTvRemote(context);
                          },
                          child: const Text('Remote'),
                        ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).pop();
                          cast.disconnect();
                        },
                        child: const Text('Disconnect'),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// The TV's remote, for the YouPipe TV app.
Future<void> showTvRemote(BuildContext context) => showModalBottomSheet<void>(
  context: Navigator.of(context, rootNavigator: true).context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (_) => const TvRemoteSheet(),
);

class TvRemoteSheet extends ConsumerWidget {
  const TvRemoteSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Casting stopped: nothing left to control.
    ref.listen(castStatusProvider, (_, next) {
      if (!next.connected) Navigator.of(context).maybePop();
    });
    CastController cast() => ref.read(castControllerProvider);
    final device = ref.watch(castStatusProvider).device ?? 'your TV';
    final c = context.yt;
    Widget button(Widget icon, String label, VoidCallback press, {bool primary = false}) => Padding(
      padding: const EdgeInsets.all(4),
      child: IconButton(
        onPressed: () {
          HapticFeedback.selectionClick();
          press();
        },
        tooltip: label,
        iconSize: 32,
        style: IconButton.styleFrom(
          fixedSize: const Size(72, 72),
          backgroundColor: primary ? c.chipSelected : c.chip,
          foregroundColor: primary ? c.onChipSelected : c.textPrimary,
        ),
        icon: icon,
      ),
    );

    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(device, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500)),
            ),
            button(const Icon(Symbols.keyboard_arrow_up), 'Up', () => cast().press(TvKey.up)),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                button(const Icon(Symbols.keyboard_arrow_left), 'Left', () => cast().press(TvKey.left)),
                button(
                  Text(
                    'OK',
                    style: TextStyle(color: c.onChipSelected, fontSize: 18, fontWeight: FontWeight.w500),
                  ),
                  'OK',
                  () => cast().press(TvKey.ok),
                  primary: true,
                ),
                button(const Icon(Symbols.keyboard_arrow_right), 'Right', () => cast().press(TvKey.right)),
              ],
            ),
            button(const Icon(Symbols.keyboard_arrow_down), 'Down', () => cast().press(TvKey.down)),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                button(const Icon(Symbols.arrow_back), 'Back', () => cast().press(TvKey.back)),
                const SizedBox(width: 80),
                button(const Icon(Symbols.home), 'Home', () => cast().goHome()),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

/// Play/pause/seek go to the receiver while casting.
class CastRemote implements RemoteControls {
  CastRemote(this._cast, this._player, this.deviceName);

  final CastController _cast;
  final RemotePlayer? _player;

  @override
  final String deviceName;

  @override
  bool get playing => _player?.playing ?? false;

  @override
  Duration get position => _player?.position ?? Duration.zero;

  @override
  Duration? get duration => _player?.duration;

  @override
  Future<void> togglePlay() => playing ? _cast.pause() : _cast.play();

  @override
  Future<void> seek(Duration d) => _cast.seek(d);
}

RemoteControls? castRemoteOf(WidgetRef ref) {
  final status = ref.watch(castStatusProvider);
  if (!status.connected) return null;
  return CastRemote(
    ref.read(castControllerProvider),
    ref.watch(remotePlayerProvider).value,
    status.device ?? 'your TV',
  );
}

/// The player area while casting: the thumbnail, "Playing on …", and the receiver's controls.
Widget castingView(BuildContext context, WidgetRef ref, RemoteControls remote, VideoItem? video) {
  final total = remote.duration?.inMilliseconds ?? 0;
  final failed = ref.watch(castFailedProvider);
  return Stack(
    fit: StackFit.expand,
    children: [
      if (video != null) YtImage(video.thumbnailOrDefault),
      ColoredBox(color: Colors.black.withValues(alpha: 0.7)),
      Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(failed ? Symbols.error : Symbols.cast_connected, color: Colors.white, fill: failed ? 0 : 1, size: 32),
          const SizedBox(height: 8),
          Text(
            failed ? "Couldn't play this video on ${remote.deviceName}" : 'Playing on ${remote.deviceName}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 15),
          ),
          const SizedBox(height: 4),
          if (failed)
            TextButton(
              onPressed: () => _castRetries.add(null),
              child: const Text('Retry', style: TextStyle(color: Colors.white)),
            )
          else
            IconButton(
              onPressed: remote.togglePlay,
              iconSize: 48,
              icon: Icon(remote.playing ? Symbols.pause : Symbols.play_arrow, fill: 1, color: Colors.white),
            ),
        ],
      ),
      Positioned(
        left: 12,
        right: 12,
        bottom: 4,
        child: Row(
          children: [
            Text(
              '${formatDuration(remote.position)} / ${formatDuration(remote.duration ?? Duration.zero)}',
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
            Expanded(
              child: Slider(
                value: total <= 0 ? 0 : (remote.position.inMilliseconds / total).clamp(0, 1),
                onChanged: total <= 0 ? null : (v) => remote.seek(Duration(milliseconds: (v * total).round())),
              ),
            ),
            if (ref.watch(castStatusProvider).tvApp)
              IconButton(
                onPressed: () => showTvRemote(context),
                tooltip: 'Remote',
                icon: const Icon(Symbols.settings_remote, color: Colors.white, weight: 300),
              ),
            const CastButton(color: Colors.white),
          ],
        ),
      ),
    ],
  );
}
