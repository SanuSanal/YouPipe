# Google account (optional)

The signed-in channel screen reads subscription and bell state from the active account's channel header.
It submits the action YouTube supplied for that channel and refreshes the header to confirm the result.
The Subscriptions tab refreshes after subscribing or unsubscribing. Signed-out channel screens use the local library.

- **Sign-in:**
  - You → "Sign in (optional)" opens a Flutter sheet in the You tab. The sheet displays the current domain and hosts the YouTube sign-in URL in a WebView. YouTube directs the user to Google and returns to YouTube after authentication.
  - When a youtube.com page loads, the app reads the session cookie through `youpipe/cookies` (CookieManager, since the auth cookies are HttpOnly).
  - The cookie is stored in `flutter_secure_storage` (`yt_cookie`).
  - **Never type credentials on the user's behalf** (AGENTS.md).
- **Switch accounts:** Tap the signed-in account photo or Switch account in You. View channel resolves the active account’s @handle and opens its channel. The Flutter sheet shows the channels from YouTube's account-list response. Selecting a row follows YouTube's channel activation in the existing browser session in the background. The fork verifies the returned active identity before saving the selection and refreshing Home.
- **Requests:** `InnerTube` adds `Cookie`, `Authorization: SAPISIDHASH …` (origin `https://www.youtube.com`), `X-Goog-AuthUser` and `X-Origin` while the cookie holds `SAPISID` or `__Secure-3PAPISID`. The account index defaults to 0 for older sessions. A delegated channel also supplies `X-Goog-PageId`.
- **What signing in adds:**
  - The account's YouTube recommendations, mixed into Home (`HomeMixer`, weight 3).
  - Home and its Shorts shelf wait for the saved channel session at startup before requesting a fresh feed.
  - In the You tab: YouTube history (`FEhistory`), YouTube playlists (`FEplaylist_aggregation`), Watch later (`VLWL`), Liked videos (`VLLL`).
  - The Subscriptions tab shows the active channel’s YouTube feed and follows channel changes automatically. Signed-out users still see their device subscriptions.
  - **Import subscriptions from your account:** `FEchannels`, all pages, into the local subscriptions.
  - **Sync:** likes, subscribe/unsubscribe and Watch later are mirrored to the account (`LibraryRepository.remoteSync`). This is best-effort; the local library stays the source of truth.
- **Sign out:** deletes the stored cookie and clears the WebView cookies. The local library stays.
- **Status (2026-10-04, with the user's account, every change undone afterwards):**
  - Sign-in, the account's Home, YouTube playlists, Liked videos and Watch later pages: work.
  - Like → the video appears in the account's Liked videos; unlike removes it. `like/like` answers with a `runAttestationCommand` but the like counts anyway.
  - Subscribe/unsubscribe and Watch later add/remove reach the account (`edit_playlist` answers `STATUS_SUCCEEDED`).
  - Import from the account: the subscribed channel came back. An account without subscriptions gets "Your YouTube account has no subscriptions".
  - The account's own lists use the older `playlistHeaderRenderer`, which `parsePlaylist` reads too (title, Private, video count, banner thumbnail).
