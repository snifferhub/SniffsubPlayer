# Development and Maintenance

[Back to the project overview](../README.md)

This guide covers the repository layout, local builds, release workflows, and migration status. Read [AGENTS.md](../AGENTS.md) before making changes.

## Project Structure and Migration

Android and iOS share the root workspace. The Android host lives in `app`, and the iOS host and Xcode project live in `iosApp`. The former Android worktree has been removed.

| Directory | Responsibilities |
| --- | --- |
| `shared/src/commonMain` | Browser state, native history snapshots, tab sessions, media candidate parsing, subtitle parsing and timing, preference and bookmark updates, ad-blocking state, and the cookie service interface |
| `shared/src/androidMain` | Android CookieManager and platform implementations for URLs, clocks, and identifiers |
| `shared/src/iosMain` | WKHTTPCookieStore, NSUserDefaults persistence and legacy Swift data migration, and platform implementations for URLs, clocks, and identifiers |
| `composeApp/src/commonMain` | Reusable Compose screens for browsing, settings, bookmarks, and ad blocking, plus the media detection script and user-agent options |
| `composeApp/src/androidMain` | Android WebView integration, lifecycle, and content-filtering interfaces |
| `composeApp/src/iosMain` | WKWebView integration, native UIViewController container, and the bridge between shared state and SwiftUI |
| `app` | Android launch and navigation, Media3 playback, preference persistence, ad filtering, subtitle downloads, and app updates |
| `iosApp` | Xcode project, SwiftUI screens and navigation, AVPlayer playback and subtitle search, and native ad-rule processing |

Each Kotlin source set groups files by feature directly under its `kotlin` directory. Examples include `shared/src/commonMain/kotlin/browser`, `composeApp/src/iosMain/kotlin/browser`, and `app/src/main/kotlin/player`. The existing `com.sniffsub.sniff_sub_player` package declarations, Android application ID, namespace, and fully qualified class names are preserved. Kotlin tests follow the same directory layout.

Browser history mirrors the actual native back and forward lists. Each iOS tab owns its session and native view for the lifetime of the process. Android uses one session and one WebView and restores the current page URL. Android tabs remain planned.

On iOS, the controller tracks the last applied user agent and uses an empty value for the platform default. It ignores the empty-string versus `nil` distinction in the WKWebView getter when deciding whether to reload. Each tab uses one subscription to apply WebView state. Title, progress, and history updates leave the user agent alone. After the web content process exits, the browser attempts at most one automatic recovery per user-initiated navigation. Further failures require a manual reload. Debug builds log counts for view creation, navigation starts, user-agent reloads, and process recovery under `SniffSubPlayer WebKit`. The logs omit URLs and user-agent strings.

The selected tab determines which WKWebView is visible and can receive touches. Scene activity governs navigation sampling and media detection. UIKit handles event delivery when the scene changes state. Four Auto Layout edge constraints keep the web view fitted to its SwiftUI host during rotation, split view, and window resizing.

On iOS, SwiftUI presents the browser, settings, bookmarks, ad subscriptions, and media results using native controls. The browser has a top toolbar with an address field and a row for open tabs when needed. Settings opens as a sheet. The toolbar uses Liquid Glass where available. The browser uses system colors, and the user-selected accent applies to the player's progress bar. Android uses Compose for its interface.

Shared Kotlin owns browser state, tab sessions, media candidates, subtitle parsing and timing, and updates to the user agent, player accent, and bookmarks. `IosBrowserHost` forwards state to SwiftUI and retains the WKWebViews so navigation between screens preserves browser sessions.

On first access, iOS imports legacy `SniffSubPlayer.userAgent`, `SniffSubPlayer.playerAccentColor`, and `SniffSubPlayer.bookmarks` values into Kotlin-managed preferences. Bookmark identifiers and creation times carry over. If decoding fails, the app reports the error and retains the original data. The accent color also syncs to the legacy key used by the native player.

