import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../innertube/models.dart';
import '../../providers.dart';
import '../../ui/language.dart';
import '../../ui/navigation.dart';
import '../../ui/router.dart';
import '../../ui/widgets/common.dart';
import 'account.dart';
import 'subscription_alert_sync.dart';

const _system = MethodChannel('youpipe/subscription-notifications');
const _enabledKey = 'subscriptionAlertsEnabled';
final _alertsEnabled = NotifierProvider<_AlertsEnabled, bool>(_AlertsEnabled.new);
final _shortsAlertsEnabled = NotifierProvider<_ShortsAlertsEnabled, bool>(_ShortsAlertsEnabled.new);

class _ShortsAlertsEnabled extends Notifier<bool> {
  @override
  bool build() => subscriptionShortsAlertsEnabled(ref.read(prefsProvider));

  Future<void> set(bool enabled) async {
    final saved = await ref.read(prefsProvider).setBool(subscriptionShortsAlertsKey, enabled);
    if (saved && ref.mounted) state = enabled;
  }
}

Widget subscriptionAlertsSettings(BuildContext context, WidgetRef ref) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    const Divider(),
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        context.vv('Notifications'),
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ),
    SwitchListTile(
      title: Text(context.vv('Shorts alerts')),
      subtitle: Text(context.vv('Show Android alerts for Shorts from subscribed channels')),
      value: ref.watch(_shortsAlertsEnabled),
      onChanged: ref.read(_shortsAlertsEnabled.notifier).set,
    ),
  ],
);

class _AlertsEnabled extends Notifier<bool> {
  @override
  bool build() => ref.read(prefsProvider).getBool(_enabledKey) ?? false;

  Future<void> set(bool enabled) async {
    await ref.read(prefsProvider).setBool(_enabledKey, enabled);
    state = enabled;
    await _system.invokeMethod<void>(enabled ? 'permission' : 'clear');
    if (enabled && ref.mounted) ref.invalidate(_notices);
  }
}

final _notices = FutureProvider.autoDispose<Paged<YouTubeNotice>>((ref) async {
  final account = await ref.watch(authProvider.future);
  if (!ref.mounted || !account.signedIn) return const Paged([], null);
  final timer = Timer.periodic(const Duration(minutes: 3), (_) {
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) ref.invalidateSelf();
  });
  ref.onDispose(timer.cancel);
  return ref.read(innerTubeProvider).notifications();
});

/// Turns new unread YouTube inbox entries for subscribed uploads into Android alerts.
class SubscriptionAlertHost extends ConsumerStatefulWidget {
  const SubscriptionAlertHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<SubscriptionAlertHost> createState() => _SubscriptionAlertHostState();
}

class _SubscriptionAlertHostState extends ConsumerState<SubscriptionAlertHost> {
  late final AppLifecycleListener _lifecycle;
  bool _posting = false;
  ({String scope, List<YouTubeNotice> notices})? _pending;
  String? _activeScope;

