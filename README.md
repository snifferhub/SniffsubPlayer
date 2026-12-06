<p align="center">
  <img src="docs/readme-icon.png" width="112" height="112" alt="SniffSubPlayer app icon">
</p>

<h1 align="center">SniffSubPlayer</h1>

<p align="center">
  <strong>Find web videos. Bring your own subtitles.</strong><br>
  An Android / iOS player with a built-in browser, media detection, and external subtitles.
</p>

<p align="center">
  <a href="https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest"><img src="https://img.shields.io/github/v/release/snifferhub/SniffSubPlayer-Releases?label=release" alt="Latest release"></a>
  <a href="https://github.com/snifferhub/SniffsubPlayer/actions/workflows/android-build.yml"><img src="https://github.com/snifferhub/SniffsubPlayer/actions/workflows/android-build.yml/badge.svg?branch=main" alt="Android and iOS build status"></a>
  <a href="#android"><img src="https://img.shields.io/badge/Android-9%2B-3DDC84?logo=android" alt="Android 9 or later"></a>
  <a href="#ios"><img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-16%2B-555555?logo=apple" alt="iOS and iPadOS 16 or later"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="GPL-3.0-only license"></a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">Simplified Chinese</a>
</p>

<p align="center">
  <a href="https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest"><strong>Download for Android / iOS</strong></a>
  &nbsp; · &nbsp;
  <a href="#getting-started">Getting started</a>
  &nbsp; · &nbsp;
  <a href="docs/DEVELOPMENT.md">Development guide</a>
</p>

---

Open a video page in the built-in browser, scan for media resources, and play a selected resource in the native player. Import SRT or VTT subtitle files or search online and apply a result to the current video.

| Browse | Find media | Add subtitles |
| :--- | :--- | :--- |
| Open sites, bookmark pages, and manage ad blocking. | Scan for media candidates and select a resource such as `.m3u8` or `.mp4` to play. | Import a file or search online. iOS also offers subtitle timing and font size controls. |

> **Current status:** Each release is configured to provide an Android APK and an unsigned iOS IPA for signing with a sideloading tool. Migration to Kotlin Multiplatform and Compose Multiplatform is ongoing; feature availability and runtime verification differ between platforms.

## Getting started

1. **Open a video page.** Enter a URL in the app, then start playback on the page so it loads its media resources.
2. **Scan for media.** On Android, tap the round media detection button at the bottom right. On iOS, tap the video detection button in the browser toolbar.
3. **Choose a resource.** Try an `.m3u8` or `.mp4` candidate first to open it in the native player.
4. **Add subtitles.** Open the player's subtitle controls to import a file or choose **Online subtitles**. If the app recognizes a video ID, it searches automatically.

If the search returns no results, follow the **Subtitlecat** link. Download a subtitle file there, then use **Import file** in the player's subtitle controls.

## Installation

### Android

Open the **[latest release](https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest)** and download `SniffSubPlayer-Android.apk` from Assets, then install it.

- **Requirements:** Android 9 (API 28) or later, ARM64.
- **Checksums:** Each release includes `SHA256SUMS.txt`.
- **Release notes:** Each release lists the changes included in that version.

### iOS

Requires iOS / iPadOS 16 or later. Use your own signing tool to install the unsigned IPA. Apps signed with a free Apple account need periodic refreshing.

#### Add the source in your signing tool

In SideStore, AltStore Classic, Feather, or another tool that supports AltStore sources, open Sources, add the address below, and install SniffSubPlayer from the source using your own account or certificate:

```text
https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest/download/altstore-source.json
```

Each release updates this address to the latest IPA and release notes. Refresh the source in your signing tool to check for updates, then sign and install the new version there. Automatic checks and notifications follow the tool's refresh schedule.

The source becomes available after the first release containing `altstore-source.json` is published. You can also **[download the IPA manually](https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest)**: choose `SniffSubPlayer-iOS-unsigned.ipa` from Assets, then import it into your signing tool. The IPA has no developer signature and cannot be installed directly. `SHA256SUMS.txt` contains checksums for the packages and source files.

You can also open `iosApp/SniffSubPlayer.xcodeproj`, select your own signing team, and build from source. See **[Building iOS locally](docs/DEVELOPMENT.md#building-ios-locally)** for dependencies and build instructions.

## Features

| Feature | Usage and current scope |
| :--- | :--- |
| Web browsing | Android WebView supports a single page and custom user agents. iOS WKWebView supports tabs. |
| Media detection | Finds candidates including HLS, MP4, DASH, segments, and Blob URLs. Detection does not guarantee that the player can play a resource. |
| Native playback | Media3 on Android and AVPlayer on iOS, with playback controls that hide automatically. |
| External subtitles | Import SRT / VTT files or search online. iOS also supports subtitle timing and font size adjustments. |
| Bookmarks | Bookmark the current page from the browser menu; open or remove bookmarks in Settings → Bookmarks. |
| Ad blocking | Enable built-in rules or add custom subscriptions in Settings → Ad blocking. iOS includes EasyList and EasyList China. |

## Known limitations

- **Blob URLs and segments are not complete videos.** A `blob:` URL cannot be passed directly to the native player. Look for the underlying `.m3u8`, `.mp4`, or another complete media resource.
- **Some sites may not play.** Player requests do not yet use the browser Cookie service, and there is no local media proxy. Complex hotlink protection, cross-origin requests, and redirects still need work.
- **Android tabs are not implemented yet.** Android currently uses a single session and WebView. iOS tabs are not restored across app processes.
- **Online subtitles depend on third-party services.** Subtitlecat opens as a website; downloaded subtitle files must be imported manually.
- **Migration is ongoing.** Compatibility with iOS 16.0 and migration of existing user data still need device verification. See the [build and verification records](docs/DEVELOPMENT.md#build-and-verification-records).

## Contributing

Both platforms live in this repository: `shared` owns shared business logic and platform services, `composeApp` owns shared UI, and `app` / `iosApp` host Android and iOS respectively.

The **[development and maintenance guide](docs/DEVELOPMENT.md)** covers the project structure, migration boundaries, build commands, signing and release configuration, and planned work. Read the **[repository rules](AGENTS.md)** before making changes. Android compilation runs only in GitHub CI. iOS can be built locally or in CI. Tests and device verification follow the maintainer's requested procedure.

## Acknowledgments and license

Thanks to **Shiguang Alex** on Linux.do.

iOS ad-blocking rule conversion uses [AdguardTeam/SafariConverterLib](https://github.com/AdguardTeam/SafariConverterLib). See its [upstream license](https://github.com/AdguardTeam/SafariConverterLib/blob/master/LICENSE).

This project is licensed under the [GNU General Public License v3.0](LICENSE) (`GPL-3.0-only`). Third-party dependencies retain their own licenses.
