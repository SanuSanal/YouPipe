import 'dart:async';
import 'dart:convert';

import '../../ui/language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../innertube/auth.dart';
import '../../innertube/innertube.dart';
import '../../providers.dart';
import '../../ui/navigation.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/video_tiles.dart';

@immutable
class AuthState {
  const AuthState({this.signedIn = false, this.account});

  final bool signedIn;
  final AccountInfo? account;
}

const _cookieKey = 'yt_cookie';
const _cookies = MethodChannel('youpipe/cookies');

Future<void> restoreYouTubeSession(InnerTube yt) async {
  final saved = await const FlutterSecureStorage().read(key: _cookieKey);
  yt.channelSession = (0, null);
  if (saved == null || !saved.startsWith('{')) {
    yt.cookie = saved;
    return;
  }
  try {
    final session = jsonDecode(saved) as Map<String, dynamic>;
    yt.cookie = session['cookie'] as String?;
    yt.channelSession = (session['index'] as int? ?? 0, session['pageId'] as String?);
  } on FormatException {
    yt.cookie = null;
  }
}

/// Google sign-in (docs/account.md). Optional: everything works signed out. The session cookie lives in encrypted
/// storage and is handed to InnerTube.
final authProvider = AsyncNotifierProvider<AuthController, AuthState>(AuthController.new);

class AuthController extends AsyncNotifier<AuthState> {
  static const _storage = FlutterSecureStorage();

  InnerTube get _yt => ref.read(innerTubeProvider);

  @override
  Future<AuthState> build() async {
    await restoreYouTubeSession(_yt);
    _hookSync();
    if (!_yt.signedIn) return const AuthState();
    _yt.visitorData = null;
    try {
      return AuthState(signedIn: true, account: await _readActiveAccount());
    } catch (e) {
      // Offline or a YouTube hiccup: stay signed in and show the account later.
      debugPrint('YouPipe: account info failed: $e');
      return const AuthState(signedIn: true);
    }
  }

  /// Likes, subscriptions and Watch later also go to the account; the local library stays the source of truth.
  void _hookSync() {
    ref.read(libraryProvider).remoteSync = (action, id, on) {
      if (!_yt.signedIn) return;
      final Future<void> call = switch (action) {
        'like' => _yt.like(id, liked: on),
        'subscribe' => _yt.subscribe(id, subscribe: on),
        'watchLater' => _yt.editPlaylist('WL', id, add: on),
        _ => Future.value(),
      };
      call.catchError((Object e) => debugPrint('YouPipe: account sync $action failed: $e'));
    };
  }

  /// Reads the WebView cookie jar once the login page lands on youtube.com. False if not signed in yet.
  Future<bool> completeSignIn() async {
    final cookie = await _cookies.invokeMethod<String>('get', {'url': 'https://www.youtube.com'});
    if (cookie == null || !isSignedInCookie(cookie)) return false;
    await _storage.write(key: _cookieKey, value: cookie);
    _yt.cookie = cookie;
    _yt.channelSession = (0, null);
    _yt.visitorData = null;
    final account = await _yt.accountInfo().catchError((Object _) => null);
    state = AsyncData(AuthState(signedIn: true, account: account));
    return true;
  }

  Future<List<AccountChannel>> availableChannels() => _yt.accountChannels();

  Future<AccountInfo?> _readActiveAccount({(String, int, String?)? session, AccountChannel? expected}) async {
    final account = await _yt.accountInfo(accountOverride: session).catchError((Object _) => null);
    if (account != null && (expected == null || expected.matches(account))) return account;
    final channels = await _yt.accountChannels(accountOverride: session);
    final selected = channels.where((channel) => channel.selected).toList();
    if (selected.length != 1) return null;
    final channel = selected.single;
    if (expected != null && !expected.matches(channel.profile)) return null;
    return channel.profile;
  }