  String? _scope(AuthState? auth) {
    final account = auth?.account;
    if (auth?.signedIn != true || account == null) return null;
    final session = ref.read(innerTubeProvider).channelSession;
    return sha256
        .convert(utf8.encode('${account.email ?? ''}|${session.$2 ?? account.handle ?? account.name}|${session.$1}'))
        .toString();
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (ref.read(_alertsEnabled)) ref.invalidate(_notices);
      },
    );
    _system.setMethodCallHandler((call) async {
      if (call.method == 'actionReady') await _takeAction();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !Platform.isAndroid) return;
      unawaited(_takeAction());
      _scheduleBackgroundSync();
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _system.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _takeAction() async {
    try {
      final data = await _system.invokeMapMethod<String, String>('takeAction');
      if (data == null || !mounted) return;
      final auth = await ref.read(authProvider.future);
      if (!mounted || _scope(auth) != data['scope']) return;
      final video = VideoItem(
        id: data['video']!,
        title: data['title']!,
        channelName: data['channel'],
        channelId: data['channelId'],
        thumbnail: data['thumbnail'],
        isShort: data['short'] == 'true',
      );
      final library = ref.read(libraryProvider);
      switch (data['command']) {
        case 'play':
          final navigationContext = rootNavigatorKey.currentContext;
          if (navigationContext != null && navigationContext.mounted) playVideo(navigationContext, ref, video);
        case 'later':
          await ref.read(innerTubeProvider).editPlaylist('WL', video.id, add: true);
          await library.addToPlaylist(await library.watchLaterId(), video);
        case 'mute':
          final prefs = ref.read(prefsProvider);
          final key = 'mutedSubscriptionAlerts.${data['scope']}';
          final muted = prefs.getStringList(key) ?? [];
          final channelId = data['channelId']!;
          if (!muted.contains(channelId)) await prefs.setStringList(key, [...muted, channelId]);
      }
    } catch (error) {
      debugPrint('YouPipe subscription action failed: ${error.runtimeType}');
      if (mounted) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger?.showSnackBar(SnackBar(content: Text(context.vv('Could not complete the notification action'))));
      }
    }
  }

  Future<bool?> _postVideo(String id, String scope, VideoItem video) => _system.invokeMethod<bool>(
    'post',
    subscriptionAlertPayload(id: id, scope: scope, video: video, language: ref.read(settingsProvider).hl),
  );

  Future<bool> _preview() async {
    final scope = _scope(ref.read(authProvider).value);
    if (scope == null) return false;
    final feed = await ref.read(accountSubscriptionFeedProvider.future);
    if (!mounted || _scope(ref.read(authProvider).value) != scope) return false;
    final uploads = ref.read(accountSubscriptionUploadsProvider).value ?? [];
    final shortsEnabled = ref.read(_shortsAlertsEnabled);
    final video = [...?feed?.entries.allItems.whereType<VideoItem>(), for (final item in uploads) item.video]
        .where((item) => item.channelId != null && item.channelName != null && (shortsEnabled || !item.isShort))
        .firstOrNull;
    return video != null && await _postVideo('preview', scope, video) == true;
  }

  void _queueNotices(List<YouTubeNotice> notices) {
    final scope = _scope(ref.read(authProvider).value);
    if (scope == null) return;
    _pending = (scope: scope, notices: notices);
    if (!_posting) unawaited(_drainNotices());
  }

  Future<void> _drainNotices() async {
    _posting = true;
    try {
      while (mounted && ref.read(_alertsEnabled) && _pending != null) {
        final pending = _pending!;
        _pending = null;
        if (_scope(ref.read(authProvider).value) == pending.scope) {
          await _publish(pending.scope, pending.notices);
        }
      }
    } finally {
      _posting = false;
    }
  }

  Future<void> _publish(String scope, List<YouTubeNotice> notices) async {
    final account = ref.read(authProvider).value;
    try {
      await syncSubscriptionAlerts(
        prefs: ref.read(prefsProvider),
        scope: scope,
        notices: notices,
        yt: ref.read(innerTubeProvider),
        language: ref.read(settingsProvider).hl,
        isCurrent: () =>
            mounted &&
            ref.read(authProvider).value == account &&
            ref.read(_alertsEnabled) &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
        subscriptionVideos: () async => {
          for (final video
              in ref.read(accountSubscriptionFeedProvider).value?.entries.allItems.whereType<VideoItem>() ??
                  const <VideoItem>[])
            video.id: video,
          for (final item in ref.read(accountSubscriptionUploadsProvider).value ?? []) item.video.id: item.video,
        },
        subscriptions: () async => {
          for (final channel in await ref.read(accountSubscribedChannelsProvider.future)) channel.id,
        },
        post: (payload) => _system.invokeMethod<bool>('post', payload),
      );
    } catch (error) {
      debugPrint('YouPipe subscription alerts failed: ${error.runtimeType}');
    }
  }

  void _scheduleBackgroundSync() {
    final auth = ref.read(authProvider);
    if (!Platform.isAndroid || auth.isLoading) return;
    final scope = _scope(auth.value);
    if (!ref.read(_alertsEnabled) || auth.value?.signedIn == false) {
      unawaited(_system.invokeMethod<void>('cancelSync'));
      return;
    }
    if (scope == null) return;
    final yt = ref.read(innerTubeProvider);
    final settings = ref.read(settingsProvider);
    unawaited(
      _system.invokeMethod<void>('scheduleSync', {
        'scope': scope,
        'sessionIndex': yt.channelSession.$1.toString(),
        'pageId': yt.channelSession.$2 ?? '',
        'language': settings.hl,
        'region': settings.gl,
        'clientVersion': yt.clientVersion ?? '',
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(_alertsEnabled, (_, _) => _scheduleBackgroundSync());
    ref.listen(settingsProvider.select((s) => (s.hl, s.gl)), (_, _) => _scheduleBackgroundSync());
    ref.listen(authProvider, (previous, next) {
      if (next.isLoading) return;
      final scope = _scope(next.value);
      if (_activeScope != null && _activeScope != scope) unawaited(_system.invokeMethod<void>('clear'));
      _activeScope = scope;
      _scheduleBackgroundSync();
    });
    if (ref.watch(_alertsEnabled)) {
      ref.listen(_notices, (_, next) {
        if (!next.isLoading && next.value != null) _queueNotices(next.value!.items);
      });
    }
    return widget.child;
  }
}

class NotificationsButton extends ConsumerWidget {
  const NotificationsButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(authProvider).value?.signedIn != true) return const SizedBox.shrink();
    final state = ref.watch(_notices);
    final unread = !state.isReloading && (state.value?.items.any((notice) => notice.unread) ?? false);
    return IconButton(
      tooltip: context.vv('Notifications'),
      icon: Badge(isLabelVisible: unread, child: const Icon(Symbols.notifications, weight: 300)),
      onPressed: () async {
        ref.invalidate(_notices);
        final notice = await showModalBottomSheet<YouTubeNotice>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          builder: (_) => const _NotificationsSheet(),
        );
        final id = notice?.videoId;
        if (context.mounted && notice != null && id != null) {
          playVideo(
            context,
            ref,
            VideoItem(id: id, title: notice.message, thumbnail: notice.image, isShort: notice.isShort),
          );
        }
      },
    );
  }
}

