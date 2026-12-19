# SamStream for Apple devices

Use your AIOStreams library on iPhone, iPhone Duo, iPad and Mac. One SwiftUI project shares the Jellyfin client, library and playback controls across both targets. The apps connect to your chosen server directly. You can turn off your computers when watching on another device.

## Install

- **Mac** · [Download the signed and notarized universal app](https://github.com/Samin12/SamStream/releases/download/samstream-v1.0.3/SamStream-1.0.3-macOS.zip), unzip it, drag SamStream to Applications and open it. Requires macOS 15 or later on Apple silicon or Intel. A [SHA-256 checksum](https://github.com/Samin12/SamStream/releases/download/samstream-v1.0.3/SamStream-1.0.3-macOS.zip.sha256) is included in the release.
- **iPhone and iPad** · Requires iOS or iPadOS 18 or later. Invited testers can install through TestFlight. To build your own copy, follow the Xcode steps below.

Choose **Explore the demo** to try seven short films, three collections of episodes, two video qualities and timed English subtitles offline. To test MKV, choose **Discover → Earthbound → Versions → Matroska (MKV)** for H.264 with embedded English SRT and ASS subtitles, or **Earthrise** for HEVC Main 10 with AC-3 audio and styled ASS captions. All demo history and favorites are fictional. Exiting the demo clears them.

## Connect your library

1. Keep **Midnight Ignite · AIOStreams Stable** for that community instance, or select the pencil and enter the HTTPS address of your AIOStreams Jellyfin endpoint. The preset is a public server address. It contains no account or profile.
2. Choose **Quick Connect**. Leave the six-digit code on screen.
3. On a device signed in to the same server, open **Settings → Account → Quick Connect** and approve that code. From a signed-in SamStream device, open **You → Quick Connect**, enter the code and choose **Approve device**. Approve only a device you recognize.
4. After approval, choose the server profile or **Add profile** for your own list and progress on this device. To switch servers, return to the server profile and sign out under **You**. If a code expires, cancel and request a new one.

SamStream stores the signed-in session in the device Keychain. Use a server you trust. It receives searches and media requests from every viewer. The main profile also sends favorites and playback events to sync your library. Artwork, video and previews can come from hosts your server selects. There are no analytics, ads, bundled provider keys or third-party catalog subscriptions.

### Sign in once across Apple devices

TestFlight builds and Mac builds provisioned for iCloud Keychain support **Automatic sign-in**. The standalone Mac download remembers your sign-in on that Mac and uses Quick Connect for initial setup.

1. Use the same Apple Account and enable **Passwords & Keychain** in iCloud settings on the devices you want to connect.
2. On one signed-in device, open **You → Automatic sign-in** and choose **Turn on**. This saves a separate SamStream sign-in for that server and profile in iCloud Keychain.
3. Open SamStream on a new device. The app uses the saved sign-in to approve its own Quick Connect request. If Keychain is still syncing, leave the sign-in screen open or tap **Use iCloud sign-in** later.

Each device gets its own session. Existing logins take priority. Signing out on one device keeps it signed out until you choose a sign-in method. Turning off Automatic sign-in removes the shared Keychain item and leaves connected devices signed in. Quick Connect remains available on every build.

## Who’s watching?

Open **You → Switch profiles → Add profile**, choose a face, enter a name and select **Create profile**. On a Mac you can also press **Shift-Command-P**. With two or more viewers, SamStream asks who’s watching each time the app starts. Use **Manage profiles** to rename a profile, change its avatar or remove an extra viewer and their saved activity.

- **Server profile** keeps your existing favorites and watch progress in sync with your signed-in account.
- **On this device** gives each extra viewer separate favorites, Continue Watching, watched episodes and Up Next. SamStream stores these locally under the same server and account. Signing back in to that account on the same installation restores them. They do not travel with the iCloud sign-in.
- Each of the six available profiles remembers its own playback preferences and the last version that actually played for each title or episode. A version must still be available in a fresh listing. Opening the version picker alone saves nothing.

These profiles organize viewing on a shared device. Anyone with access to the app can switch between them. All viewers use the same authorized catalog and sources. A TestFlight invitation gives access to the app only. For separate accounts or cross-device access to an independent library, sign in on each device with the appropriate server account.

## Watch

- **Home** shows your recent titles and prioritizes US movie and TV rows when your profile supplies them. Use **Discover** to change catalogs and genres, or **Search** to find a title. Select a heart to save a favorite for the current viewer.
- **Play** looks for your preferred audio first, then full subtitles, the version you last played and native compatibility. If all versions explicitly list other audio languages, choose a version manually or refresh. A track with no language tag can only be identified if the source supplies more information. **Continue watching** resumes directly. For a specific quality, select **Versions** in the details or playback options. A failed automatic start tries alternative versions when available. A preview opens in the player for direct video, or in the external viewer for a web trailer.
- **Audio and subtitles** start in English when available, even when the file defaults to another language. Change either language under **You → Playback**, or pick a track for just the current video. Full subtitles take priority over signs-only tracks. A source without English audio or captions cannot supply them automatically. SamStream checks embedded tracks and the server’s text tracks and tries another track when one fails. If none works, try a different version. Silent or uncaptioned media may have no usable track.
- **Up next** starts the following episode after five seconds. Cancel the countdown or turn off **Autoplay next episode** under **You → Playback**.
- **iPhone Duo** keeps the current title and playback session across posture changes. In the half-open position the video and controls occupy separate panels.

<img src="Screenshots/Duo.png" width="650" alt="A captioned film on one half of iPhone Duo and playback controls on the other">

SamStream plays supported HLS and MP4 video in AVKit. MKV opens in the built-in VideoLAN decoder. Both use the same resume position, subtitle choices, progress updates and next-episode controls. On a Mac, press Space to pause or resume and use the arrow keys to skip 15 seconds. A stream that requires custom headers, an external download client or unsupported codecs may need another version. SamStream uses the media sources that your authorized profile provides. It does not run a transcoder or a local server.

## Build and test

Open [SamStream.xcodeproj](SamStream.xcodeproj) in Xcode 27.1 or later. Allow Xcode to resolve the pinned [VideoLAN VLCKit package](https://github.com/videolan/vlckit/tree/4.0.0-b1) on the first build. Select **SamStream-iOS** with an iPhone or iPad simulator, or **SamStream-macOS** with My Mac. Run the scheme and select **Explore the demo**. A device or distribution build requires your own developer team and a bundle identifier you control. The Mac debug build uses a separate sandbox.

Run these commands from the repository root on a Mac with Xcode selected.

```sh
swift test --package-path apple
xcodebuild -project apple/SamStream.xcodeproj -scheme SamStream-macOS -destination 'platform=macOS' test
xcodebuild -project apple/SamStream.xcodeproj -scheme SamStream-iOS -showdestinations
```

For iOS, select one of the listed simulators in Xcode and run **Product → Test**. The [host tests](IntegrationTests/HostTests.swift) run inside each app. The [MKV host tests](IntegrationTests/MatroskaHostTests.swift) check real video output, embedded captions, pause, seek, resume, completion and opening the picker without playing. Set `TEST_RUNNER_SAMSTREAM_TEST_HTTPS=1` before `xcodebuild test` to exercise the same sample over HTTPS from this fork. The [language tests](IntegrationTests/LanguagePlaybackTests.swift) use [generated multilingual test clips](Tools/make-language-samples.sh) with French defaults, English audio and full English captions. The test bundle keeps these fixtures out of the app. The [Swift tests](Tests/) cover the HTTP contract with fixtures, account state, playback, caption timing, progress and decoded video frames. Tests require no personal login. The Xcode project is checked in. After changing the file layout, regenerate it with XcodeGen from this directory using [project.yml](project.yml).

## Distribution builds

Archive the intended scheme with your own team. For the pinned release, run `python3 apple/Tools/prepare-vlckit.py "/path/to/SamStream.app"` on the embedded distribution copy before final code signing. This adds [the framework privacy manifest](Config/VLCKit/PrivacyInfo.xcprivacy) and normalizes VideoLAN build paths. Sign the nested framework first, then the app with its original entitlements. For a direct Mac distribution, use Developer ID, hardened runtime, a secure timestamp, notarization and stapling. TestFlight builds are signed and exported separately.

For cross-device sign-in, use the same application identifier and default Keychain access group across your targets. A provisioned Developer ID build needs its matching application identifier entitlement and a valid embedded profile. Keep signing materials outside the repository. The app hides Automatic sign-in in unprovisioned Mac builds.

## Source and credits

SamStream is an independent fork of [AIOStreams](https://github.com/Viren070/AIOStreams) by Viren070 and contributors, distributed under the [GNU AGPL v3](../LICENSE). The client follows the [web Jellyfin implementation](../packages/web/src/lib/jellyfin/). See [upstream updates](UPSTREAM.md) to check and integrate new changes. Native app updates require a new build.

The offline films use public-domain NASA visualizations with original edits, music and descriptive captions. See [sample credits and sources](DemoResources/NOTICE.md). NASA does not sponsor or endorse SamStream.

The apps dynamically link [VLCKit](https://github.com/videolan/vlckit/tree/4.0.0-b1) under the [GNU LGPL 2.1 or later](ThirdParty/VLCKit-LGPL-2.1.txt). See [notices and rebuild instructions](ThirdParty/VLCKit-Notice.txt) for source revisions, packaging changes and how to relink against a modified library.
