# APIs used by the app


### Experimental TV companion

The optional Wi-Fi search uses the Android channel `youpipe/dial_discovery` to check the active network. It sends an SSDP DIAL discovery datagram and reads the description and YouTube application status over HTTP from the responding private IPv4 address. It follows no redirects and makes no launch requests. Only running DIAL apps that expose a screen identifier can be linked without a code.

The Android TV code is submitted to `POST https://www.youtube.com/api/lounge/pairing/get_screen`. On reconnect the client exchanges the previously linked screen identifier for a temporary token via `POST /api/lounge/pairing/get_lounge_token_batch`. The companion uses `GET /api/lounge/bc/bind` for media events and `POST /api/lounge/bc/bind` to establish the session and send playback controls. Its HTTP client is separate from the account client and does not send Google cookies. Redirects are disabled for these requests. A separate public `GET https://www.youtube.com/oembed` provides the title and channel for the current video when available.

The native account switcher uses InnerTube `account/accounts_list` with the saved session. Selecting a channel follows YouTube's `/signin` channel-switch navigation in the existing WebView cookie jar without displaying that WebView. The app verifies the selected account through `account/account_menu` or the active item from a fresh account list.

Every network API and native channel YouPipe talks to. Nothing here is secret, and the app has no API keys. **Never add real cookies, tokens or signed-in responses to this page.**

| Service | Host | Used for | Code |
|---|---|---|---|
| YouTube InnerTube (WEB) | `www.youtube.com/youtubei/v1` | Search, related, comments, channels, playlists, Shorts, account | `lib/innertube/` |
| YouTube streams (NewPipeExtractor) | `youtube.com`, `googlevideo.com` | Playable URLs, captions, storyboards, chapters, downloads, cast | `StreamExtractorChannel.kt`, `DownloadWorker.kt`, `CastProxy.kt` |
| Google suggest | `suggestqueries.google.com` | Search suggestions | `InnerTube.suggestions` |
| Channel RSS | `www.youtube.com/feeds/videos.xml` | Local subscriptions feed | `lib/data/subscriptions_feed.dart` |
| Return YouTube Dislike | `returnyoutubedislikeapi.com` | Like and dislike counts | `lib/data/ryd.dart` |
| SponsorBlock | `sponsor.ajay.app/api` | Segments to skip | `lib/features/sponsorblock/` |
| Google sign-in | `accounts.google.com` | Optional sign-in, in a WebView | `lib/features/account/` |
| GitHub | `api.github.com`, `github.com`, `raw.githubusercontent.com` | Updates, remote config | `lib/features/update/`, `lib/features/remote_config.dart` |
| Image CDNs | `i.ytimg.com`, `yt3.ggpht.com` | Thumbnails and avatars (not IP-bound) | — |
| Google Cast SDK, DLNA | Local network | Casting | `CastChannel.kt`, `lib/player/dlna.dart` |

## YouTube InnerTube (WEB client)

### Request format

- **Every call:** `POST https://www.youtube.com/youtubei/v1/<endpoint>?prettyPrint=false` with a JSON body `{"context": {"client": {clientName: WEB, clientVersion, hl, gl, visitorData}}, …}`.
- **Client:** `YouTubeClient.web` (`lib/innertube/clients.dart`), `X-YouTube-Client-Name: 1`. The version (`2.20261002.01.00` on 2026-10-03) can be overridden by the remote config.
- **Headers:** `User-Agent` (desktop Chrome), `X-YouTube-Client-Name`, `X-YouTube-Client-Version`, `Origin`/`Referer: https://www.youtube.com`, `X-Goog-Visitor-Id`.
- **Signed in** (`lib/innertube/auth.dart`), these are added:
  - `Cookie`;
  - `Authorization: SAPISIDHASH <ts>_<sha1("<ts> <SAPISID> https://www.youtube.com")>`;
  - `X-Goog-AuthUser: 0`;
  - `X-Origin`.

### Endpoints

