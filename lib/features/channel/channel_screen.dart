import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:share_plus/share_plus.dart';

import '../../ui/language.dart';

import '../../innertube/innertube.dart';
import '../../providers.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/html_text.dart';
import '../../ui/widgets/video_tiles.dart';

Widget Function(ChannelPage, String channelId)? channelSubscriptionControls;

const _tabNames = {
  'home': 'Home',
  'inicio': 'Home',
  'videos': 'Videos',
  'vídeos': 'Videos',
  'shorts': 'Shorts',
  'live': 'Live',
  'en directo': 'Live',
  'en vivo': 'Live',
  'releases': 'Releases',
  'lanzamientos': 'Releases',
  'playlists': 'Playlists',
  'listas': 'Playlists',
  'listas de reproducción': 'Playlists',
  'podcasts': 'Podcasts',
  'pódcasts': 'Podcasts',
};

class ChannelScreen extends ConsumerWidget {
  const ChannelScreen({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(channelProvider((channelId: channelId, params: null)));
    return page.when(
      loading: () => Scaffold(appBar: AppBar(), body: const LoadingView()),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: ErrorView(error: e, onRetry: () => ref.invalidate(channelProvider((channelId: channelId, params: null)))),
      ),
      data: (p) {
        // Keep the channel's name and picture fresh in Subscriptions.
        ref.read(libraryProvider).refreshSubscription(p.asItem);
        final tabs = [
          for (final tab in p.tabs)
            if (_tabNames[tab.title.trim().toLowerCase()] case final name?)
              ChannelTab(name, tab.params, selected: tab.selected),
        ];
        if (tabs.isEmpty) {
          tabs.add(const ChannelTab('Videos', InnerTube.videosTabParams));
        }
        final selectedIndex = tabs.indexWhere((tab) => tab.selected);
        return DefaultTabController(
          length: tabs.length,
          initialIndex: selectedIndex < 0 ? 0 : selectedIndex,
          child: Scaffold(
            body: NestedScrollView(
              headerSliverBuilder: (context, _) => [
                SliverAppBar(
                  pinned: true,
                  title: Text(p.name),
                  leading: IconButton(onPressed: () => context.pop(), icon: const Icon(Symbols.arrow_back)),
                  actions: [
                    IconButton(
                      onPressed: () => SharePlus.instance.share(
                        ShareParams(text: 'https://www.youtube.com/${p.handle ?? 'channel/${p.id}'}'),
                      ),
                      icon: const Icon(Symbols.share, weight: 300),
                    ),
                  ],
                ),
                SliverToBoxAdapter(
                  child: _Header(page: p, channelId: channelId),
                ),
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _TabBarDelegate(
                    TabBar(isScrollable: true, tabs: [for (final t in tabs) Tab(text: context.vv(t.title))]),
                    context.yt.background,
                  ),
                ),
              ],
              body: TabBarView(
                children: [for (final t in tabs) _TabContent(channelId: channelId, tab: t)],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.page, required this.channelId});

  final ChannelPage page;
  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.yt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (page.banner != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: LayoutBuilder(
                builder: (context, box) => SizedBox(
                  height: (box.maxWidth / 4.5).clamp(84.0, 180.0),
                  width: double.infinity,
                  child: YtImage(page.banner, radius: 16),
                ),
              ),
            ),
          Row(
            children: [
              Avatar(page.avatar, size: 72, name: page.name, isLive: page.isLive),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(page.name, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    if (page.handle != null)
                      Text(page.handle!, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                    Text(
                      page.metadata.join(' · '),
                      style: TextStyle(fontSize: 12, color: c.textSecondary),
                      maxLines: 2,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (page.description?.isNotEmpty == true) ...[
            const SizedBox(height: 12),
            InkWell(
              onTap: () => showModalBottomSheet<void>(
                context: context,
                useRootNavigator: true,
                isScrollControlled: true,
                builder: (_) => DraggableScrollableSheet(
                  expand: false,
                  builder: (_, scroll) => ListView(
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    children: [
                      Text(context.vv('About'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 12),
                      HtmlText(page.description!, style: const TextStyle(fontSize: 14, height: 1.4)),
                    ],
                  ),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      page.description!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.textSecondary, fontSize: 13),
                    ),
                  ),
                  Icon(Symbols.chevron_right, color: c.textSecondary),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: channelSubscriptionControls?.call(page, channelId) ?? SubscribeButton(page.asItem),
          ),
        ],
      ),
    );
  }
}

class _TabBarDelegate extends SliverPersistentHeaderDelegate {
  _TabBarDelegate(this.tabBar, this.color);

  final TabBar tabBar;
  final Color color;

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) =>
      ColoredBox(color: color, child: tabBar);

  @override
  bool shouldRebuild(_TabBarDelegate old) => old.tabBar != tabBar || old.color != color;
}

class _TabContent extends ConsumerStatefulWidget {
  const _TabContent({required this.channelId, required this.tab});

  final String channelId;
  final ChannelTab tab;

  @override
  ConsumerState<_TabContent> createState() => _TabContentState();
}

class _TabContentState extends ConsumerState<_TabContent> with AutomaticKeepAliveClientMixin {
  String? _sortToken;
  String _sortLabel = '';

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final params = widget.tab.selected ? null : widget.tab.params;
    final tabPage = ref.watch(channelProvider((channelId: widget.channelId, params: params)));
    final key = (channelId: widget.channelId, params: params, sortToken: _sortToken);
    final list = ref.watch(channelListProvider(key));
    final entries = list.value?.items ?? const <FeedEntry>[];
    final chips = tabPage.value?.sortChips ?? const <SortChip>[];
    final isShorts = widget.tab.title == 'Shorts';
    final items = entries.allItems.toList();

    Widget body;
    if (list.isLoading && entries.isEmpty) {
      body = const SliverToBoxAdapter(
        child: Padding(padding: EdgeInsets.all(32), child: LoadingView()),
      );
    } else if (list.hasError && entries.isEmpty) {
      body = SliverToBoxAdapter(
        child: ErrorView(error: list.error!, compact: true, onRetry: () => ref.invalidate(channelListProvider(key))),
      );
    } else if (entries.isEmpty) {
      body = SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Center(
            child: Text(
              context.vv('No content in this channel section'),
              style: TextStyle(color: context.yt.textSecondary),
            ),
          ),
        ),
      );
    } else if (isShorts) {
      body = SliverPadding(
        padding: const EdgeInsets.all(4),
        sliver: SliverGrid.builder(
          // 3 across on phones, more on tablets and TVs.
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 150,
            childAspectRatio: 9 / 16,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) => switch (items[i]) {
            final VideoItem v => LayoutBuilder(builder: (context, box) => ShortCard(v, width: box.maxWidth)),
            _ => const SizedBox.shrink(),
          },
        ),
      );
    } else {
      body = FeedSliver(entries);
    }

    return LoadMoreListener(
      onLoadMore: () => ref.read(channelListProvider(key).notifier).loadMore(),
      child: CustomScrollView(
        key: PageStorageKey(widget.tab.title),
        slivers: [
          if (chips.isNotEmpty)
            SliverToBoxAdapter(
              child: ChipBar(
                children: [
                  for (final c in chips)
                    YtChip(
                      label: c.label,
                      selected: _sortLabel.isEmpty ? c.selected : c.label == _sortLabel,
                      onTap: () => setState(() {
                        _sortLabel = c.label;
                        _sortToken = c.selected ? null : c.token;
                      }),
                    ),
                ],
              ),
            ),
          body,
          if (list.value?.loadingMore ?? false)
            const SliverToBoxAdapter(
              child: Padding(padding: EdgeInsets.all(24), child: LoadingView()),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
          const SliverBottomInset(),
        ],
      ),
    );
  }
}
