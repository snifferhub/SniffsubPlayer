<p align="center">
  <img src="docs/readme-icon.png" width="112" height="112" alt="SniffSubPlayer 应用图标">
</p>

<h1 align="center">SniffSubPlayer</h1>

<p align="center">
  <strong>发现网页视频，配上你的字幕。</strong><br>
  集内置浏览器、媒体嗅探与外挂字幕于一体的 Android / iOS 播放器。
</p>

<p align="center">
  <a href="https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest"><img src="https://img.shields.io/github/v/release/snifferhub/SniffSubPlayer-Releases?label=release" alt="最新发布版本"></a>
  <a href="https://github.com/snifferhub/SniffsubPlayer/actions/workflows/android-build.yml"><img src="https://github.com/snifferhub/SniffsubPlayer/actions/workflows/android-build.yml/badge.svg?branch=main" alt="Android 和 iOS 构建状态"></a>
  <a href="#android"><img src="https://img.shields.io/badge/Android-9%2B-3DDC84?logo=android" alt="Android 9 及以上"></a>
  <a href="#ios"><img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-16%2B-555555?logo=apple" alt="iOS 和 iPadOS 16 及以上"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="GPL-3.0-only 许可证"></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <a href="https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest"><strong>下载 Android / iOS</strong></a>
  &nbsp; · &nbsp;
  <a href="#开始使用">使用指南</a>
  &nbsp; · &nbsp;
  <a href="docs/DEVELOPMENT.md">开发文档（英文）</a>
</p>

---

在内置浏览器中打开视频网页，扫描媒体资源，再交给原生播放器播放。你可以导入 SRT 或 VTT 字幕文件，或在线搜索字幕并应用到当前视频。

| 浏览网页 | 发现媒体 | 配上字幕 |
| :--- | :--- | :--- |
| 打开站点、收藏页面和管理广告屏蔽。 | 扫描网页中的媒体候选，选择 `.m3u8` 或 `.mp4` 等资源播放。 | 导入本地文件或在线搜索。iOS 还可调整字幕偏移与字号。 |

> **当前阶段：** 发布流程配置为同一版本提供 Android APK 和供侧载工具签名的 iOS IPA。项目正在迁移到 Kotlin Multiplatform 与 Compose Multiplatform，双端功能及运行验证进度尚未完全对齐。

## 开始使用

1. **打开视频网页。** 在应用内输入网址，并在网页中开始播放，让页面加载媒体资源。
2. **扫描媒体候选。** Android 点击右下角的圆形嗅探按钮，iOS 点击浏览器工具栏里的「查找网页视频」按钮。
3. **选择资源播放。** 优先尝试 `.m3u8` 或 `.mp4` 候选，进入原生播放器。
4. **添加字幕。** 在播放器的字幕设置里选择「导入文件」或「在线字幕」。识别到视频标识时，应用会自动搜索。

搜索无结果时，可以点开 **Subtitlecat** 链接。下载字幕文件后，回到播放器的字幕设置中选择「导入文件」。

## 下载安装

### Android

前往 **[发布页](https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest)**，在 Assets 中下载 `SniffSubPlayer-Android.apk` 并安装。

- **设备要求：** Android 9（API 28）及以上，ARM64。
- **校验文件：** 同一版本附带 `SHA256SUMS.txt`。
- **更新记录：** 每个 Release 包含该版本的更新说明。

### iOS

需要 iOS / iPadOS 16 及以上系统，使用自己的签名工具签名安装未签名 IPA。使用免费 Apple 账户签名时需要定期刷新。

#### 在签名工具中添加源

SideStore、AltStore Classic、Feather 等支持 AltStore 源的工具，可在「源」中添加以下地址，再从源中选择 SniffSubPlayer，使用自己的账号或证书签名安装：

```text
https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest/download/altstore-source.json
```

每次发布后，这个地址都会提供最新 IPA 和更新说明。在签名工具中刷新源即可检查更新，再签名安装新版；自动检查和通知的时间取决于工具自身的刷新机制。

源地址在首个包含 `altstore-source.json` 的版本发布后生效。也可以**[手动下载 IPA](https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest)**：在 Assets 中下载 `SniffSubPlayer-iOS-unsigned.ipa`，导入签名工具安装。IPA 不包含开发者证书，不能直接安装。`SHA256SUMS.txt` 包含安装包和源文件的校验值。

也可以打开 `iosApp/SniffSubPlayer.xcodeproj`，选择自己的 Team 后从源码构建并安装。依赖准备和构建说明见英文开发指南中的 **[iOS 本地构建](docs/DEVELOPMENT.md#building-ios-locally)**。

## 能做什么

| 功能 | 使用方式与当前范围 |
| :--- | :--- |
| 网页浏览 | Android WebView 支持单页面和自定义 UA。iOS WKWebView 支持标签页。 |
| 媒体嗅探 | 识别 HLS、MP4、DASH、分片和 Blob 等候选；识别到资源不代表当前播放器一定支持播放。 |
| 原生播放 | Android 使用 Media3，iOS 使用 AVPlayer；播放控制条可自动隐藏。 |
| 外挂字幕 | 导入 SRT 或 VTT 文件，或在线搜索。iOS 还可调整字幕偏移与字号。 |
| 网页收藏 | 在浏览器菜单收藏当前网页，在「设置 → 收藏夹」中打开或删除。 |
| 广告屏蔽 | 在「设置 → 广告屏蔽」启用内置规则或添加自定义订阅。iOS 内置 EasyList 和 EasyList China。 |

## 使用前了解

- **Blob 与分片不等于完整视频。** `blob:` 地址不能直接交给原生播放器；请寻找背后的 `.m3u8` / `.mp4` 等完整资源。
- **部分站点可能无法播放。** 播放器请求尚未接入浏览器 Cookie 服务，也没有本地媒体代理；复杂防盗链、跨域和重定向场景仍需完善。
- **Android 多标签页尚未实现。** 当前保持单会话、单 WebView；iOS 标签页也尚未跨进程保存。
- **在线字幕依赖第三方服务。** Subtitlecat 目前作为网页打开，下载后需手动导入字幕文件。
- **迁移仍在进行。** iOS 工程部署目标为 16.0，最低版本运行兼容性与旧数据迁移仍待设备验证。已记录的编译结果见[构建与验证记录](docs/DEVELOPMENT.md#build-and-verification-records)。

## 参与开发

两端在同一仓库维护：`shared` 负责共享业务逻辑与平台服务，`composeApp` 负责共享界面，`app` 和 `iosApp` 分别承载 Android 与 iOS 宿主。

工程结构、迁移边界、构建命令、签名发布配置和后续计划集中在 **[开发与维护（英文）](docs/DEVELOPMENT.md)**。修改前请阅读 [仓库协作规则](AGENTS.md)。Android 编译仅在 GitHub CI 执行，iOS 可在本地或 CI 构建，测试与设备验证按维护者指定流程进行。

## 致谢与许可

感谢 **Linux.do 时光Alex**。

iOS 广告规则转换使用 [AdguardTeam/SafariConverterLib](https://github.com/AdguardTeam/SafariConverterLib)，其许可信息见[上游 LICENSE](https://github.com/AdguardTeam/SafariConverterLib/blob/master/LICENSE)。

本项目采用 [GNU General Public License v3.0](LICENSE)（`GPL-3.0-only`）。第三方依赖适用各自的许可证。
