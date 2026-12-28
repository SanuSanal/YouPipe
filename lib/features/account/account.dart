import 'dart:async';
import 'dart:convert';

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
  const AuthState({this.signedIn = false, this.account, this.loading = false, this.expired = false});

  final bool signedIn;

  /// Remembered from the last time, until it's loaded again; null when it was never loaded.
  final AccountInfo? account;
  final bool loading;

  /// YouTube no longer accepts the session, so requests are answered as if signed out.
  final bool expired;
}

const _cookieKey = 'yt_cookie';

/// Who's signed in, as JSON.
const _accountKey = 'yt_account';
const _cookies = MethodChannel('youpipe/cookies');

/// Google sign-in (docs/account.md). Optional: everything works signed out. The session cookie lives in encrypted
/// storage and is handed to InnerTube.
final authProvider = AsyncNotifierProvider<AuthController, AuthState>(AuthController.new);

class AuthController extends AsyncNotifier<AuthState> {
  static const _storage = FlutterSecureStorage();

  InnerTube get _yt => ref.read(innerTubeProvider);

  @override
  Future<AuthState> build() async {
    final cookie = await _storage.read(key: _cookieKey);
    _yt.cookie = cookie;
    _hookSync();
    if (!_yt.signedIn) return const AuthState();
    AccountInfo? known;
    try {
      known = AccountInfo.fromJson(jsonDecode(await _storage.read(key: _accountKey) ?? 'null'));
    } catch (e) {
      debugPrint('YouPipe: remembered account unreadable: $e');
    }
    // Once this state is in place.
    Timer.run(() {
      if (ref.mounted) unawaited(loadAccount());
    });
    return AuthState(signedIn: true, account: known, loading: true);
  }

  /// Asks YouTube who's signed in. Offline or on an error the account stays as it was.
  Future<void> loadAccount() async {
    final cookie = _yt.cookie;
    final known = state.value?.account;
    state = AsyncData(AuthState(signedIn: true, account: known, loading: true));
    AccountInfo? account;
    var expired = false;
    try {
      account = await _yt.accountInfo();
      if (account == null) debugPrint('YouPipe: YouTube named no account');
    } on SessionExpired {
      debugPrint('YouPipe: the sign-in has expired');
      expired = true;
    } catch (e) {
      debugPrint('YouPipe: account info failed: $e');
    }
    // Signed out, or in again, meanwhile.
    if (!ref.mounted || _yt.cookie != cookie) return;
    state = AsyncData(AuthState(signedIn: true, account: account ?? known, expired: expired));
    if (account != null) await _storage.write(key: _accountKey, value: jsonEncode(account.toJson()));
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
    if (!await _takeCookie()) return false;
    state = const AsyncData(AuthState(signedIn: true, loading: true));
    await _storage.delete(key: _accountKey);
    await loadAccount();
    if (state.value?.expired ?? false) {
      // Read too early: the page was still setting its cookies.
      await Future<void>.delayed(const Duration(seconds: 2));
      if (await _takeCookie()) await loadAccount();
    }
    ref.invalidate(homeProvider);
    return true;
  }

  Future<bool> _takeCookie() async {
    final cookie = await _cookies.invokeMethod<String>('get', {'url': 'https://www.youtube.com'});
    if (cookie == null || !isSignedInCookie(cookie)) return false;
    await _storage.write(key: _cookieKey, value: cookie);
    _yt.cookie = cookie;
    return true;
  }

  Future<void> signOut() async {
    await _storage.delete(key: _cookieKey);
    await _storage.delete(key: _accountKey);
    _yt.cookie = null;
    await _cookies.invokeMethod<bool>('clear');
    state = const AsyncData(AuthState());
    ref.invalidate(homeProvider);
  }
}