| Dart method (`InnerTube`) | Endpoint | Body | Notes |
|---|---|---|---|
| `ensureVisitorData()` | `visitor_id` | none | |
| `home()` | `browse` | `browseId: FEwhat_to_watch` | Signed out with no history: empty plus a `feedNudgeRenderer` |
| `search(q, params:)` / `searchContinuation` | `search` | `query`, `params` / `continuation` | Filter groups come back in the response (`searchFilterGroupRenderer`) |
| `suggestions(input)` | GET `suggestqueries.google.com/complete/search?client=firefox&ds=yt` | | Plain JSON `[input, [suggestions…]]` |
| `related(videoId)` / `nextContinuation` | `next` | `videoId` / `continuation` | `secondaryResults` |
| `watchPage(videoId)` | `next` | `videoId` | Related videos plus the chapter markers from the player bar or chapters panel in the same response |
| `comments(videoId)` / `commentsContinuation` | `next` | `videoId`, then the `comment-item-section` token; replies and sort use their own tokens | Entities in `frameworkUpdates` |
| `postComment` | `comment/create_comment` or `comment/create_comment_reply` | Active channel session, `commentText` and the matching `createCommentParams` or `createReplyParams` from the comments response | Write status and, when included, the new comment entity. Write responses are excluded from diagnostic dumps. |
| `editComment` / `deleteComment` | `comment/update_comment` / `comment/perform_comment_action` | Active channel session and the action parameters from its own comment menu. When missing, use the WEB parameters built from the comment and video IDs. | Confirmed status, updated entity or matching removal action. Write responses are excluded from diagnostic dumps. |
| `channel(id, params:)` | `browse` | `browseId: UC…`, tab `params` | Sort chips' tokens re-sort via `browseContinuation` |
| Channel subscription and bell | `subscription/subscribe`, `subscription/unsubscribe`, `notification/modify_channel_preference` | Signed-in channel session and the action parameters supplied in the channel header | Confirmed by a fresh authenticated channel browse; writes and signed-in channel headers are excluded from diagnostic dumps |
| `playlist(id)` | `browse` | `browseId: VL<id>` | Continuation via `continuationItemViewModel` |
| `browseContinuation` | `browse` | `continuation` | Items under `onResponseReceivedActions` |
| `shorts([token])` | `reel/reel_watch_sequence` | `sequenceParams` (`CA8%3D` fresh) | 1 entry, then 12 per page |
| `accountInfo()` | `account/account_menu` | none | Signed in |
| `accountFeed(id)` | `browse` | `FEhistory`, `FEplaylist_aggregation` | Signed in |
| `accountFeed('FEsubscriptions')` | `browse` `FEsubscriptions`, then browse continuations | Recent uploads and Shorts in the active channel’s Subscriptions tab | Signed in |
| `resolveChannelHandle(handle)` | `navigation/resolve_url` | Resolves an account’s public @handle to its channel ID | Public channel |
| `channelVideoDurations(channelId)` | `browse` with the channel’s Videos tab params | Duration badges matched to RSS uploads by video ID | Public channel |
| `subscribedChannels()` | `browse` `FEchannels`, then `guide` when it's empty | The account's subscriptions: a shelf of `channelRenderer`s; with none, the page holds only its sort menu, and the sidebar (`guideSubscriptionsSectionRenderer`) confirms | Signed in |
| `like(id, liked:)` | `like/like`, `like/removelike` | `target: {videoId}` | Signed in |
| `subscribe(id, subscribe:)` | `subscription/subscribe`, `/unsubscribe` | `channelIds` | Signed in |
| `editPlaylist(id, videoId, add:)` | `browse/edit_playlist` | `playlistId` (`WL` = Watch later), `actions` | Signed in |

**Gone or empty signed out:** `FEtrending`, `FEexplore` (HTTP 400).

### Search filter params (`SearchFilter`)

Videos `EgIQAQ%3D%3D` · Shorts `EgIQCQ%3D%3D` · Channels `EgIQAg%3D%3D` · Playlists `EgIQAw%3D%3D` · Live `EgJAAQ%3D%3D`. The filter sheet uses the params from each response instead.