  Future<bool> switchChannel(AccountChannel target) async {
    final cookie = _yt.cookie;
    if (cookie == null || !isSignedInCookie(cookie)) return false;
    final index = target.accountIndex ?? _yt.channelSession.$1;
    final pageId = target.pageId;
    final original = (cookie, index, pageId);
    final activated = await _activateYouTubeChannel(target, index);
    var session = activated ?? original;
    var account = await _readActiveAccount(session: session, expected: target);
    if (account == null && activated != null && activated.$3 != pageId) {
      session = (activated.$1, activated.$2, pageId);
      account = await _readActiveAccount(session: session, expected: target);
    }
    if (account == null) return false;
    await _storage.write(
      key: _cookieKey,
      value: jsonEncode({'cookie': session.$1, 'index': session.$2, 'pageId': session.$3}),
    );
    _yt.cookie = session.$1;
    _yt.channelSession = (session.$2, session.$3);
    _yt.visitorData = null;
    state = AsyncData(AuthState(signedIn: true, account: account));
    return true;
  }

  Future<(String, int, String?)?> _activateYouTubeChannel(AccountChannel target, int index) async {
    final url =
        target.switchUrl ??
        Uri.https('www.youtube.com', '/signin', {
          'action_handle_signin': 'true',
          'feature': 'channel_switcher',
          'authuser': index.toString(),
          'next': '/',
          'pageid': ?target.pageId,
        });
    final completion = Completer<(String, int, String?)?>();
    final web = WebViewController();
    bool trusted(Uri? uri) =>
        uri?.scheme == 'https' && (uri?.host == 'www.youtube.com' || uri?.host == 'm.youtube.com');
    await web.setJavaScriptMode(JavaScriptMode.unrestricted);
    await web.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) {
          if (trusted(Uri.tryParse(request.url))) return NavigationDecision.navigate;
          if (request.isMainFrame && !completion.isCompleted) completion.complete(null);
          return NavigationDecision.prevent;
        },
        onPageFinished: (address) async {
          final page = Uri.tryParse(address);
          if (completion.isCompleted || !trusted(page) || page!.path == '/signin' || page.path == '/channel_switcher') {
            return;
          }
          try {
            final value = await web.runJavaScriptReturningResult('''
              (() => {
                if (!['https://www.youtube.com', 'https://m.youtube.com'].includes(location.origin)) return null;
                const get = (key) => window.ytcfg?.get?.(key);
                if (get('LOGGED_IN') !== true) return null;
                return JSON.stringify({index: String(get('SESSION_INDEX') ?? ''), id: get('DELEGATED_SESSION_ID') ?? null});
              })()
            ''');
            final decoded = jsonDecode(value.toString());
            final data = decoded is String ? jsonDecode(decoded) : decoded;
            if (data is! Map) return;
            final pageId = data['id']?.toString();
            if (pageId != null && !RegExp(r'^[0-9]+$').hasMatch(pageId)) return;
            final selectedIndex = int.tryParse(data['index'].toString()) ?? index;
            final browserCookie = await _cookies.invokeMethod<String>('get', {'url': 'https://www.youtube.com'});
            if (browserCookie != null && isSignedInCookie(browserCookie) && !completion.isCompleted) {
              completion.complete((browserCookie, selectedIndex, pageId));
            }
          } catch (_) {
            // A redirect can replace the document while its metadata is being read.
          }
        },
      ),
    );
    try {
      await web.loadRequest(url);
      return await completion.future.timeout(
        const Duration(seconds: 9),
        onTimeout: () {
          completion.complete(null);
          return null;
        },
      );
    } on PlatformException {
      return null;
    }
  }

  Future<void> signOut() async {
    await _storage.delete(key: _cookieKey);
    _yt.cookie = null;
    _yt.channelSession = (0, null);
    await _cookies.invokeMethod<bool>('clear');
    state = const AsyncData(AuthState());
  }
}

/// Start from YouTube and let it choose the Google sign-in flow.
const _loginUrl = 'https://www.youtube.com/signin?next=%2F';

Future<void> showYouTubeSignIn(BuildContext context) async {
  final signedIn = await showModalBottomSheet<bool>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    enableDrag: false,
    showDragHandle: false,
    clipBehavior: Clip.antiAlias,
    builder: (_) => const _SignInSheet(),
  );
  if (signedIn == true && context.mounted) showSnack(context, context.vv('Signed in'));
}