The legacy Swift `BrowserStore` and duplicate media and bookmark models have been removed. Playback controls and subtitle search still have platform-specific implementations. Android's rule engine and iOS's `AdBlockManager` independently download, cache, convert, and apply ad rules. iOS uses `SafariConverterLib` for conversion and WebKit for compilation and application. Both platforms implement the shared cookie service. Player requests still need to adopt it, and the app has no cross-device cookie sync.

Once the migration is verified, the initial branch layout is intended to contain only `main`, with `dev` deferred until needed. The old Android worktree was removed after its source was checked against the GitHub `Android` branch. That cleanup did not verify migration behavior or change the release workflow.

## Building iOS Locally

Install Xcode and a JDK that Xcode's build environment can find. The original local build used JDK 22. The first build requires network access for Gradle, Kotlin/Native, Compose, and Swift Package dependencies.

1. Open `iosApp/SniffSubPlayer.xcodeproj` in Xcode.
2. To install on your device, choose a team in Signing & Capabilities.
3. Build the app. The Xcode build phase runs `:composeApp:embedAndSignAppleFrameworkForXcode` from the repository root to generate the `ComposeApp` framework and copy shared resources.

The iOS deployment target is 16.0. Runtime compatibility at that minimum still needs verification. Follow the maintainer's requested procedure for installing and launching on a device.

## Android and iOS CI and Releases

Open the repository root in Android Studio and select the `app` module. It requires Android SDK 36. Preserve the existing application ID, preference keys, and release signing configuration. Run all Android compilation and packaging on GitHub CI.

The `Build and Publish Android and iOS` workflow in `.github/workflows/android-build.yml` runs on pushes to `main` and can be dispatched manually from `main`. It resolves a shared version, build number, and release notes before building the signed Android APK and unsigned iOS arm64 device IPA in parallel. Publication requires both builds to succeed. Push-triggered runs use a concurrency group with cancellation of active runs disabled. The workflow does not run tests.

Build artifacts are retained for seven days. The repository-scoped GitHub App publishes `SniffSubPlayer-Android.apk`, `SniffSubPlayer-iOS-unsigned.ipa`, `altstore-source.json`, and `SHA256SUMS.txt` together in the public `snifferhub/SniffSubPlayer-Releases` repository. The workflow uploads the files to a draft, then publishes and marks it as Latest. A build or source-generation failure prevents publication. The source repository keeps the corresponding tags for release-note ranges.

Public releases use semantic versions starting at `1.0.0` and increment the patch version automatically. The release tag is `v<version>`. Release titles and in-app version labels display the semantic version. To raise the major or minor version, update the `releaseVersion` floor in `app/build.gradle.kts`. CI passes the resolved version to both builds.

The internal build number is the greater of the workflow run number and the previous maximum plus one. Tags of the form `android-v<version>-build.<build>` reserve build numbers and prevent reuse after a release is deleted. Android uses `10000 + build` as its `versionCode`. iOS uses the shared build number as `CFBundleVersion`. A hidden HTML comment stores the build number in public release notes. Current Android builds read both tag formats and compare internal build numbers for updates. The app UI and signing-tool source strip the comment from visible notes. Older Android builds require a manual download for the first upgrade to semantic release tags. The preserved signing identity, application ID, and higher version code support upgrading the existing installation.

`.github/scripts/release_notes.py` resolves versions and release ranges. `.github/cliff.toml` configures the release notes and installation instructions.

Both platforms use `.github/actions/gradle-setup/action.yml` to initialize JDK 21 and Gradle. `gradle/actions/setup-gradle` manages the cache. The iOS job uses `macos-26` and selects Xcode 26.6 explicitly. It builds the `iphoneos` target with `xcodebuild`, packages `Payload/SniffSubPlayer.app`, and verifies the device platform, arm64 architecture, version, and shared media detection resource. The workflow produces an unsigned IPA for users to sign in their own sideloading tool. A simulator build cannot be used for sideloading.

