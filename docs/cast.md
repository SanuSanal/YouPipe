# Casting

Ported from YouPipe Music (see its `docs/cast.md` for the protocol details) and adapted for video.

- **Devices:**
  - **Chromecast** through the Google Cast SDK with the Default Media Receiver (`CastChannel.kt`, `CastOptionsProvider.kt`). Discovery is active while the app is in the foreground.
  - **DLNA/UPnP TVs** through SSDP discovery and SOAP AVTransport (`lib/player/dlna.dart`). The DIDL class is `object.item.videoItem.movie`.
  - **Android TVs with the YouPipe TV app open,** through its mDNS announcement (`TvAppFinder.kt`).
- **The relay (`CastProxy.kt`):**
  - **Why:** receivers can't fetch googlevideo URLs, which are bound to the phone, so the phone serves the video on the LAN: `http://<phone-ip>:<port>/a/<token>`.
  - **What it serves:**
    - a downloaded file, at its own quality;
    - otherwise YouTube's separate H.264 and AAC files **joined into one MP4 on the fly** (`JoinedMp4.kt`), up to 1080p; on a Chromecast 60 fps video is limited to 720p, as older ones can't play more;
    - YouTube's muxed MP4 (360p) only if the files can't be joined and it exists. YouTube stopped offering it by 2026-12-28, which broke casting until then (streaming.md).
  - **Refused requests:** googlevideo sometimes answers a good URL with a 403 for a moment. `CastProxy.Remote` waits and tries again, with a freshly extracted URL every second time, up to 5 times.
  - A Wi-Fi lock and wake lock are held while casting.
- **The joined file (`JoinedMp4.kt`):**
  - Both files are fragmented MP4s whose index (`sidx`) gives every segment's size and time, so the joined file's exact size and layout are known up front and any byte range is made on demand. Nothing is re-encoded or stored.
  - There's one chunk per video segment: the video and the audio that plays with it, **cut into half-second pieces of each in turn**. The pieces must stay short: with YouTube's own 5 to 10 s segments in turn, the user's Samsung TV read 2.9 MB and then waited forever.
  - A chunk's size is fixed before it's made: the video segment, every audio segment it touches, and room for the boxes. The rest is an empty `free` box, about 7% of the file in the test video.
  - A `sidx` at the start and an `mfra` seek table at the end let the TV seek.
  - Tested by `android/app/src/test/.../JoinedMp4Test.kt` (testing.md).
- **The bridge (`castBridgeProvider`, `lib/features/cast/cast_feature.dart`):**
  - **On connect:** the current video loads on the receiver at the phone's position, and the phone pauses.
  - **New videos** (a tap, the queue, autoplay) go to the receiver.
  - **When the receiver finishes**, the queue or autoplay continues straight away, without the Up next countdown (the casting view has no room for it). Receivers repeat "finished" with every update, so it only counts once.
  - **On disconnect,** the phone seeks to where the TV was and stays paused.
  - **When a video can't be played** (no streams, or a DLNA TV that hasn't started 30 s after Play), `castFailedProvider` makes the player say so, with Retry.
- **UI:**
  - The Cast button (top bar, player) only shows when devices are found.
  - The sheet lists Chromecasts and DLNA TVs, with volume and Disconnect.
  - While casting, the player shows "Playing on …" with play/pause and seek, and the mini player's button drives the receiver.
- **Status:** DLNA checked on 2026-12-28 with the user's Samsung TV (UE43CU7020): 1080p60 and a 2-hour 1080p30 video, pause, resume, seek (also far into the long video), volume, the next video at the end, and Disconnect. Chromecast not tried (none on the network), including the joined file. The TV opens the relayed stream several times while starting and playing ("connection reset" in the `YouPipeCastProxy` log), which is normal.
- **Not castable through the relay:** live streams (there's no file to join). The YouPipe TV app plays them.

## Which route (`CastController.connect`)

When a device is chosen:

1. **The YouPipe TV app:**
   - Samsung: if the TV at the device's address has version 1.0.13 or later installed (`TvApp.available`); it's opened if needed.
   - Android TV: if the app is open on the TV (`TvApp.find`, matched to a Chromecast or DLNA device by address, `CastController.withTvApps`).
   - Fire TV: also when it's only installed; the TV opens it (`DialTv`, below).
2. **Otherwise the device's own way:** the Cast SDK for a Chromecast, DLNA for a smart TV, both through the relay. The same happens when the TV app can't be opened or doesn't answer (within 15 s; 6 s on an Android TV, where it's already open; 25 s for a Fire TV to open it).

The Cast sheet says "YouPipe TV" under a device that has the app. A TV that is neither a Chromecast nor a DLNA renderer, such as a Fire TV, is listed by its app alone; there's nothing to fall back to, so if the app is gone the phone disconnects.

## Playing in the YouPipe TV app (`lib/player/tv_app.dart`, 2026-12-28)

The TV app gets the video from YouTube itself, so nothing goes through the phone, and the phone is its remote. The other side is `link.js` (Samsung) and `link.dart` (Android TV) in YouPipe-TV; its `docs/link.md` describes the messages, which are the same for both.

- **On a Samsung TV** its own server (port 8001) does the rest, without pairing:
  - `GET /api/v2/applications/YouPipeTV1.YouPipe` says whether the app is installed and its version; `POST` opens it (on screen in about 2 s).
  - `ws://<tv>:8001/api/v2/channels/com.youpipe.tv.link` passes messages between everything that joins the channel.
- **On an Android TV** the app is the server, at the same path on a port it announces as `_youpipe-tv._tcp`, only while it's on screen. It can't be opened from the phone, except on a Fire TV.
- **On a Fire TV** its DIAL server opens the app (`lib/player/dial.dart`):
  - Found with SSDP (`urn:dial-multiscreen-org:service:dial:1`); the description's `Application-URL` header is where its apps are. `GET …/YouPipeTV` is 404 without the app, so other DIAL TVs (Samsung too) aren't listed by this. `POST` opens it.
  - The `Origin` header `package:com.youpipe.app` must be in the TV app's `whisperplay.xml`.
  - Then the phone looks for the app's announcement until it has the port.
- **Status:** the TV app reports its player every second, as long as it hears from a phone, which says hello every 5 s. Each play command carries a token that the TV sends back, so status messages about the video before are ignored; an unconfirmed command is sent again.
- **Chosen on the TV:** when the TV app plays another video, the phone's watch page follows it.
- **At the end** the phone picks the next video (queue or autoplay). If the phone is gone, the TV goes on by itself.
- **Lost:** after 25 s without a status message (the app was closed, the TV turned off) casting stops. The seconds are counted while the phone's app runs, so waking the phone doesn't end it. No relay means no wake lock.
- **The remote** (`TvRemoteSheet`): arrows, OK, Back and Home, from the player and the Cast sheet, only on this route.
- **Downloaded videos** are also streamed by the TV on this route.
- **Pitfall:** Node's built-in WebSocket client is refused by the TV ("can't find which Channel I'm in"); Dart's works (without compression), and so does a plain Python one.
- **Checked on the user's Samsung TV:** opening the app, starting at the phone's position, pause, resume, seek, the next video at the end, volume, the remote (Home, picking a video, the phone following), a live stream, Disconnect, closing the TV app, and the DLNA route when the TV app counts as too old. Not tried: a Chromecast.
- **Checked on a Fire TV Stick (AFTKM) on 2026-12-28:** opening the closed app (about 6 s), reconnecting with it in the background, playing from the phone's position, pause, the remote with the phone following, leaving the app on the TV, and Disconnect. Not yet with a Google TV.
