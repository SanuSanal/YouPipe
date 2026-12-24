# Local data

## Database (drift, `lib/data/db/app_database.dart`), schema version 2

| Table | Holds |
|---|---|
| `Videos` | Metadata cache for every video the library refers to |
| `WatchHistory` | One row per video: `watchedAt`, `positionMs`, `durationMs` (resume + red watched bars) |
| `LikedVideos` | Liked videos |
| `Subscriptions` | Channels subscribed on this device |
| `FeedVideos` (`FeedVideoRow`) | Subscription uploads from RSS, last 60 days |
| `Playlists` / `PlaylistItems` (`PlaylistEntryRow`) | Local playlists; **Watch later** is the playlist with `isWatchLater` (created at first launch) |
| `SavedPlaylists` | YouTube playlists saved to the library |
| `SearchHistory` | Search queries |
| `Downloads` (v2) | Offline videos: state, height, path, sizes, error (docs/downloads.md) |

- **Changing the schema:** bump `schemaVersion`, add an `onUpgrade` step, and run `dart run build_runner build --delete-conflicting-outputs`.
- **Drift data classes** that would clash with model names are renamed with `@DataClassName`.

## LibraryRepository (`lib/data/library_repository.dart`)

- **History:**
  - `recordWatch` upserts on play.
  - `PlaybackController` saves the position every 5 s.
  - `resumePosition` returns null below 15 s or near the end.
- **Everything else:** likes, playlists (add/remove/move/rename/delete), Watch later toggle, saved playlists, subscriptions (incl. bulk import), search history.
- **`remoteSync`** (set by the account feature) mirrors likes, subscriptions and Watch later to a signed-in account; it's best-effort.

## Subscriptions feed (`lib/data/subscriptions_feed.dart`)

The signed-in Subscriptions tab reads uploads and its channel list directly from YouTube for the active channel. If the account feed has no videos, it reads the public RSS feeds of those same channels without saving them to the local library. The account feed is prepared in memory after sign-in restoration, and RSS results appear as batches arrive. Each RSS batch is matched by video ID to the duration badges from the same channel’s Videos tab before rendering. The signed-out feed prepares durations for its first visible batch from the same source. The local feed below supplies the signed-out view and the local Home mix.

- `refresh()` fetches each subscription's RSS, six channels at a time. It runs at most every 30 min unless forced (pull-to-refresh, subscribing).
- `watch()` joins `FeedVideos` with `Subscriptions` (for avatars), newest first.

## Home (`lib/data/home_feed.dart`, `HomeMixer`)

Signed-out YouTube has no Home, so it's built on the device. **Sources:**

| Source | Weight |
|---|---|
| The signed-in account's Home (when signed in) | 3 |
| Related videos of the last 6 watched videos (with continuations) | 2 |
| Unwatched subscription uploads from the last 14 days | 2 |
| Topic searches | 1, or 2 when there's nothing personal |

**How they're mixed:**
- Round-robin by weight.
- No repeats, and nothing already ≥90% watched.
- Every source starts at once.

**Topic chips** (Music, Gaming, Live, News, …) are searches. "Recently uploaded" shows the subscription uploads.

**Shorts shelf (`loadHomeShorts`):** Shorts searches (they carry titles and view counts), run at once and merged.
- A topic chip searches its own query.
- "All" picks, at random, two channel names from the last 30 watched videos and the subscription feed, plus one topic. With nothing personal it picks three topics. So each load and each pull-to-refresh gives a different shelf.
- Shorts already in the watch history go last, used only to fill the shelf. The merged list is shuffled and cut to 12.
- It fails only when every search fails.

**Home on launch:** Home and its Shorts shelf wait for the saved sign-in session, then request fresh recommendations. The feed is kept in memory while the app runs and is never saved for the next launch.

## Settings (SharedPreferences keys)

| Key | Meaning |
|---|---|
| `themeMode` | system / dark / light |
| `appLanguage` | Follow device (default), English or Spanish. Applies to app controls and the content request language. Unsupported device languages fall back to English. |
| `gl` | Region for InnerTube and NewPipe |
| `quality` | auto (≤1080p) / higher (≤2160p) / dataSaver (≤480p) |
| `autoplay`, `resume`, `pip` | Playback |
| `saveHistory`, `saveSearchHistory` | false = paused |
| `captionLang` | The last caption language (CC remembers it) |
| `sb_enabled`, `sb_<category>` | SponsorBlock master switch (off by default) and per-category skip/show/off |
| `autoUpdateCheck`, `skippedUpdateVersion` | Updater |
| `remoteConfig`, `remoteConfigAt` | Cached remote config |
| `visitorData` | The anonymous InnerTube session |

**Kept elsewhere:** the Google session cookie is in `flutter_secure_storage` (`yt_cookie`), never in prefs.