class _NotificationsSheet extends ConsumerStatefulWidget {
  const _NotificationsSheet();

  @override
  ConsumerState<_NotificationsSheet> createState() => _NotificationsSheetState();
}

class _NotificationsSheetState extends ConsumerState<_NotificationsSheet> {
  final _older = <YouTubeNotice>[];
  final _loaded = <String>{};
  String? _next;
  bool _loading = false;
  bool _loadFailed = false;
  int _generation = 0;

  void _resetPages() {
    setState(() {
      _generation++;
      _older.clear();
      _loaded.clear();
      _next = null;
      _loading = false;
      _loadFailed = false;
    });
  }

  Future<void> _loadMore(String token) async {
    if (_loading) return;
    final generation = _generation;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final page = await ref.read(innerTubeProvider).notifications(continuation: token);
      if (!mounted || generation != _generation) return;
      setState(() {
        _older.addAll(page.items);
        _loaded.add(token);
        _next = page.continuation;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authProvider, (_, _) => _resetPages());
    final state = ref.watch(_notices);
    return FractionallySizedBox(
      heightFactor: 0.85,
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            ListTile(
              title: Text(context.vv('Notifications'), style: Theme.of(context).textTheme.titleLarge),
              trailing: IconButton(
                tooltip: context.vv('Close'),
                icon: const Icon(Symbols.close),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            if (Platform.isAndroid)
              SwitchListTile(
                title: Text(context.vv('Subscription alerts')),
                value: ref.watch(_alertsEnabled),
                onChanged: (enabled) => ref.read(_alertsEnabled.notifier).set(enabled),
              ),
            if (Platform.isAndroid && ref.watch(_alertsEnabled))
              ListTile(
                title: Text(context.vv('Send test notification')),
                trailing: const Icon(Symbols.notifications),
                onTap: () async {
                  final host = context.findAncestorStateOfType<_SubscriptionAlertHostState>();
                  final sent = await host?._preview().catchError((Object _) => false);
                  if (context.mounted && sent != true) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(context.vv('Check notification permission and try again'))));
                  }
                },
              ),
            Expanded(
              child: state.when(
                skipLoadingOnReload: false,
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (error, _) => ErrorView(error: error, onRetry: () => ref.invalidate(_notices)),
                data: (page) {
                  final seen = <String>{};
                  final items = [...page.items, ..._older].where((item) => seen.add(item.id)).toList();
                  final next = _loaded.isEmpty ? page.continuation : _next;
                  final hasMore = next != null && !_loaded.contains(next);
                  return RefreshIndicator(
                    onRefresh: () async {
                      _resetPages();
                      try {
                        await ref.refresh(_notices.future).then<void>((_) {});
                      } catch (_) {
                        // The provider's error state supplies the retry UI.
                      }
                    },
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: (items.isEmpty ? 1 : items.length) + (hasMore ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (items.isEmpty && index == 0) {
                          return ListTile(title: Text(context.vv('No notifications yet')));
                        }
                        if (index >= items.length) {
                          return Center(
                            child: _loading
                                ? const CircularProgressIndicator()
                                : TextButton(
                                    onPressed: () => _loadMore(next!),
                                    child: Text(context.vv(_loadFailed ? 'Retry' : 'Load more')),
                                  ),
                          );
                        }
                        final item = items[index];
                        return ListTile(
                          leading: Badge(
                            isLabelVisible: item.unread,
                            child: item.image == null
                                ? const Icon(Symbols.notifications)
                                : YtImage(item.image, width: 64, height: 42),
                          ),
                          title: Text(item.message),
                          subtitle: item.time == null ? null : Text(item.time!),
                          onTap: item.videoId == null ? null : () => Navigator.of(context).pop(item),
                        );
                      },
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
