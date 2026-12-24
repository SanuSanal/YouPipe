import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../ui/language.dart';

import '../../data/home_feed.dart';
import '../../innertube/models.dart';
import '../../providers.dart';
import '../../ui/navigation.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/video_tiles.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final home = ref.watch(homeProvider);
    final chip = ref.watch(homeChipProvider);
    final shortsState = ref.watch(homeShortsProvider);
    final shorts = shortsState.isReloading ? const <VideoItem>[] : shortsState.value ?? const <VideoItem>[];
    final hasSubs = ref.watch(subscriptionsProvider.select((state) => state.value?.isNotEmpty ?? false));
    final chips = [
      for (final c in HomeChip.defaults)
        if (c.kind != HomeChipKind.subscriptions || hasSubs) c,
    ];
    final items = home.isReloading ? const <VideoItem>[] : home.value?.items ?? const <VideoItem>[];
    // YouTube puts a Shorts shelf after the first couple of videos.
    const shelfAt = 2;
    final safeInsets = MediaQuery.viewPaddingOf(context);
    final feedInsets = MediaQuery.orientationOf(context) == Orientation.landscape
        ? EdgeInsets.only(left: safeInsets.left, right: safeInsets.right)
        : EdgeInsets.zero;

    return Scaffold(
      body: StatusBarScrim(
        child: RefreshIndicator(
          color: context.yt.textPrimary,
          onRefresh: () async {
            ref.invalidate(homeShortsProvider);
            ref.invalidate(homeProvider);
            await ref.read(homeProvider.future);
          },
          child: LoadMoreListener(
            onLoadMore: () => ref.read(homeProvider.notifier).loadMore(),
            child: CustomScrollView(
              slivers: [
                YtTopBar(
                  bottom: PreferredSize(
                    preferredSize: const Size.fromHeight(YtSizes.chipHeight + 16),
                    child: ChipBar(
                      children: [
                        for (final c in chips)
                          YtChip(
                            label: context.vv(c.label),
                            selected: c == chip,
                            onTap: () => ref.read(homeChipProvider.notifier).select(c),
                          ),
                      ],
                    ),
                  ),
                ),
                if (home.isLoading && items.isEmpty)
                  const SliverToBoxAdapter(child: FeedSkeleton())
                else if (home.hasError && items.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: ErrorView(error: home.error!, onRetry: () => ref.invalidate(homeProvider)),
                  )
                else if (items.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyView(
                      icon: Symbols.search,
                      title: context.vv('Try searching to get started'),
                      message: context.vv('Start watching videos to help us build a feed of videos you\'ll love.'),
                      action: FilledButton(
                        onPressed: () => openSearch(context, ref),
                        child: Text(context.vv('Search')),
                      ),
                    ),
                  )
                else
                  SliverMainAxisGroup(
                    slivers: [
                      VideosWithShortsSliver(
                        videos: items,
                        shorts: shorts,
                        phoneShelfAt: shelfAt,
                        horizontalInsets: feedInsets,
                      ),
                      SliverToBoxAdapter(
                        child: home.value?.loadingMore ?? false
                            ? const Padding(padding: EdgeInsets.all(24), child: LoadingView())
                            : const SizedBox(height: 24),
                      ),
                    ],
                  ),
                const SliverBottomInset(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
