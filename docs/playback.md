# Playback

When the player controls are hidden, their outer overlay stops reacting to playback-position updates. Visible buffering and the narrow progress bar still track the player independently.

## Pieces

- **`VideoPlayerService`** (`lib/player/video_player_service.dart`) owns the one `VideoPlayerController`.
  - **`open(id)` picks the source:**
    1. a downloaded file (no network needed);
    2. live → HLS;
    3. the DASH manifest;
    4. muxed 360p.
  - **Recovery:** a mid-play error (an expired or rejected URL, or the network dropping) re-resolves and resumes at the same position: the last one seen before the error, since `video_player` resets the value to 0:00 and speed 1 when it errors. Before 2026-10-05 it read the reset value, so a stall that ended in an error restarted the video from the beginning.
    - Up to 3 re-resolves in a row (`VideoPlayerService.nextRecovery`); playing a minute past the last recovery point earns a fresh budget, so a long video recovers as often as it needs to but a broken stream doesn't loop. Before 2026-10-04 it was once per video, so a long background session ended on "Tap to retry".
    - **Offline:** if the re-resolve fails and `www.youtube.com` doesn't resolve, the video stays loading and tries again after 5, 15, 30 s and then every minute, for about 5 minutes. The media notification shows buffering meanwhile (still "playing", so the service stays in the foreground). Only then does the error show.
  - **Completion:** it fires `completed` when a video ends.
    - **Live HLS ends only when ExoPlayer does** (`HlsVideoPlayerController`). `video_player` reads the duration once, when the player is ready, clamps every later position to it, and calls `position == duration` completed. A live stream with DVR that is younger than the DVR window has a growing window, so its position passed that stale duration within seconds. The stream then "ended": Up next started, Cancel left a replay button over the still-playing video, and the session dropped the keep-screen-on and wake locks, so the screen turned off. A stream older than its DVR window has a sliding window and never showed this (reported 2026-11-29). The controller keeps the polled position, and any seek past the duration, 1 ms short of it; ExoPlayer's real end still completes the video.
- **`YouPipeAudioHandler`** mirrors the player to the media session (notification, lock screen, headset):
  - previous / play-pause / next / stop, seek ±10 s;
  - next, previous and stop call the `PlaybackController`. Stop closes the video like the mini player's close (before 2026-10-05 it left the watch page showing a video that wasn't loaded).
  - **Ending the session (`cleared`):** if a video is playing, it first reports paused, then goes idle 500 ms later. audio_service detaches the notification on pause and cancels it on idle. Android applies the detach a moment later, so going idle straight away left a stale notification after Stop or closing the mini player mid-play (fixed 2026-10-05).
  - audio_service finds the notification and button icons by name, so release resource shrinking must keep them (`res/raw/keep.xml`, release.md). Without them, on Android 13+ every state update threw and no notification or lock-screen controls appeared.
- **`PlaybackController`** (`playbackProvider`):
  - **State:** `NowPlaying` (video, queue, index, loop).
  - **Commands:** `play`, `next`, `previous`, `playNext`, `addToQueue`, `toggleLoop`, `stop`.
  - **Previous** restarts the video after its first 5 s, else goes back one in the queue. With nothing to go back to (`NowPlaying.hasPrevious`, the first video in the queue), the Previous buttons in the player, fullscreen, the mini player and the PiP window are disabled and dimmed, like YouTube's (2026-11-28). The notification and headset previous still restart the video.
  - **Resume:** uses `LibraryRepository.resumePosition`.
  - **History:** records each watch and saves the position every 5 s.
  - **Video info:** when it arrives, fills in the channel avatar and other details.
- **Autoplay:**
  - When a video ends, the next queued video plays.
  - Otherwise, if Autoplay is on, the first related video that isn't a Short, live, or already finished plays (`upNextProvider`).
  - The Next button always does this, even with Autoplay off.
  - **Fetched early and kept alive:** `PlaybackController` listens to the current video's `upNextProvider` from the moment it starts. The mini player and the background show no related list, and Riverpod 3 drops an unlistened `autoDispose` provider, so the old one-off `ref.read` at the end of the video could be lost and nothing played (reported 2026-10-04). A failed fetch is tried once more.
  - **The switch is in the player**, like YouTube: the small play/pause toggle in the top row (`_AutoplaySwitch`), with "Autoplay is on/off" over the video. It's no longer in Settings; the stored setting (`autoplay`) is unchanged.
  - **Up next countdown:** on the watch page or in fullscreen, with the app in front, the player shows "Up next in 5" with the video, Cancel and Play now (`upNextCountdownProvider`; Play now has focus on a TV). Cancel leaves the ended video with its replay button. In the mini player, PiP or the background the next video starts straight away.