class _SignInSheet extends ConsumerStatefulWidget {
  const _SignInSheet();

  @override
  ConsumerState<_SignInSheet> createState() => _SignInSheetState();
}

class _SignInSheetState extends ConsumerState<_SignInSheet> {
  late final WebViewController _controller;
  Uri _page = Uri.parse(_loginUrl);
  int _progress = 0;
  bool _finishing = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (url) {
            if (!mounted) return;
            setState(() {
              _page = Uri.tryParse(url) ?? _page;
              _progress = 0;
              _failed = false;
            });
          },
          onProgress: (progress) {
            if (mounted) setState(() => _progress = progress);
          },
          onWebResourceError: (error) {
            if (mounted && error.isForMainFrame == true) setState(() => _failed = true);
          },
          onPageFinished: _onPageFinished,
        ),
      )
      ..loadRequest(_page);
  }

  Future<void> _onPageFinished(String url) async {
    final page = Uri.tryParse(url);
    if (!mounted || _finishing || page?.scheme != 'https') return;
    if (page?.host != 'www.youtube.com' && page?.host != 'm.youtube.com') return;

    _finishing = true;
    try {
      final ok = await ref.read(authProvider.notifier).completeSignIn();
      if (mounted && ok && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      _finishing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      padding: EdgeInsets.only(bottom: keyboard),
      child: FractionallySizedBox(
        heightFactor: keyboard == 0 ? 0.9 : 1,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Symbols.account_circle),
                title: Text(context.vv('Sign in')),
                subtitle: Text(
                  _page.scheme == 'https' ? _page.host : _page.scheme,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Symbols.close),
                ),
              ),
              if (!_failed && _progress < 100)
                LinearProgressIndicator(value: _progress / 100, minHeight: 2, color: YtColors.red)
              else
                const Divider(height: 2),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    WebViewWidget(controller: _controller),
                    if (_failed)
                      Material(
                        child: EmptyView(
                          icon: Symbols.cloud_off,
                          title: context.vv('Could not open sign-in'),
                          action: FilledButton(
                            onPressed: () {
                              setState(() {
                                _failed = false;
                                _progress = 0;
                              });
                              _controller.reload();
                            },
                            child: Text(context.vv('Try again')),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AccountSwitchSheet extends ConsumerStatefulWidget {
  const _AccountSwitchSheet({required this.active});

  final AccountInfo? active;

  @override
  ConsumerState<_AccountSwitchSheet> createState() => _AccountSwitchSheetState();
}

class _AccountSwitchSheetState extends ConsumerState<_AccountSwitchSheet> {
  late Future<List<AccountChannel>> _channels;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _channels = ref.read(authProvider.notifier).availableChannels();
  }

  Future<void> _select(AccountChannel channel) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (await ref.read(authProvider.notifier).switchChannel(channel)) {
        if (mounted) Navigator.of(context).pop(true);
        return;
      }
    } catch (_) {
      // Keep the current channel if YouTube cannot confirm the selected identity.
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = 'YouTube no confirmó el cambio. Tu canal actual sigue activo.';
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .68),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              title: Text(context.vv('Accounts'), style: YtText.sectionTitle),
              trailing: IconButton(
                tooltip: context.vv('Close'),
                onPressed: _saving ? null : () => Navigator.of(context).pop(),
                icon: const Icon(Symbols.close),
              ),
            ),
            if (_saving) const LinearProgressIndicator(minHeight: 2) else const Divider(height: 1),
            if (_error case final message?)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            Flexible(
              child: FutureBuilder<List<AccountChannel>>(
                future: _channels,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator());
                  }
                  final channels = snapshot.data ?? const [];
                  if (channels.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            snapshot.hasError
                                ? 'No se pudieron cargar tus canales.'
                                : 'YouTube no devolvió canales para esta cuenta.',
                          ),
                          TextButton(
                            onPressed: () => setState(() {
                              _channels = ref.read(authProvider.notifier).availableChannels();
                            }),
                            child: Text(context.vv('Retry')),
                          ),
                        ],
                      ),
                    );
                  }
                  final active = widget.active;
                  final hasActiveMatch = active != null && channels.any((channel) => channel.matches(active));
                  return ListView.builder(
                    padding: const EdgeInsets.only(bottom: 8),
                    shrinkWrap: true,
                    itemCount: channels.length,
                    itemBuilder: (context, index) {
                      final channel = channels[index];
                      final profile = channel.profile;
                      final selected = hasActiveMatch ? channel.matches(active) : channel.selected;
                      final details = {profile.handle, channel.details}.whereType<String>().join(' · ');
                      return ListTile(
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        minTileHeight: 48,
                        leading: Avatar(profile.photo, size: 34, name: profile.name),
                        title: Text(profile.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: details.isEmpty ? null : Text(details, maxLines: 1, overflow: TextOverflow.ellipsis),
                        selected: selected,
                        trailing: selected ? const Icon(Symbols.check) : null,
                        enabled: selected || channel.enabled,
                        onTap: _saving || selected || !channel.enabled ? null : () => _select(channel),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The top of the You tab: the account (or a Sign in prompt), and the account's own YouTube lists.
Widget accountHeader(BuildContext context, WidgetRef ref) {
  final auth = ref.watch(authProvider).value ?? const AuthState();
  final c = context.yt;
  final account = auth.account;
  if (!auth.signedIn) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          CircleAvatar(
            radius: 36,
            backgroundColor: c.chip,
            child: Icon(Symbols.person, size: 40, color: c.textSecondary),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.vv('You'), style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
                Text(
                  context.vv('Your library lives on this device'),
                  style: TextStyle(color: c.textSecondary, fontSize: 13),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => showYouTubeSignIn(context),
                  style: OutlinedButton.styleFrom(
                    shape: const StadiumBorder(),
                    foregroundColor: c.link,
                    side: BorderSide(color: c.divider),
                  ),
                  icon: const Icon(Symbols.account_circle),
                  label: Text(context.vv('Sign in (optional)')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
  Future<void> switchAccount() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => _AccountSwitchSheet(active: account),
    );
    if (changed == true && context.mounted) showSnack(context, context.vv('Channel updated'));
  }

  Future<void> viewChannel(String handle) async {
    final id = await ref.read(innerTubeProvider).resolveChannelHandle(handle).catchError((Object _) => null);
    if (!context.mounted || ref.read(authProvider).value?.account?.handle != handle) return;
    if (id == null) {
      showSnack(context, context.vv('Could not open your channel'));
    } else {
      openChannel(context, ref, id);
    }
  }

  void open(String browseId, String title) =>
      context.push('${branchPrefix(context)}/account/$browseId?title=${Uri.encodeQueryComponent(title)}');
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            IconButton(
              tooltip: context.vv('Switch account'),
              padding: EdgeInsets.zero,
              icon: Avatar(account?.photo, size: 72, name: account?.name),
              onPressed: switchAccount,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(account?.name ?? 'Signed in', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
                  if (account?.handle != null) Text(account!.handle!, style: TextStyle(color: c.textSecondary)),
                  TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: c.link),
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (d) => AlertDialog(
                          title: Text(context.vv('Sign out?')),
                          content: Text(context.vv('Your library on this device stays.')),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(d, false), child: Text(context.vv('Cancel'))),
                            TextButton(onPressed: () => Navigator.pop(d, true), child: Text(context.vv('Sign out'))),
                          ],
                        ),
                      );
                      if (ok == true) await ref.read(authProvider.notifier).signOut();
                    },
                    child: Text(context.vv('Sign out')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: switch (account?.handle) {
                  final handle? when handle.startsWith('@') => () => viewChannel(handle),
                  _ => null,
                },
                child: Text(context.vv('View channel'), textAlign: TextAlign.center),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.tonal(
                onPressed: switchAccount,
                child: Text(context.vv('Switch account'), textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text(context.vv('Your YouTube account'), style: YtText.sectionTitle),
      ),
      ListTile(
        leading: const Icon(Symbols.history, weight: 300),
        title: Text(context.vv('YouTube history')),
        onTap: () => open('FEhistory', 'YouTube history'),
      ),
      ListTile(
        leading: const Icon(Symbols.video_library, weight: 300),
        title: Text(context.vv('YouTube playlists')),
        onTap: () => open('FEplaylist_aggregation', 'Playlists'),
      ),
      ListTile(
        leading: const Icon(Symbols.schedule, weight: 300),
        title: Text(context.vv('Watch later')),
        onTap: () => openPlaylist(context, ref, 'WL'),
      ),
      ListTile(
        leading: const Icon(Symbols.thumb_up, weight: 300),
        title: Text(context.vv('Liked videos')),
        onTap: () => openPlaylist(context, ref, 'LL'),
      ),
      ListTile(
        leading: const Icon(Symbols.subscriptions, weight: 300),
        title: Text(context.vv('Import subscriptions from your account')),
        onTap: () => _importAccountSubscriptions(context, ref),
      ),
    ],
  );
}

Future<void> _importAccountSubscriptions(BuildContext context, WidgetRef ref) async {
  showSnack(context, 'Importing subscriptions…');
  try {
    final yt = ref.read(innerTubeProvider);
    var page = await yt.subscribedChannels();
    final channels = <ChannelItem>[...page.entries.allItems.whereType<ChannelItem>()];
    // Follow continuations (large subscription lists come in pages).
    while (page.continuation != null && channels.length < 5000) {
      page = await yt.browseContinuation(page.continuation!);
      final more = page.entries.allItems.whereType<ChannelItem>().toList();
      if (more.isEmpty) break;
      channels.addAll(more);
    }
    await ref.read(libraryProvider).importSubscriptions(channels);
    unawaited(ref.read(subscriptionsFeedServiceProvider).refresh(force: true));
    if (context.mounted) {
      showSnack(
        context,
        channels.isEmpty
            ? 'Your YouTube account has no subscriptions'
            : 'Imported ${channels.length} subscription${channels.length == 1 ? '' : 's'}',
      );
    }
  } catch (e, st) {
    debugPrint('YouPipe: account subscriptions import failed: $e\n$st');
    if (context.mounted) showSnack(context, 'Couldn\'t import subscriptions');
  }
}

/// An account list (YouTube history, playlists).
final accountFeedProvider = AsyncNotifierProvider.autoDispose
    .family<AccountFeedController, PagedList<FeedEntry>, String>(AccountFeedController.new);

class AccountFeedController extends AsyncNotifier<PagedList<FeedEntry>> {
  AccountFeedController(this.browseId);

  final String browseId;

  @override
  Future<PagedList<FeedEntry>> build() async {
    final page = await ref.read(innerTubeProvider).accountFeed(browseId);
    return PagedList(page.entries, continuation: page.continuation);
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || !current.hasMore || current.loadingMore) return;
    state = AsyncData(PagedList(current.items, continuation: current.continuation, loadingMore: true));
    try {
      final more = await ref.read(innerTubeProvider).browseContinuation(current.continuation!);
      state = AsyncData(PagedList([...current.items, ...more.entries], continuation: more.continuation));
    } catch (_) {
      state = AsyncData(PagedList(current.items, continuation: current.continuation));
    }
  }
}

class AccountFeedScreen extends ConsumerWidget {
  const AccountFeedScreen({super.key, required this.browseId, required this.title});

  final String browseId;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feed = ref.watch(accountFeedProvider(browseId));
    final entries = feed.value?.items ?? const <FeedEntry>[];
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        leading: IconButton(onPressed: () => context.pop(), icon: const Icon(Symbols.arrow_back)),
      ),
      body: feed.hasError && entries.isEmpty
          ? ErrorView(error: feed.error!, onRetry: () => ref.invalidate(accountFeedProvider(browseId)))
          : feed.isLoading && entries.isEmpty
          ? const LoadingView()
          : LoadMoreListener(
              onLoadMore: () => ref.read(accountFeedProvider(browseId).notifier).loadMore(),
              child: ListView.builder(
                itemCount: entries.length,
                itemBuilder: (_, i) => switch (entries[i]) {
                  ItemEntry(item: final VideoItem v) => VideoRow(v),
                  final e => FeedEntryView(e),
                },
              ),
            ),
    );
  }
}
