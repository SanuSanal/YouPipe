import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../providers.dart';
import '../../ui/language.dart';
import '../../ui/layout.dart';
import '../../ui/widgets/common.dart';

/// The end-of-video "Up next" card with its countdown, Cancel and Play now (docs/playback.md).
class UpNextOverlay extends ConsumerStatefulWidget {
  const UpNextOverlay({super.key, required this.countdown});

  final UpNextCountdown countdown;

  @override
  ConsumerState<UpNextOverlay> createState() => _UpNextOverlayState();
}

class _UpNextOverlayState extends ConsumerState<UpNextOverlay> with SingleTickerProviderStateMixin {
  late final _ring = AnimationController(vsync: this, duration: UpNextCountdownController.length);
  final _playNow = FocusNode(debugLabel: 'play now');

  @override
  void initState() {
    super.initState();
    _sync();
    // The remote lands on Play now, like YouTube for TV (autofocus wouldn't: the player already has focus).
    if (DeviceInfo.current.tv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playNow.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(UpNextOverlay old) {
    super.didUpdateWidget(old);
    if (old.countdown != widget.countdown) _sync();
  }

  /// Runs the ring from wherever the countdown is now (it may have started before this player was built).
  void _sync() {
    final total = UpNextCountdownController.length.inMilliseconds;
    final left = widget.countdown.remaining.inMilliseconds.clamp(0, total);
    _ring
      ..stop()
      ..value = 1 - left / total;
    if (widget.countdown.pausedRemaining == null) {
      _ring.animateTo(1, duration: Duration(milliseconds: left));
    }
  }

  @override
  void dispose() {
    _ring.dispose();
    _playNow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.countdown.video;
    final countdown = ref.read(upNextCountdownProvider.notifier);
    const white70 = TextStyle(color: Colors.white70, fontSize: 12);
    // Blocks taps from reaching the player underneath.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.8),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SizedBox(
                width: 300,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedBuilder(
                      animation: _ring,
                      builder: (context, _) {
                        final seconds = ((1 - _ring.value) * UpNextCountdownController.length.inSeconds).ceil();
                        final label = context.vv('Up next in {seconds}').replaceFirst('{seconds}', '$seconds');
                        return Text(label, style: white70);
                      },
                    ),
                    const SizedBox(height: 8),
                    YtImage(video.thumbnail, width: 208, height: 117, radius: 10),
                    const SizedBox(height: 6),
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w500),
                    ),
                    if (video.channelName case final channel? when channel.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(channel, maxLines: 1, overflow: TextOverflow.ellipsis, style: white70),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FocusHighlight(
                          radius: 18,
                          child: TextButton(
                            onPressed: () {
                              countdown.cancel();
                              ref.read(playerServiceProvider).releaseEndHold();
                            },
                            style: TextButton.styleFrom(foregroundColor: Colors.white),
                            child: Text(context.vv('Cancel')),
                          ),
                        ),
                        const SizedBox(width: 24),
                        FocusHighlight(
                          radius: 28,
                          child: Tooltip(
                            message: context.vv('Play now'),
                            child: Material(
                              color: Colors.transparent,
                              shape: const CircleBorder(),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                focusNode: _playNow,
                                onTap: countdown.playNow,
                                child: SizedBox(
                                  width: 56,
                                  height: 56,
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      SizedBox(
                                        width: 52,
                                        height: 52,
                                        child: AnimatedBuilder(
                                          animation: _ring,
                                          builder: (context, _) => CircularProgressIndicator(
                                            value: _ring.value,
                                            strokeWidth: 3,
                                            color: Colors.white,
                                            backgroundColor: Colors.white24,
                                          ),
                                        ),
                                      ),
                                      const Icon(Symbols.play_arrow, size: 32, fill: 1, color: Colors.white),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