/// Google's own sign-in page, landing on youtube.com. The user types their credentials into Google's page; the app
/// only reads the resulting session cookie.
const _loginUrl =
    'https://accounts.google.com/ServiceLogin?service=youtube&uilel=3&passive=true'
    '&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop%26hl%3Den'
    '%26next%3Dhttps%253A%252F%252Fwww.youtube.com%252F&hl=en';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  late final WebViewController _controller;
  int _progress = 0;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(onProgress: (p) => setState(() => _progress = p), onPageFinished: _onPageFinished),
      )
      ..loadRequest(Uri.parse(_loginUrl));
  }

  Future<void> _onPageFinished(String url) async {
    final host = Uri.tryParse(url)?.host ?? '';
    if (_finishing || !(host == 'www.youtube.com' || host == 'm.youtube.com')) return;
    _finishing = true;
    final ok = await ref.read(authProvider.notifier).completeSignIn();
    if (!mounted) return;
    if (ok) {
      final name = ref.read(authProvider).value?.account?.name;
      context.pop(true);
      showSnack(context, name == null ? 'Signed in' : 'Signed in as $name');
    } else {
      _finishing = false;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Sign in'),
      leading: IconButton(onPressed: () => context.pop(), icon: const Icon(Symbols.close)),
      bottom: _progress < 100
          ? PreferredSize(
              preferredSize: const Size.fromHeight(2),
              child: LinearProgressIndicator(value: _progress / 100, minHeight: 2, color: YtColors.red),
            )
          : null,
    ),
    body: WebViewWidget(controller: _controller),
  );
}

/// The You tab's picture in the bottom bar, like YouTube's: the account's photo, ringed while selected. Null (the usual
/// icon) while signed out or without a photo.
Widget? accountNavIcon(BuildContext context, WidgetRef ref, bool selected) {
  final auth = ref.watch(authProvider).value;
  final photo = auth?.account?.photo;
  if (auth == null || !auth.signedIn || auth.expired || photo == null) return null;
  return Container(
    width: 26,
    height: 26,
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: selected ? context.yt.textPrimary : Colors.transparent, width: 1.5),
    ),
    child: Avatar(photo, size: 19),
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
                const Text('You', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
                Text('Your library lives on this device', style: TextStyle(color: c.textSecondary, fontSize: 13)),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => context.push('/login'),
                  style: OutlinedButton.styleFrom(
                    shape: const StadiumBorder(),
                    foregroundColor: c.link,
                    side: BorderSide(color: c.divider),
                  ),
                  icon: const Icon(Symbols.account_circle),
                  label: const Text('Sign in (optional)'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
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
            Avatar(account?.photo, size: 72, name: account?.name),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    account?.name ?? (auth.expired ? 'Signed out by YouTube' : 'Signed in'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                  ),
                  if (auth.expired) ...[
                    Text('Your sign-in has expired', style: TextStyle(color: c.textSecondary)),
                    TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: c.link),
                      onPressed: () => context.push('/login'),
                      child: const Text('Sign in again'),
                    ),
                  ] else if (account != null) ...[
                    if (account.handle ?? account.email case final detail? when detail != account.name)
                      Text(detail, style: TextStyle(color: c.textSecondary)),
                  ] else if (auth.loading)
                    Text('Loading your account…', style: TextStyle(color: c.textSecondary))
                  else ...[
                    Text("Couldn't load your name and photo", style: TextStyle(color: c.textSecondary)),
                    TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: c.link),
                      onPressed: () => ref.read(authProvider.notifier).loadAccount(),
                      child: const Text('Try again'),
                    ),
                  ],
                  TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: c.link),
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (d) => AlertDialog(
                          title: const Text('Sign out?'),
                          content: const Text('Your library on this device stays.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                            TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Sign out')),
                          ],
                        ),
                      );
                      if (ok == true) await ref.read(authProvider.notifier).signOut();
                    },
                    child: const Text('Sign out'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text('Your YouTube account', style: YtText.sectionTitle),
      ),
      ListTile(
        leading: const Icon(Symbols.history, weight: 300),
        title: const Text('YouTube history'),
        onTap: () => open('FEhistory', 'YouTube history'),
      ),
      ListTile(
        leading: const Icon(Symbols.video_library, weight: 300),
        title: const Text('YouTube playlists'),
        onTap: () => open('FEplaylist_aggregation', 'Playlists'),
      ),
      ListTile(
        leading: const Icon(Symbols.schedule, weight: 300),
        title: const Text('Watch later'),
        onTap: () => openPlaylist(context, ref, 'WL'),
      ),
      ListTile(
        leading: const Icon(Symbols.thumb_up, weight: 300),
        title: const Text('Liked videos'),
        onTap: () => openPlaylist(context, ref, 'LL'),
      ),
      ListTile(
        leading: const Icon(Symbols.subscriptions, weight: 300),
        title: const Text('Import subscriptions from your account'),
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
