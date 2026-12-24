import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../ui/language.dart';

import '../account/account.dart';
import '../../innertube/models.dart';
import '../../providers.dart';
import '../../ui/navigation.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/video_tiles.dart';

enum _Filter { all, today, videos, shorts, continueWatching, unwatched }

const _labels = {
  _Filter.all: 'All',
  _Filter.today: 'Today',
  _Filter.videos: 'Videos',
  _Filter.shorts: 'Shorts',
  _Filter.continueWatching: 'Continue watching',
  _Filter.unwatched: 'Unwatched',
};

class SubscriptionsScreen extends ConsumerStatefulWidget {
  const SubscriptionsScreen({super.key});

  @override
  ConsumerState<SubscriptionsScreen> createState() => _SubscriptionsScreenState();
}

class _SubscriptionsScreenState extends ConsumerState<SubscriptionsScreen> {
  _Filter _filter = _Filter.all;

  @override
  void initState() {
    super.initState();
    ref.read(subscriptionsFeedServiceProvider).refresh();
  }

  Future<void> _refresh({required bool signedIn}) async {
    if (!signedIn) {
      await ref.read(subscriptionsFeedServiceProvider).refresh(force: true);
      return;
    }
    ref.invalidate(accountSubscribedChannelsProvider);
    ref.invalidate(accountSubscriptionFeedProvider);
    try {
      await ref.read(accountSubscriptionUploadsProvider.future);
    } catch (_) {
      // The feed renders its error state.
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authProvider);
    final signedIn = auth.value?.signedIn ?? false;
    final channels = signedIn ? ref.watch(accountSubscribedChannelsProvider) : ref.watch(subscriptionsProvider);
    final subs = channels.isReloading ? const <ChannelItem>[] : channels.value ?? const <ChannelItem>[];
    final remote = signedIn ? ref.watch(accountSubscriptionFeedProvider) : null;
    final uploads = signedIn ? ref.watch(accountSubscriptionUploadsProvider) : null;
    final local = signedIn || auth.isLoading ? null : ref.watch(subscriptionFeedProvider);
    final liveChannelIds = _liveChannelIds(remote?.isReloading == false ? remote?.value : null);
    final progress = ref.watch(watchProgressProvider).value ?? const <String, double>{};
    final all = <String, ({VideoItem video, bool today})>{};
    if (remote != null && !remote.isReloading) {
      for (final video in remote.value?.entries.allItems.whereType<VideoItem>() ?? const <VideoItem>[]) {
        all.putIfAbsent(video.id, () => (video: video, today: _isRecentUpload(video.publishedText)));
      }
    }
    for (final f in [...?local?.value, if (uploads?.isReloading == false) ...?uploads?.value]) {
      all[f.video.id] = (video: f.video, today: DateTime.now().difference(f.publishedAt).inHours < 24);
    }
    final filtered = [
      for (final (:video, :today) in all.values)
        if (switch (_filter) {
          _Filter.all => true,
          _Filter.today => today,
          _Filter.videos => !video.isShort,
          _Filter.shorts => video.isShort,
          _Filter.continueWatching => (progress[video.id] ?? 0) > 0 && (progress[video.id] ?? 0) < 0.9,
          _Filter.unwatched => !progress.containsKey(video.id),
        })
          video,
    ];
    final videos = filtered.where((v) => !v.isShort || _filter == _Filter.shorts).toList();
    final shorts = _filter == _Filter.all ? filtered.where((v) => v.isShort).take(12).toList() : const <VideoItem>[];

    return Scaffold(
      body: StatusBarScrim(
        child: RefreshIndicator(
          color: context.yt.textPrimary,
          onRefresh: () => _refresh(signedIn: signedIn),
          child: LoadMoreListener(
            onLoadMore: () {
              if (signedIn) ref.read(accountSubscriptionFeedProvider.notifier).loadMore();
            },
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                const YtTopBar(),
                if (auth.isLoading || ((remote?.isLoading == true || uploads?.isLoading == true) && all.isEmpty))
                  const SliverToBoxAdapter(child: FeedSkeleton())
                else if (all.isEmpty && (remote?.hasError == true || uploads?.hasError == true))
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: ErrorView(
                      error: (remote?.error ?? uploads?.error)!,
                      onRetry: () => _refresh(signedIn: signedIn),
                    ),
                  )
                else if (subs.isEmpty && all.isEmpty && (!signedIn || remote?.hasValue == true))
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyView(
                      icon: Symbols.subscriptions,
                      title: context.vv("Don't miss new videos"),
                      message: context.vv('Subscribe to channels to see their latest videos here.'),
                      action: FilledButton(
                        onPressed: () => openSearch(context, ref),
                        child: Text(context.vv('Find channels')),
                      ),
                    ),
                  )
                else ...[
                  if (subs.isNotEmpty)
                    SliverToBoxAdapter(
                      child: _ChannelStrip(channels: subs, liveChannelIds: liveChannelIds),
                    ),
                  SliverToBoxAdapter(
                    child: ChipBar(
                      children: [
                        for (final f in _Filter.values)
                          YtChip(
                            label: context.vv(_labels[f]!),
                            selected: f == _filter,
                            onTap: () => setState(() => _filter = f),
                          ),
                      ],
                    ),
                  ),
                  if (local?.isLoading == true && all.isEmpty)
                    const SliverToBoxAdapter(child: FeedSkeleton())
                  else if (filtered.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: EmptyView(
                        icon: Symbols.video_library,
                        title: context.vv(all.isEmpty ? 'No recent uploads' : 'Nothing here'),
                        message: context.vv(all.isEmpty ? 'Pull down to refresh.' : 'Try another filter.'),
                      ),
                    )
                  else if (_filter == _Filter.shorts)
                    SliverPadding(
                      padding: const EdgeInsets.all(8),
                      sliver: SliverGrid.builder(
                        // 2 across on phones, more on tablets and TVs.
                        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 220,
                          childAspectRatio: 9 / 16,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                        ),
                        itemCount: videos.length,
                        itemBuilder: (_, i) => LayoutBuilder(
                          builder: (_, box) => ShortCard(videos[i], width: box.maxWidth, compactViews: true),
                        ),
                      ),
                    )
                  else
                    VideosWithShortsSliver(videos: videos, shorts: shorts, phoneShelfAt: 1, loadDuration: true),
                ],
                const SliverBottomInset(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final _recentUpload = RegExp(r'\b(?:seconds?|minutes?|hours?|segundos?|minutos?|horas?)\b', caseSensitive: false);

bool _isRecentUpload(String? label) => label != null && _recentUpload.hasMatch(label);

/// The row of channel avatars with "All" at the end.
Set<String> _liveChannelIds(FeedPage? feed) => {
  for (final video in feed?.entries.allItems.whereType<VideoItem>() ?? const <VideoItem>[])
    if (video.isLive) ?video.channelId,
};

class _ChannelStrip extends ConsumerWidget {
  const _ChannelStrip({required this.channels, required this.liveChannelIds});

  final List<ChannelItem> channels;
  final Set<String> liveChannelIds;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SizedBox(
    height: 96,
    child: Row(
      children: [
        Expanded(
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            itemCount: channels.length,
            itemBuilder: (_, i) => InkWell(
              onTap: () => openChannel(context, ref, channels[i].id),
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 72,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Avatar(
                      channels[i].avatar,
                      size: 56,
                      name: channels[i].name,
                      isLive: channels[i].isLive || liveChannelIds.contains(channels[i].id),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      channels[i].name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: context.yt.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        TextButton(
          onPressed: () => context.push('${branchPrefix(context)}/channels'),
          style: TextButton.styleFrom(foregroundColor: context.yt.link),
          child: Text(context.vv('All'), style: TextStyle(fontWeight: FontWeight.w500)),
        ),
      ],
    ),
  );
}

/// All subscriptions, A–Z, with Subscribe toggles.
class ChannelsScreen extends ConsumerWidget {
  const ChannelsScreen({super.key});

  static final extraActions = <Widget Function(BuildContext, WidgetRef)>[];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    final signedIn = auth.value?.signedIn ?? false;
    final channels = signedIn ? ref.watch(accountSubscribedChannelsProvider) : ref.watch(subscriptionsProvider);
    final subs = channels.isReloading ? const <ChannelItem>[] : channels.value ?? const <ChannelItem>[];
    final live = signedIn ? ref.watch(accountSubscriptionFeedProvider) : null;
    final liveChannelIds = _liveChannelIds(live?.isReloading == false ? live?.value : null);
    return Scaffold(
      appBar: AppBar(
        title: Text(context.vv('All subscriptions')),
        leading: IconButton(onPressed: () => context.pop(), icon: const Icon(Symbols.arrow_back)),
        actions: [for (final a in extraActions) a(context, ref)],
      ),
      body: MaxContentWidth(
        child: auth.isLoading || channels.isLoading
            ? const LoadingView()
            : channels.hasError
            ? ErrorView(error: channels.error!, onRetry: () => ref.invalidate(accountSubscribedChannelsProvider))
            : subs.isEmpty
            ? const EmptyView(icon: Symbols.subscriptions, title: 'No subscriptions yet')
            : ListView.builder(
                itemCount: subs.length,
                itemBuilder: (_, i) => ListTile(
                  leading: Avatar(
                    subs[i].avatar,
                    size: 40,
                    name: subs[i].name,
                    isLive: subs[i].isLive || liveChannelIds.contains(subs[i].id),
                  ),
                  title: Text(subs[i].name),
                  onTap: () => openChannel(context, ref, subs[i].id),
                  trailing: signedIn ? null : SubscribeButton(subs[i], compact: true),
                ),
              ),
      ),
    );
  }
}