## Watch-page features

- **Quality:**
  - The setting caps the manifest's height. Auto is ≤1080p.
  - In the player sheet, a fixed height rebuilds the manifest at that cap (`setMaxHeight`), keeping position, speed and play state.
  - ExoPlayer also caps to the display size.
- **Captions (`captionsProvider`):**
  - The VTT track is set on the controller (`WebVTTCaptionFile`) and drawn by `CaptionOverlay` (white on 75% black).
  - Auto-generated tracks carry karaoke markup (`word<00:00:15.080><c> next</c>`), which `cleanVtt` strips first; otherwise it shows as text.
  - The chosen language carries over to the next videos (`captionLang`); the manual track is preferred over the auto-generated one.
- **Live streams:** a LIVE badge takes the place of the time, and there's no seek bar.
  - **Behind live (2026-12-20):** like YouTube's, the badge's dot is red at the live edge and turns grey once the stream is more than 10 s behind (`VideoPlayerService.behindLive`, `behindLiveProvider`). A tap on the grey badge goes back to live (`goLive`) and plays.
  - **How far behind** is measured on the wall clock (`LiveLag`): video_player can't say where the live edge is (its duration is read once, and a sliding window keeps the position roughly still). Every second the stream doesn't advance (paused, rebuffering, re-opening) adds a second; playing faster than 1× wins time back, down to zero. A paused player sends no updates, so a 1 s timer also checks. Counting starts at the first frame played.
  - **Going live re-opens the stream** from the same (cached) HLS URL with no start point, keeping the video info and speed. ExoPlayer starts a fresh live playlist at the live edge; a seek can't get there, because it stops at the stale duration. Opening with no start point resets the lag; a recovery or a quality change resumes where the stream was, so it stays behind.
- **Chapters and storyboards** come from video info. The seek bar shows chapter gaps, and the storyboard frame and chapter title while dragging.
- **Speed:** 0.25–2×. Hold the video for 2× while held.
- **Sleep timer:** 10–60 min, or the end of the video. "End of video" sets `VideoPlayerService.stopAtEnd`, and `PlaybackController._onCompleted` then stops there instead of going on to the queue or Autoplay (until 2026-11-25 the next video started anyway). Pauses go through `VideoPlayerService.pause()`.
- **The player settings sheet** (`showPlayerSettings`) draws with its own `Consumer` ref, but its choices (quality, speed, captions, sleep timer) act with the player's ref: they run after the sheet has closed, when the sheet's ref is disposed. Until 2026-11-25 the sleep timer and captions choices threw there and did nothing.
- **Loop:** `setLooping`.
- **SponsorBlock:**
  - **Off by default** (`sb_enabled`, since 2026-10-04): skipping changes how videos play compared with YouTube, so the user turns it on in Settings → SponsorBlock ("Skip sponsors and more"). While it's off nothing is fetched and the seek bar has no segment colours.
  - `sbSkipperProvider` seeks past "skip" segments once each.
  - A toast with Undo appears, and closes by itself after 4 s.
  - The segments are coloured on the seek bar.
- **PiP:**
  - Armed while a video plays (if enabled), only when the play state or shape changes. Never on devices without the PiP feature (most TVs, Fire TV): `SystemChannel.supportsPip`.
  - Android 12+ enters automatically on Home; older versions enter from `onUserLeaveHint`.
  - **The window's buttons:** previous, play/pause and next, like YouTube's. `MainActivity.actions()` gives them to Android as `RemoteAction`s (`res/drawable/ic_pip_*.xml`). Their broadcasts come back to a not-exported receiver, which sends `action` on `youpipe/pip`; `Pip.onAction` (main.dart) runs the media session's previous, play/pause and next. `arm` carries `playing`, which picks play or pause, and `hasPrevious`. Without a previous video, Previous is a disabled action with a 38% white icon (`ic_pip_previous_disabled.xml`): OriginOS ignores taps on a disabled action but doesn't dim it, and stock Android dims it a little more on top. Stock Android makes these buttons from the media session when an app gives none, so the Moto had them without this. vivo's OriginOS (iQOO, Android 16) showed only settings and fullscreen (fixed 2026-11-28).
  - The window then shows only the video. The app root draws it (`MaterialApp.router` `builder` in `main.dart`) above every route, with the pages kept mounted but offstage, so it covers Settings and sign-in too. Those open above the shell, and before 2026-10-04 PiP from Settings showed the Settings page.
