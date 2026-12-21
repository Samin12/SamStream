# SamStream for LG webOS

[**Download SamStream 1.0.2 for LG**](https://github.com/Samin12/SamStream/releases/download/samstream-webos-v1.0.2/SamStream-1.0.2-webOS.ipk) · [SHA-256](https://github.com/Samin12/SamStream/releases/download/samstream-webos-v1.0.2/SamStream-1.0.2-webOS.ipk.sha256) · [Apple apps](../apple/README.md)

For LG TVs running **webOS 23 or newer**. SamStream uses the TV’s browser and media decoder. It connects directly to an HTTPS AIOStreams Jellyfin endpoint, so the computer can be off while you watch. It installs as a separate app and leaves any existing AIOStreams or Jellyfin installation in place.

<p align="center">
  <img src="Screenshots/Home.png" width="49%" alt="SamStream home with Earthbound and a sample movie shelf">
  <img src="Screenshots/Profiles.png" width="49%" alt="The SamStream profile picker with two example viewers">
</p>

These previews use a fictional test library. The download includes one offline short in two formats. Your signed-in server supplies the library.

## Install on the TV

This download uses LG Developer Mode. It is a sideloaded app and has no LG Content Store listing.

1. On the TV, install **Developer Mode** from LG’s app store. Sign in with an LG Developer account, turn on **Dev Mode Status** and let the TV restart. If you already have an active session, keep it. [LG’s official setup guide](https://webostv.developer.lge.com/develop/getting-started/developer-mode-app) covers pairing and session renewal.
2. On a computer on the same network, download the **.ipk** above and [webOS Dev Manager](https://github.com/webosbrew/dev-manager-desktop/releases/latest). Leave the IPK intact.
3. For a new connection, reopen Developer Mode on the TV and enable **Key Server**. In Dev Manager add the TV using its IP address and the passphrase shown on the TV. Enter that passphrase only in Dev Manager. If this TV is already paired, select it.
4. Open **Apps** in Dev Manager, choose **Install**, and select the downloaded IPK. Launch **SamStream** from the TV’s home screen. You can close Dev Manager.
5. Choose **Try a sample** to test a captioned video before signing in. Use **Try MP4** or **Try MKV** to compare formats. Press Back on the remote to return.

Keep the Developer Mode session active. Open the TV’s Developer Mode app and use **Extend** before the remaining time reaches zero. LG can remove developer apps and their local data when Developer Mode expires or is turned off. To update, install a newer SamStream IPK over the existing app using the same steps. Avoid uninstalling first if you want to keep local profiles.

## Sign in once on this TV

- **Edit server** lets you change the preset. Use the same HTTPS endpoint as your signed-in device, including its Jellyfin path. Keep account details and tokens out of the address.
- Choose **Quick Connect**. Keep the code on screen. In SamStream on a signed-in Apple device choose **You → Quick Connect**, or in AIOStreams on the web use **Settings → Account → Quick Connect**. Confirm the requesting app and TV before approving the six digits.
- The TV keeps its session in this app’s local webOS storage. It cannot read iCloud Keychain or another TV app’s session. Use the main profile’s **Settings → Account → Sign out** before giving away the TV. A connection issue offers a retry without forgetting a valid session.

## Watch together

Choose **Add profile** on the profile screen. Use the avatar on the left rail to switch or manage up to six profiles per account, including the main one. The main profile uses server favorites and playback history. Extra viewers share the catalog and keep separate favorites, playback progress, version choices and preferences on this TV. Everyone with the remote can switch profiles. For separate access control, use separate server accounts.

Select **Edit** beside **Continue watching** or **Next up** to remove a movie or a whole show. You can also hold **OK** on a card to open its menu. **Undo** restores it. This keeps your saved position, watched episodes and favorites. Removals are local to the viewer on this TV. Playing the title again brings it back.

Press **Play** to choose a version automatically. Choose **Versions** on the details page to inspect the list first. The default preferences favor English dialogue and full English subtitles. When the server identifies only other audio languages, the picker lets you decide. The player can also read supported embedded subtitles and English text tracks supplied by the server. Use the playback controls to switch tracks or select another version.

Under **Settings → Subtitles**, keep English first and choose **Always**. Enable **Find missing English subtitles** for an optional [OpenSubtitles via Stremio](https://opensubtitles-v3.strem.io/manifest.json) search if the usual tracks are missing, partial or unreadable. This is off by default for each viewer on this TV. Stremio receives your IP address, the movie or series IMDb ID and, for shows, the season and episode numbers. The request excludes your account credentials, filenames and video URL. The offline demo never uses this service. Some titles have no matching English track.

An MKV is a container. Video, audio and subtitle support varies by TV, codec and source. Some TV models expose only the default audio track. A missing English dub or caption track cannot be created by this app. If a version fails, try another version with a supported codec. The sample uses H.264 and AAC.

## Build and test

Use Node 24, the repository’s pnpm version, macOS `sips` or ImageMagick 7, and a local installation of Chrome. Run from the repository root.

```sh
pnpm install --frozen-lockfile --ignore-scripts --filter @aiostreams/web --filter @aiostreams/ui --filter @aiostreams/smart-tv
packages/web/node_modules/.bin/tsc -p packages/core --emitDeclarationOnly --noCheck
pnpm -F @aiostreams/web typecheck
pnpm -F @aiostreams/web build:samstream-webos
node lg/package.mjs
node lg/verify.mjs
```

The declaration step prepares types for the web client without building or running a server. The package step uses the workspace LG CLI in an isolated home. It writes `lg/out/SamStream-1.0.2-webOS.ipk` and a matching checksum. The separate `samstream-webos` build mode includes the TV shell, local viewer adapter, SamStream branding and a keyless companion service. The normal web build keeps its upstream entry point. After editing TV text run `pnpm -F @aiostreams/web i18n:samstream-webos` before building.

```sh
npm --prefix "$PWD/lg/tests" install --ignore-scripts --no-audit --no-fund --no-save --package-lock=false --no-workspaces playwright-core@1.57.0
node --experimental-strip-types --test lg/tests/*.test.mjs
```

Set `CHROME_BIN` to a Chromium executable if Chrome is unavailable. The app tests extract the built IPK, simulate LG remote keys and a fictional server, block outside requests, and exercise real media decoding in Chromium. The audio selection tests enable the browser’s AudioVideoTracks API. The service tests use an in-memory Luna transport. These checks cannot establish codec support on a particular physical TV. On hardware, try both packaged sample formats and check captions, audio, pause and Back before signing in.

For [webOS 23 engine compatibility](https://webostv.developer.lge.com/develop/specifications/web-api-and-web-engine), repeat the app suite with `CHROME_BIN` set to Chromium 94. If that browser lacks H.264 support, set `SAMSTREAM_QA_VP9=1` and run `node --test lg/tests/app.test.mjs`. This requires FFmpeg with libvpx and libopus. The test server generates VP9 and Opus versions of the same fixtures. The offline test then checks the unsupported-codec recovery path. Always run the default suite separately with H.264 support.

## Source and credits

SamStream is an independent fork of [AIOStreams by Viren070 and contributors](https://github.com/Viren070/AIOStreams) under the [GNU AGPL v3](../LICENSE). The [web client](../packages/web/), [LG integration](../packages/web/src/samstream/), [TV host](../packages/smart-tv/) and [packaging code](package.mjs) are included in this repository. See [how to review upstream changes](../apple/UPSTREAM.md). The IPK includes the license, source information and [sample credits](../apple/DemoResources/NOTICE.md).

*Earthbound* includes public-domain visualization by NASA’s Scientific Visualization Studio and Ernie Wright, with an original edit, score and English captions. NASA does not sponsor or endorse SamStream. Use only media you are authorized to access.
