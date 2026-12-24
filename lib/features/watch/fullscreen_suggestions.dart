import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:video_player/video_player.dart';

import '../../innertube/models.dart';
import '../../providers.dart';
import '../../ui/language.dart';
import '../../ui/layout.dart';
import '../../ui/navigation.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/video_tiles.dart';
import 'chapter_sheet.dart';
import 'up_next_overlay.dart';

/// Adds fullscreen gestures and the suggestions layer without replacing the video underneath.
class FullscreenVideoLayer extends ConsumerStatefulWidget {
  const FullscreenVideoLayer({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<FullscreenVideoLayer> createState() => _FullscreenVideoLayerState();
}

class _FullscreenVideoLayerState extends ConsumerState<FullscreenVideoLayer> {
  final _panel = GlobalKey<_SlidingSuggestionsState>();
  double _drag = 0;

  @override
  Widget build(BuildContext context) {
    final locked = ref.watch(screenLockProvider);
    final swipeDownExits = ref.watch(settingsProvider.select((s) => s.swipeDownExitsFullscreen));
    final moreVideos = ref.watch(settingsProvider.select((s) => s.fullscreenMoreVideos));
    final video = ref.watch(playbackProvider.select((state) => state?.video));
    final countdown = ref.watch(upNextCountdownProvider);
    ref.listen(settingsProvider.select((s) => s.fullscreenMoreVideos), (_, enabled) {
      if (!enabled) ref.read(fullscreenSuggestionsProvider.notifier).dismiss();
    });
    final chapterPanelOpen =
        ref.watch(fullscreenChaptersProvider) &&
        countdown == null &&
        !locked &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final chapters = chapterPanelOpen ? ref.watch(currentChaptersProvider) : const <Chapter>[];
    final controller = chapters.isNotEmpty ? ref.watch(playerControllerProvider) : null;
    final permitted =
        moreVideos && !locked && !DeviceInfo.current.tv && MediaQuery.orientationOf(context) == Orientation.landscape;
    final canDrag = !locked && !chapterPanelOpen && (swipeDownExits || permitted);
    final showing = permitted && video != null && ref.watch(fullscreenSuggestionsProvider);
    final suggestions = ref.read(fullscreenSuggestionsProvider.notifier);
    return GestureDetector(
      onVerticalDragStart: canDrag ? (_) => _drag = 0 : null,
      onVerticalDragUpdate: !canDrag
          ? null
          : (details) {
              final delta = details.primaryDelta!;
              _drag += delta;
              if (permitted && (countdown == null || showing)) _panel.currentState?.dragBy(delta);
            },
      onVerticalDragCancel: canDrag ? () => _panel.currentState?.settle(showing) : null,
      onVerticalDragEnd: !canDrag
          ? null
          : (details) {
              final velocity = details.primaryVelocity ?? 0;
              final downward = velocity.abs() > 500 ? velocity > 0 : _drag > 48;
              final upward = velocity.abs() > 500 ? velocity < 0 : _drag < -48;
              if (downward) {
                if (showing) {
                  suggestions.dismiss();
                } else if (swipeDownExits) {
                  ref.read(fullscreenProvider.notifier).set(false);
                }
              } else if (permitted && video != null && upward) {
                suggestions.show();
              }
              _panel.currentState?.settle(ref.read(fullscreenSuggestionsProvider));
            },
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: showing,
            child: ExcludeFocus(
              excluding: showing,
              child: IgnorePointer(
                ignoring: showing,
                child: LayoutBuilder(
                  builder: (context, bounds) => Row(
                    children: [
                      Expanded(child: widget.child),
                      if (controller != null) ...[
                        VerticalDivider(width: 1, thickness: 1, color: context.yt.divider),
                        SizedBox(
                          width: (bounds.maxWidth * 0.34).clamp(240.0, 400.0),
                          child: ValueListenableBuilder<VideoPlayerValue>(
                            valueListenable: controller,
                            builder: (context, value, _) => ChapterPanel(
                              chapters: chapters,
                              position: value.position,
                              fallbackThumbnail: video?.thumbnailOrDefault,
                              onClose: () => ref.read(fullscreenChaptersProvider.notifier).set(false),
                              onSelected: (chapter) {
                                ref.read(fullscreenChaptersProvider.notifier).set(false);
                                unawaited(ref.read(playbackProvider.notifier).playChapter(chapter, controller));
                              },
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (video != null)
            _SlidingSuggestions(
              key: _panel,
              enabled: permitted,
              showing: showing,
              video: video,
              countdown: locked ? null : countdown,
              onDismiss: suggestions.dismiss,
            ),
        ],
      ),
    );
  }
}

class _SlidingSuggestions extends StatefulWidget {
  const _SlidingSuggestions({
    super.key,
    required this.enabled,
    required this.showing,
    required this.video,
    required this.countdown,
    required this.onDismiss,
  });

  final bool enabled;
  final bool showing;
  final VideoItem video;
  final UpNextCountdown? countdown;
  final VoidCallback onDismiss;

  @override
  State<_SlidingSuggestions> createState() => _SlidingSuggestionsState();
}

class _SlidingSuggestionsState extends State<_SlidingSuggestions> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    reverseDuration: const Duration(milliseconds: 220),
  );
  static const _travel = 0.42;
  late VideoItem _video = widget.video;

  void dragBy(double delta) {
    final height = context.size?.height ?? 0;
    if (height > 0) _controller.value = (_controller.value - delta / (height * _travel)).clamp(0.0, 1.0);
  }

  void settle(bool showing) {
    if (showing) {
      _controller.animateTo(1, curve: Curves.easeOutCubic);
    } else {
      _controller.animateBack(0, curve: Curves.easeOutCubic);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.showing) settle(true);
  }

  @override
  void didUpdateWidget(covariant _SlidingSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showing || _controller.isDismissed) _video = widget.video;
    if (widget.showing == oldWidget.showing) return;
    settle(widget.showing);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, child) {
      if (widget.enabled && (widget.showing || !_controller.isDismissed)) return child!;
      final countdown = widget.countdown;
      return countdown == null ? const SizedBox.shrink() : UpNextOverlay(countdown: countdown);
    },
    child: IgnorePointer(
      ignoring: !widget.showing,
      child: ExcludeFocus(
        excluding: !widget.showing,
        child: ExcludeSemantics(
          excluding: !widget.showing,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                FadeTransition(
                  opacity: _controller,
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x38101114), Color(0x50101114)],
                      ),
                    ),
                  ),
                ),
                FadeTransition(
                  opacity: _controller,
                  child: _SuggestionsPanel(
                    video: _video,
                    onDismiss: widget.onDismiss,
                    progress: _controller,
                    travel: _travel,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _SuggestionsPanel extends ConsumerWidget {
  const _SuggestionsPanel({required this.video, required this.onDismiss, required this.progress, required this.travel});

  final VideoItem video;
  final VoidCallback onDismiss;
  final Animation<double> progress;
  final double travel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final related = ref.watch(relatedProvider(video.id));
    final page = related.value;
    final countdown = ref.watch(upNextCountdownProvider);
    final actions = ref.read(upNextCountdownProvider.notifier);
    final seen = {video.id};
    final items = [
      for (final item in page?.items.whereType<VideoItem>() ?? const <VideoItem>[])
        if (!item.isShort && seen.add(item.id)) item,
    ];
    void loadMore() => unawaited(ref.read(relatedProvider(video.id).notifier).loadMore());
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(18, 6, 18, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SlideTransition(
            position: Tween(begin: const Offset(0, -1), end: Offset.zero).animate(progress),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.vv('More videos'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  autofocus: true,
                  tooltip: context.vv('Close'),
                  onPressed: onDismiss,
                  icon: const Icon(Symbols.close, color: Colors.white),
                ),
              ],
            ),
          ),
          Expanded(
            child: AnimatedBuilder(
              animation: progress,
              builder: (context, child) => Transform.translate(
                offset: Offset(0, (1 - progress.value) * MediaQuery.sizeOf(context).height * travel),
                child: child,
              ),
              child: items.isEmpty && page?.hasMore != true
                  ? Center(
                      child: related.hasError
                          ? TextButton(
                              onPressed: () => ref.invalidate(watchPageProvider(video.id)),
                              child: Text(context.vv('Try again')),
                            )
                          : related.isLoading
                          ? const CircularProgressIndicator(color: Colors.white)
                          : Text(context.vv('No suggested videos'), style: const TextStyle(color: Colors.white70)),
                    )
                  : LayoutBuilder(
                      builder: (context, bounds) {
                        final textHeight = math.max(58.0, MediaQuery.textScalerOf(context).scale(30) + 24);
                        final maxImageHeight = math.min(
                          MediaQuery.sizeOf(context).height * 0.44,
                          math.max(0.0, bounds.maxHeight - textHeight - 6),
                        );
                        final width = (bounds.maxWidth * 0.34).clamp(150.0, 330.0);
                        final height = math.min(width * 9 / 16, maxImageHeight);
                        return NotificationListener<ScrollUpdateNotification>(
                          onNotification: (event) {
                            if (event.metrics.extentAfter < width && page?.hasMore == true) loadMore();
                            return false;
                          },
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.only(top: 6),
                            itemCount: items.length + (page?.hasMore == true ? 1 : 0),
                            separatorBuilder: (_, _) => const SizedBox(width: 12),
                            itemBuilder: (context, index) {
                              if (index == items.length) {
                                return Align(
                                  alignment: Alignment.bottomCenter,
                                  child: page?.loadingMore == true
                                      ? const Padding(
                                          padding: EdgeInsets.all(14),
                                          child: CircularProgressIndicator(color: Colors.white),
                                        )
                                      : TextButton(onPressed: loadMore, child: Text(context.vv('Load more'))),
                                );
                              }
                              final item = items[index];
                              return SizedBox(
                                width: width,
                                child: _SuggestionCard(
                                  video: item,
                                  width: width,
                                  thumbnailHeight: height,
                                  onTap: () {
                                    if (countdown?.video.id == item.id) {
                                      actions.playNow();
                                    } else {
                                      actions.cancel();
                                      onDismiss();
                                      playVideo(context, ref, item);
                                    }
                                  },
                                ),
                              );
                            },
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({required this.video, required this.width, required this.thumbnailHeight, required this.onTap});

  final VideoItem video;
  final double width;
  final double thumbnailHeight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final meta = videoMeta(video);
    return Align(
      alignment: Alignment.bottomCenter,
      child: Material(
        color: const Color(0xFF24262B),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (thumbnailHeight > 0)
                SizedBox(
                  height: thumbnailHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      YtImage(video.thumbnailOrDefault, width: width),
                      ThumbnailOverlay(video: video),
                    ],
                  ),
                ),
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        video.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
                      ),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