The source repository uses the following Actions configuration.

| Type | Name |
| --- | --- |
| Secrets | `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` |
| Secret | `ANDROID_UPDATES_APP_PRIVATE_KEY` |
| Variable | `ANDROID_UPDATES_APP_CLIENT_ID` |

Install the GitHub App on the public release repository with Contents write permission. After building, stop the Gradle daemons and remove temporary signing files. The Kotlin compiler runs in the Gradle process to avoid leaving a separate daemon.

### iOS Signing-Tool Source

Add the following source URL in SideStore, AltStore Classic, Feather, or another tool that supports the [AltStore JSON format](https://faq.altstore.io/developers/make-a-source).

```text
https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest/download/altstore-source.json
```

Users sign the downloaded IPA with their own Apple account or certificate. The standard release workflow publishes the IPA unsigned and requires no iOS signing secret.

`.github/scripts/altstore_source.py` reads the bundle ID, semantic version, build number, minimum OS version, and privacy declarations from the IPA. It validates release metadata and records the real file size and generated release notes. The source contains `version` and `buildVersion` and points to the asset for the matching `v<version>` tag. The host currently has no custom entitlements. If entitlements are added, update the script's permission list. App extensions require additional permission handling before the script will accept them.

The source lists the current release. Its IPA URL pins the release tag, and its icon URL pins the app icon to the source commit. Publication uploads the source and both packages to the same draft release and verifies the checksums before making the release public. The fixed source URL then resolves to the new release without a separate source commit or Pages deployment. Manual releases must include the source file alongside both packages and the shared checksums.

Update detection, notifications, signing expiration, and renewal follow the user's signing tool and account.

### Independent Signing CI and Ad Hoc OTA Releases

Ad Hoc builds are published separately in `snifferhub/SniffsubPlayer`. The main dual-platform workflow continues to publish the unsigned iOS IPA, Android APK, and AltStore source to `SniffSubPlayer-Releases`.

`.github/workflows/ios-ota-sign.yml` defines the `Sign and Publish iOS OTA` workflow. It downloads the published unsigned IPA, checks the SHA-256 checksum and version, signs on a macOS runner, publishes to the source repository, and calls the Pages workflow to deploy the installation page. It uses the published binary and runs independently of Gradle and Xcode builds. It runs after a successful release workflow and can also be dispatched from `main`. Set `source_tag` to an existing release such as `v1.0.4`, or leave it empty to use the latest public release.

Configure the following in the source repository under Settings → Secrets and variables → Actions.

| Type | Name | Value |
| --- | --- | --- |
| Secret | `IOS_CERT_P12_BASE64` | Base64-encoded P12 certificate |
| Secret | `IOS_CERT_PASSWORD` | P12 password |
| Secret | `IOS_PROVISIONING_PROFILE_BASE64` | Base64-encoded Ad Hoc provisioning profile |
| Variable | `IOS_BUNDLE_ID` | Bundle ID allowed by the profile. Leave empty to keep the project's ID. |
| Variable | `IOS_OTA_BASE_URL` | Optional custom URL for the Pages installation site |

Store signing materials and Base64 values in Actions secrets. Pass them to `gh secret set` through standard input to keep the values out of workflow files, command arguments, and local configuration. The signing step injects the secrets and runs `iosApp/scripts/ci_sign_ota.py`, which restores the files in a restricted temporary directory and calls the signing script. Cleanup removes the temporary files and keychain, with an `always()` step as a fallback. Keep signing inputs out of uploaded artifacts. The Pages job receives no signing secrets.

The workflow publishes with the source repository's `GITHUB_TOKEN`. It invokes `.github/workflows/ios-ota-pages.yml` explicitly through `workflow_call` because releases created with that token do not trigger another workflow through the `release` event.

If a public OTA release already exists for the version, the workflow still verifies signing. It checks the published signing identity, validity period, and attachment digests, keeps the existing files, and deploys the current installation page. A draft release, mismatched identity, expired signature, or incomplete set of attachments stops the workflow. A new release requires an existing source tag and a higher build number. To replace an expired release, publish a new version.

The signed IPA embeds its provisioning profile and public certificate. Anyone who downloads the IPA can inspect the registered device UDIDs in the profile. The private key remains outside the IPA. Use a controlled HTTPS distribution service if the device list must stay private.

To sign locally, run the same signing script.

```sh
python3 iosApp/scripts/prepare_ota.py \
  --certificate "/path/outside/repo/certificate.p12" \
  --profile "/path/outside/repo/profile.mobileprovision" \
  --output "/private/tmp/sniffsub-ota-v1.0.4"
```

The script prompts for the password by default. You can also provide `IOS_CERTIFICATE_PASSWORD` in the local environment. Keep the value out of command files and version control. By default, the script downloads the latest public unsigned IPA. Use `--source-tag v1.0.4` to pin a release or `--ipa /absolute/path/to/unsigned.ipa` to use a local package. When using a local IPA, verify that it matches the source and version of the release tag.

Use an unexpired Ad Hoc profile that includes the target devices and authorizes the bundle ID. By default, signing keeps `com.snifferhub.SniffSubPlayer`. If the profile specifies a different ID, explicitly pass it with `--bundle-id` to sign for that identity. Installations signed with a different bundle ID or team cannot overwrite the old installation or inherit its data. Use the same identity and increasing build numbers for subsequent updates, and register each iPhone or iPad individually.

Set the output directory to a path outside the repository that does not exist. The script writes the signed IPA, `ota.json`, `SHA256SUMS.txt`, release notes, and a previewable `site/` there. It writes local files by default. `--publish` creates a draft in the source repository, uploads the three permitted attachments, and publishes the release. Follow the repository's authorization rules before using it. The script uses an existing `v<version>` source tag and a version-only release title. It rejects public release overwrites, decreasing build numbers, and changes to the OTA signing identity. `--reuse-existing-release` enables the CI path that verifies and preserves an existing release. Inspect any draft left by a failed publication before retrying.

For the first deployment, the Pages workflow and generation script must be on `main`. In the source repository's Settings → Pages, set the source to GitHub Actions and allow version tags to deploy to the `github-pages` environment. The Pages job downloads public metadata and generates the HTTPS installation page and a plist pinned to the matching IPA. If an older tag predates the workflow, obtain authorization and dispatch Pages from `main`.

For an OTA infrastructure update that does not require a public dual-platform build, include `[skip ci]` in the commit message to skip the push-triggered build, then dispatch `ios-ota-sign.yml` separately if needed. To redeploy only the installation page, use `ios-ota-pages.yml`. The marker applies to push and pull-request events, and manual workflow dispatch remains available.

After the first deployment, open `https://snifferhub.github.io/SniffsubPlayer/` in Safari on the device, select the install or update button, and confirm the system prompt. Use the same page for later upgrades. Each installation requires confirmation and a registered device. The manifest and IPA stay pinned to the same release tag. Pass the actual Pages URL with `--site-url` when using a custom domain.

Verify on the target device that it accepts the certificate and can install or upgrade the app. Local signature verification alone cannot establish either outcome.

## Build and Verification Records

Keep existing tests and follow the maintainer's requested procedure for running them. Do not add tests. Android builds run in GitHub CI. iOS builds can run locally or in CI. CI dispatch, Git commits, and pushes require separate authorization.

The Android CI build runs the following command with signing environment variables and the resolved version and build number.

```sh
./gradlew :app:assembleRelease -PreleaseBuildNumber="$RELEASE_BUILD_NUMBER" -PreleaseVersion="$APP_VERSION" \
  -Pkotlin.compiler.execution.strategy=in-process --no-daemon
```

To compile an unsigned iOS device Release build locally, use the following command. The release workflow handles IPA packaging.

```sh
xcodebuild build -project iosApp/SniffSubPlayer.xcodeproj \
  -scheme SniffSubPlayer -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /private/tmp/SniffSubPlayer-iOS-release \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=
```

To compile the iOS Simulator target on Apple Silicon, use the following command.

```sh
xcodebuild -project iosApp/SniffSubPlayer.xcodeproj \
  -scheme SniffSubPlayer \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /private/tmp/SniffSubPlayerKmpDerivedData \
  build CODE_SIGNING_ALLOWED=NO ARCHS=arm64
```

The project pins Kotlin 2.2.21, Compose Multiplatform 1.9.3, AGP 8.11.1, and Gradle 8.14.3. Earlier builds also recorded Xcode 27.1. Verify compatibility against the toolchain you actually build with. WebView gestures, media across tabs, cookies, and device playback require runtime verification.

**November 13, 2026.** To address an iPad black-screen report, the browser separated tab visibility from scene activity and adopted Auto Layout for WebView sizing. The unsigned arm64 device Debug build passed with Xcode 27.2 and the iOS 27.2 SDK. The build still warned that iPad apps that support multitasking should support all orientations. The reported behavior had yet to be reproduced or checked on an iPad.

The same day, 89 Kotlin source files dropped the common three-level package prefix from their directory paths. File hashes verified that the moved contents matched. The existing JavaScript verification script was updated to use the new paths. The `shared` and `composeApp` iOS arm64 compilations and the Swift host build passed. Android compilation and tests were outside that verification.

**October 26, 2026.** Following shared settings and bookmark UI work, iOS preference migration, and cleanup of duplicate Swift models, the local iOS arm64 Simulator build passed. The build included the Kotlin/Native framework, Swift host, and linking. It bundled the shared media detection script. Android CI compilation, device behavior, data migration, and settings interactions were still pending. Xcode reported an older CoreSimulator service, and the linker warned that an ICU data object built for 17.2 was newer than the iOS 16 target. The deployment target stayed at iOS 16, with runtime compatibility still to be verified.

## Native Playback

Android uses Media3 and iOS uses AVPlayer. The iOS player renders video in a custom `AVPlayerLayer`, sets the playback audio session category, and manages landscape orientation on entry and exit. It provides a native subtitle overlay with timing and font-size controls. Playback controls hide automatically and reappear on a tap.

The iOS seek bar uses a thin track with the selected accent on the played portion. It grows thicker while dragging and has a 44-point touch target and VoiceOver support. The player supports tap-to-seek, horizontal dragging, 15-second jumps on double-taps to either side, and vertical gestures for brightness on the left and volume on the right. Both platforms use 15-second steps for their fast-forward and rewind buttons and double-tap gestures.

The iOS speed menu offers 0.5×, 0.75×, 1×, 1.25×, 1.5×, 1.75×, and 2×. A long press temporarily plays at 2× and restores the selected speed on release. Seeking uses the AVPlayerItem's seekable ranges, suspends progress updates while dragging, and restores the previous playback intent when the gesture ends. Dragging is unavailable for live streams with no seekable range.

The media detection script observes `video`, `source`, and `a` elements along with `fetch`, `XMLHttpRequest`, and `performance`. It classifies candidates as HLS, MP4, DASH, Segment, Blob, or Other. Playback support depends on the resource.

## Planned Work

- Redesign the app icon and update the README image.
- Add Android browser tabs with separate histories and state per tab.
- Wire the shared cookie service into player requests and verify cross-origin media, redirects, and subresources.
- Move subtitle search, common player state, and ad-rule updates into shared code while retaining native playback and rule compilation.
- Add a local `127.0.0.1` proxy for rewriting M3U8 playlists and segment URLs.
- Port the subtitle style presets from the original userscript.