- **Fullscreen:** `fullscreenProvider`. The shell switches to immersive mode (plus landscape on phones and tablets) and shows `PlayerView(fullscreen: true)`. On a TV a picked video starts fullscreen (`playVideo`).
  - Swipe up on the expanded video to enter it, swipe down in fullscreen to leave (more than 48 dp or a fling), like YouTube.
  - **Lock screen** (the lock button in the fullscreen controls): `screenLockProvider` blocks touches, Back and the navigation keys until the user taps the unlock button; the volume buttons keep working. It resets whenever fullscreen changes (docs/ui.md).
- **Staying awake:** while the session plays (`sessionPlaying`, see "The session's playing state" below), `VideoPlayerService` tells `youpipe/system` → `playing`:
  - the activity keeps the screen on (`FLAG_KEEP_SCREEN_ON`), which only matters while the app is visible: the watch page, fullscreen, the mini player or PiP;
  - a Wi-Fi lock (`WIFI_MODE_FULL_HIGH_PERF`, what ExoPlayer's `WAKE_MODE_NETWORK` uses) keeps Wi-Fi out of power save with the screen off. audio_service already holds the CPU wakelock while playing, but video_player's ExoPlayer holds no Wi-Fi lock.
- **Remote and keyboard keys:** see docs/ui.md, "The TV remote".
- **Background:**
  - `VideoPlayerOptions(allowBackgroundPlayback: true)` plus the audio_service foreground service.
  - Tested for 11 minutes screen-off in Phase 0.
  - **The session's playing state** (`VideoPlayerService.sessionPlaying`) drives the media session, the screen-on flag and the Wi-Fi lock. It follows the video's intent to play, not ExoPlayer's `isPlaying`:
    - **Why:** audio_service leaves the foreground and drops its CPU wakelock as soon as the session reports "not playing", and Android 12+ won't let a backgrounded app start a foreground service again. ExoPlayer reports "not playing" on every rebuffer (`onIsPlayingChanged`, which video_player forwards). So with the screen off, the first rebuffer released the foreground service, the wakelock and the Wi-Fi lock, and the video stopped a few minutes in until the app was reopened (reported 2026-11-25). With the screen on the app is in front and can start it again, so it never showed.
    - **A rebuffer** keeps the earlier answer (`intendsToPlay`). A drop to "not playing" waits 1 s, because when buffering ends the ready state arrives just before "playing".
    - **Loading** with autoplay (the next video, a recovery, a quality change) counts as playing (`_opening`), so the session goes straight from one video to the next.
    - **The end of a video** holds the session for up to 30 s (`_endHold`). `PlaybackController._onCompleted` releases it once nothing follows (Autoplay off, no related video); an Up next countdown keeps it until the countdown ends or the hold runs out.
    - **A real pause** from the notification, the headset or the sleep timer goes through `VideoPlayerService.pause()` and counts at once. A failure that shows its error ends the session's playing (`YouPipeAudioHandler.failed`).
  - **Swiping the app away in Recents stops the video**, like YouTube (`YouPipeAudioHandler.onTaskRemoved` runs the notification's Stop). audio_service's default does nothing there, so the foreground service kept it playing (reported 2026-10-06). Leaving with Home keeps it playing in the background.
  - **Closing the PiP window stops the video too.** Android only stops the activity then (the task stays, so `onTaskRemoved` doesn't fire). `MainActivity.onPictureInPictureModeChanged` tells it apart from expanding the window by the lifecycle (stopped, not started) and sends `closed` on `youpipe/pip`; `Pip.onClosed` runs the same Stop (found 2026-10-06).

## Shorts

`ShortsScreen` (the tab, or `…/short/:id`) gives each page its own controller (looping), preloads ±1, and pauses the main player while visible. Shorts are recorded in history.

A Short plays only while its page is the current route, its tab is on screen and the watch page is closed. "On screen" comes from `TickerMode`: the shell keeps the Shorts tab alive offstage, and Riverpod pauses an offstage widget's listeners, so watching `currentTabProvider` alone missed the switch. Back from the Shorts tab used to leave the Short playing behind Home (fixed 2026-10-04).