## Other HTTP APIs

- **Channel RSS:** `GET https://www.youtube.com/feeds/videos.xml?channel_id=UC…` returns the 15 latest uploads (Atom). Each entry has `yt:videoId`, `title`, `published`, `media:thumbnail`, `media:statistics@views`, and a `link` that contains `/shorts/` for Shorts.
- **Return YouTube Dislike:** `GET https://returnyoutubedislikeapi.com/votes?videoId=<id>` returns `{likes, dislikes, viewCount, …}`.
- **SponsorBlock:** `GET https://sponsor.ajay.app/api/skipSegments/<sha256(id)[0:4]>?categories=[…]&actionType=skip`. Only the hash prefix leaves the phone. A 404 means no segments.
- **GitHub Releases:** `GET https://api.github.com/repos/SanuSanal/YouPipe/releases/latest`. The APK is checked against the asset's `digest` (`sha256:<hex>`).
- **Remote config:** `GET https://raw.githubusercontent.com/SanuSanal/YouPipe/main/config/remote.json`, at most every 12 h.

## Platform channels (Dart ↔ Kotlin)

| Channel | Methods | Kotlin |
|---|---|---|
| `youpipe/playback_proxy` | `url({url, mimeType, contentLength?})` → a `http://127.0.0.1:<port>/s/<token>` URL that serves the googlevideo stream in 1 MB ranges (streaming.md) | `PlaybackProxy.kt` |
| `youpipe/stream_extractor` | `getVideoDuration({videoId, hl, gl})` returns seconds for a recorded video when available. | `StreamExtractorChannel.kt` |
| `youpipe/stream_extractor` | `getVideoInfo({videoId, hl, gl, maxHeight})` → video info map (streaming.md). Errors: `AGE_RESTRICTED`, `GEO_RESTRICTED`, `UNAVAILABLE`, `RECAPTCHA`, `BOT_CHECK` ("Sign in to confirm that you're not a bot" over both IPv4 and IPv6; the native side already retried over the other address family, streaming.md), `NO_STREAMS`, `EXTRACTION_FAILED` | `StreamExtractorChannel.kt` |
| `youpipe/downloader` | `enqueue({videoId, title, dir, height, hl, gl})`, `cancel({videoId})`, `status()` → `[{videoId, state, downloaded, total, path, size, height, error}]`, `prune()` | `DownloadChannel.kt`, `DownloadWorker.kt` |
| `youpipe/cookies` | `get({url})` → cookie string; `clear()` | `CookieChannel.kt` |
| `youpipe/cast` (+ `youpipe/cast/events`) | `selectRoute`, `load`, `play`, `pause`, `seek`, `setVolume`, `disconnect`, `relayStart`, `relayUrl`, `relayStop` | `CastChannel.kt`, `CastProxy.kt` |
| `youpipe/updater` | `appInfo()`, `install({path})`, `openUrl({url})` | `UpdateChannel.kt` |
| `youpipe/pip` | `arm({enabled, playing, hasPrevious, width, height})`, `enter()`; from Kotlin: `changed(bool)`, `closed()` (the PiP window was closed, not expanded), `action(previous \| toggle \| next)` (a PiP window button, docs/playback.md) | `MainActivity.kt` |
| `youpipe/system` | `requestNotifications()`; `device()` → `{tv, pip}` (television UI mode or leanback; the PiP feature), read once at startup (docs/ui.md); `playing({playing})`: keep the screen on and hold a Wi-Fi lock while a video plays (needs `ACCESS_WIFI_STATE`; docs/playback.md); `landscape()`: sensor landscape for fullscreen, either side even with rotation lock on (docs/ui.md) | `SystemChannel.kt` |

## Subscription alerts

The optional Android worker runs the same signed-in notification inbox check as the foreground app.
`youpipe/subscription-worker` exchanges the active profile configuration, individual notification payloads,
and the completion status between the headless Dart engine and WorkManager.
