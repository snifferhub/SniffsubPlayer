# 开发与维护

[返回应用介绍](../README.md)

这里记录工程边界、构建入口、发布配置与迁移进度。参与修改前请先阅读 [AGENTS.md](../AGENTS.md)。

## 工程结构与迁移边界

两端源码已放在根目录的同一工作区。Android 使用 `app`，iOS 宿主及 Xcode 工程统一放在 `iosApp`；旧 Android worktree 已删除。

| 目录 | 职责 |
| --- | --- |
| `shared/src/commonMain` | 浏览器状态、原生历史快照、标签页会话、候选资源解析、字幕解析与时间轴、偏好设置与收藏修改逻辑、广告设置状态模型、Cookie 服务接口 |
| `shared/src/androidMain` | Android CookieManager、URL/时钟/ID 平台实现 |
| `shared/src/iosMain` | WKHTTPCookieStore、NSUserDefaults 偏好持久化与旧 Swift 数据迁移、URL/时钟/ID 平台实现 |
| `composeApp/src/commonMain` | Android 使用的可复用 Compose 浏览器、设置、收藏、广告设置组件，以及嗅探 JS 资源和 UA 选项 |
| `composeApp/src/androidMain` | Android WebView 接入、生命周期与内容过滤接口 |
| `composeApp/src/iosMain` | WKWebView 接入、原生 UIViewController 容器与共享状态 / SwiftUI 回调桥接，不渲染 Material UI |
| `app` | Android 应用入口与导航、Media3 播放器、偏好持久化、广告过滤、字幕下载与应用更新 |
| `iosApp` | iOS Xcode 工程、SwiftUI 页面与系统导航、AVPlayer 播放器及字幕搜索 UI、原生广告规则处理 |

Kotlin 源码在各 source set 的 `kotlin` 目录下直接按功能分组，例如 `shared/src/commonMain/kotlin/browser`、`composeApp/src/iosMain/kotlin/browser`、`app/src/main/kotlin/player`。目录省略共同的 `com/sniffsub/sniff_sub_player` 包名前缀；文件内仍保留原有 `package` 声明，Android application ID、namespace 和类的完整名称不变。现有 Kotlin 测试目录采用相同布局。

历史模型保存 WebView / WKWebView 的实际前进后退列表快照。iOS 的每个标签页有独立会话和原生视图，标签页目前仅在进程内保存。Android 当前为单会话、单 WebView，继续恢复当前页面地址；多标签页仍在计划中。

iOS 的 UA 更新以控制器记录的已应用设置为准，默认 UA 统一为空值，不通过 WKWebView getter 的空字符串 / nil 差异判断是否刷新。每个标签页只通过一个状态订阅应用 WebView 更新；标题、进度和历史变化不会触发 UA 刷新。网页内容进程退出后，每次用户主动导航最多自动恢复一次，持续失败后等待手动刷新。Debug 构建会输出 `SniffSubPlayer WebKit` 计数日志，记录视图创建、导航开始、UA 刷新和进程恢复次数，不记录网址或 UA 内容。

WKWebView 是否隐藏只取决于浏览器标签页是否被选中；场景活动状态只控制交互、导航采样和嗅探，避免 iPad 场景暂时失活时将当前网页隐藏而露出空白背景。网页通过四边 Auto Layout 约束填满 SwiftUI 提供的原生容器，随旋转、分屏和窗口尺寸变化调整，不依赖创建时的容器尺寸。

Apple 端按原生设计独立呈现浏览器、设置、收藏夹、广告订阅和媒体候选列表，使用 SwiftUI 的 `NavigationStack`、`Form`、`List`、系统弹层和 SF Symbols；Android 继续使用 Compose。浏览器状态、标签页会话、媒体候选模型、字幕解析与时间轴、UA/播放器颜色/收藏修改逻辑仍位于共享 Kotlin 层。`IosBrowserHost` 将状态流推送给 SwiftUI，并管理保留的 WKWebView；切换页面不会销毁浏览会话。

Apple 端底部使用原生 `TabView` 的“浏览器 / 设置”导航。使用 iOS 26 SDK 或更新 SDK 编译后，iOS 26 及以上由系统提供 Liquid Glass；iOS 16–18 使用各自系统的原生标签栏，不绘制仿玻璃背景。iPad 的标签容器使用紧凑宽度特征以保持底部位置，页面内容恢复实际宽度特征。嗅探是浏览器工具栏操作，不占用导航标签。浏览器主页使用系统中性色，用户选择的颜色仅用于播放器进度条。

iOS 首次读取时，将原有 `SniffSubPlayer.userAgent`、`SniffSubPlayer.playerAccentColor` 和 `SniffSubPlayer.bookmarks` 导入 Kotlin 管理的偏好数据，保留收藏 ID 与创建时间。若解码失败，保留原始数据并显示错误，不用空收藏覆盖旧数据。主题色继续同步到原生播放器使用的旧存储键。

旧 Swift `BrowserStore`、重复媒体分类及收藏模型已删除；SwiftUI 界面通过桥接调用共享业务，不重新实现浏览器业务逻辑。`iosApp` 当前仍含尚未迁移的功能代码，不能把原生 UI 适配当作完成业务迁移：播放器控件和字幕搜索仍是两端实现；广告规则下载、缓存、转换和应用仍由 Android 规则引擎及 iOS `AdBlockManager` 分别负责。iOS 转换依赖 `SafariConverterLib`，规则编译和应用依赖 WebKit。Cookie 接口及两端实现已提供，但播放器请求尚未接入 Cookie，也没有跨设备 Cookie 同步。

迁移确认可用后，初期计划只保留 `main`；`dev` 留待以后需要时建立。旧 Android worktree 已在确认源码与 GitHub `Android` 分支一致后按维护者要求删除；现有本地和远端分支尚未删除，远端发布策略不变。目录清理不代表迁移已验证可用。


## iOS 本地构建

安装 Xcode 与 JDK，并确保 Xcode 的构建环境可以找到 Java。原构建记录使用 JDK 22；首次构建需要联网下载 Gradle、Kotlin/Native、Compose 和 Swift Package 依赖。

1. 用 Xcode 打开 `iosApp/SniffSubPlayer.xcodeproj`。
2. 如需安装到自己的设备，在 Signing & Capabilities 中选择 Team。
3. Xcode 构建阶段从仓库根目录执行 `:composeApp:embedAndSignAppleFrameworkForXcode`，生成 `ComposeApp` framework 并复制共享资源。

iOS 工程部署目标为 16.0；这一配置不代表已完成最低系统版本的运行验证。设备安装与应用启动按维护者指定流程进行。

## Android / iOS CI 与发布

在 Android Studio 中打开仓库根目录，选择 `app` 模块。需要 Android SDK 36；保持原有 application ID、偏好设置键和发布签名配置。Android 的所有编译和打包一律在 GitHub CI 进行，不在本地执行。

`.github/workflows/android-build.yml` 提供 `Build and Publish Android and iOS` 工作流：每次推送到 `main`，先解析统一的版本号、构建号和更新说明，再并行编译签名 Android Release APK 与未签名 iOS 真机 arm64 Release IPA；两端都成功后统一发布。也可在 `main` 手动触发。连续推送排队执行，不取消已在执行的构建；不执行测试。

安装包保存为保留 7 天的 Actions artifacts，并通过已有 GitHub App 上传到专用公开仓库 `snifferhub/SniffSubPlayer-Releases` 的同一个 GitHub Release：`SniffSubPlayer-Android.apk`、`SniffSubPlayer-iOS-unsigned.ipa`、`altstore-source.json`、`icon.png` 和这些文件的 `SHA256SUMS.txt`。先上传为草稿，所有文件上传完成后再公开并设为 Latest；任一平台构建或源生成失败时不发布。源码仓库仅新增对应版本标签，用于追踪后续更新说明的提交范围，不重复保存安装包。

公开版本从 `1.0.0` 开始，每次发布自动递增修订号（`1.0.1`、`1.0.2`），公开标签采用 `v<version>`，Release 标题和应用内只显示语义版本。`app/build.gradle.kts` 的 `releaseVersion` 默认值是版本下限；需要升级主 / 次版本时提高该值，CI 将解析后的版本同时传给 Android 和 iOS。内部构建号仍取工作流计数与历史最大构建号加一的较大值，并通过源码仓库的 `android-v<version>-build.<build>` 标签预留；这些内部标签保留，避免删除旧 Release 后复用版本编号。APK `versionCode` 继续采用 `10000 + build`，iOS `CFBundleVersion` 使用同一构建号。公开 Release 的隐藏 HTML 注释保存内部构建号，新版 Android 同时识别新旧标签并以内部构建号判断更新；界面和签名工具中的更新说明会移除该注释。旧版 Android 不能识别新的公开标签，首次迁移需从 Releases 手动下载安装，保留签名、应用 ID 和更大的版本编号以支持覆盖安装。`.github/scripts/release_notes.py` 负责项目版本与已发布提交范围；更新说明和安装说明的格式由 `.github/cliff.toml` 管理。

两端共用 `.github/actions/gradle-setup/action.yml` 初始化 JDK 21 和 Gradle，缓存交由 `gradle/actions/setup-gradle` 管理。iOS 使用标准 `macos-26` runner，明确选择 Xcode 26.6，直接在工作流中调用 `xcodebuild` 构建 `iphoneos` 目标并打包 `Payload/SniffSubPlayer.app`，校验真机平台、arm64 架构、版本号和共享嗅探资源。CI 不需要 Apple 开发者证书或账号；下载的 IPA 需要使用者通过侧载工具签名后安装，不能直接安装。模拟器产物不能作为侧载包使用。

沿用源码仓库的以下配置：

| 类型 | 名称 |
| --- | --- |
| Secrets | `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD` |
| Secret | `ANDROID_UPDATES_APP_PRIVATE_KEY` |
| Variable | `ANDROID_UPDATES_APP_CLIENT_ID` |

GitHub App 需要安装在专用发布仓库并具有 Contents 写权限。构建后停止 Gradle 守护进程并删除临时签名文件；Kotlin 编译器在 Gradle 进程内执行，避免另留守护进程。

### iOS 签名工具订阅源

固定订阅地址：

```text
https://github.com/snifferhub/SniffSubPlayer-Releases/releases/latest/download/altstore-source.json
```

源采用 [AltStore JSON 格式](https://faq.altstore.io/developers/make-a-source)，供 SideStore、AltStore Classic、Feather 等签名工具订阅。用户使用自己的 Apple 账号或证书签名；CI 始终发布未签名 IPA，不需要 iOS 签名 secret。

发布作业调用 `.github/scripts/altstore_source.py`，从实际 IPA 读取 Bundle ID、版本、构建号、最低系统版本和隐私权限声明，核对发布元数据并写入真实文件大小及本次提交生成的更新说明。源同时声明递增的语义 `version` 与内部 `buildVersion`，并使用对应 `v<version>` 发布标签的下载地址。当前宿主没有自定义 entitlement；增加 entitlement 时须同步更新脚本的权限清单，增加扩展时脚本会拒绝发布，直到补全扩展权限处理。

源只列当前版本。IPA 和图标使用当前标签下的固定下载链接，避免刷新清单后下载到另一个构建。JSON、图标与双端安装包先上传到同一草稿 Release，全部成功后再公开并设为 Latest；固定订阅地址随之切换，不需要额外提交源文件、部署 Pages 或增加 GitHub App 权限。源首次生效需要发布包含这些附件的版本；手动发布也必须保留源和图标附件。

源内容随发布更新，客户端何时发现新版由签名工具的源刷新和通知机制决定。签名有效期及续签也由用户所选工具和账号管理。


### 独立 CI 签名与 Ad Hoc OTA 测试发布

Ad Hoc 测试包单独发布在主仓库 `snifferhub/SniffsubPlayer`。原有双端 CI 和 `SniffSubPlayer-Releases` 的未签名 IPA、Android APK、AltStore 源保持原流程。

`.github/workflows/ios-ota-sign.yml` 提供独立的 `Sign and Publish iOS OTA` 工作流：下载已发布的未签名 IPA、校验 SHA-256 和版本、在 macOS runner 上签名、发布到主仓库，最后直接复用 Pages 工作流部署安装页。它不调用 Gradle 或 Xcode 构建，不触发 `android-build.yml`。可从主分支手动运行，`source_tag` 填已有版本（如 `v1.0.4`），留空取最新正式版本；原双端发布工作流成功完成后，也会自动接续执行签名。

在主仓库 Settings → Secrets and variables → Actions 配置：

| 类型 | 名称 | 内容 |
| --- | --- | --- |
| Secret | `IOS_CERT_P12_BASE64` | P12 文件的 Base64 |
| Secret | `IOS_CERT_PASSWORD` | P12 密码 |
| Secret | `IOS_PROVISIONING_PROFILE_BASE64` | Ad Hoc 描述文件的 Base64 |
| Variable | `IOS_BUNDLE_ID` | 描述文件允许的 Bundle ID；留空保留项目原 ID |
| Variable | `IOS_OTA_BASE_URL` | 可选，自定义 Pages 安装地址 |

证书、密码、描述文件和 Base64 值都不提交 Git，也不写普通 Variables。通过 `gh secret set` 标准输入配置 Secrets，避免把实际值写进工作流、参数或本地配置文件。签名材料只在签名步骤注入；`iosApp/scripts/ci_sign_ota.py` 用限制权限的临时目录还原文件，调用已有签名脚本，再清理目录。脚本清理临时钥匙串，工作流另有 `always()` 清理步骤；不上传签名材料或包含材料的目录作为 artifact。Pages 作业不继承签名 Secrets。

工作流使用当前仓库的 `GITHUB_TOKEN` 发布。该令牌创建 Release 不会自动触发 `release` 事件工作流，因此签名工作流通过 `workflow_call` 显式调用 `.github/workflows/ios-ota-pages.yml`，不依赖事件串联，也不需要额外 PAT。

已有同版本公开 OTA Release 时仍执行真实签名校验，核对已发布版本的签名身份、有效期和 GitHub 附件摘要后保留原附件，继续部署当前最新安装页，不覆盖历史发布。已有草稿、身份不匹配、过期或附件不完整时会停止；新版本继续要求构建号递增并使用已有源码标签。重新签名现有过期版本不能通过重复运行覆盖，需发布新版本。

签名 IPA **必须内嵌描述文件与公开证书，其中含登记设备 UDID**；公开下载包可以提取这些信息，但不包含私钥。Secrets 保护签名输入，不改变最终 IPA 的公开范围。若不接受该公开范围，应使用专门的受控 HTTPS 分发服务。

仍可在本机使用同一签名脚本：

```sh
python3 iosApp/scripts/prepare_ota.py \
  --certificate "/仓库外/证书.p12" \
  --profile "/仓库外/描述文件.mobileprovision" \
  --output "/private/tmp/sniffsub-ota-v1.0.4"
```

默认交互输入密码，也可通过本机环境变量 `IOS_CERTIFICATE_PASSWORD` 提供，不将密码写进命令文件或版本管理。默认下载最新正式未签名 IPA，可用 `--source-tag v1.0.4` 固定版本，或用 `--ipa /绝对路径/未签名.ipa` 指定本地包。指定本地包时，由调用者确保它对应发布标签的源码和版本。

描述文件必须是未过期的 Ad Hoc profile，包含目标设备，并授权对应 Bundle ID。默认保留 `com.snifferhub.SniffSubPlayer`；如果 profile 限定了其他 Bundle ID，脚本会拒绝，只有显式传入 `--bundle-id <profile允许的BundleID>` 才会改签。不同 Bundle ID / Team 的安装无法直接覆盖旧安装或继承其数据；测试版之后固定使用相同身份和递增构建号更新。不要用这份身份安装其他应用，否则可能互相覆盖。iPhone 和 iPad 都要各自登记，只有一个 UDID 的 profile 不能同时覆盖两台设备。

输出目录必须位于仓库外且不存在，包含签名 IPA、`ota.json`、`SHA256SUMS.txt`、发布说明和可预览的 `site/`。默认仅生成本地文件，增加 `--publish` 才会创建主仓库草稿 Release、上传三个白名单附件并公开；仍需按仓库规则取得发布授权。使用已有 `v<version>` 源码标签，标题只显示版本号，拒绝覆盖已有 Release、降低构建号或改变已有 OTA 签名身份。显式增加 `--reuse-existing-release` 时启用 CI 的已有版本核验与保留行为。发布失败留下的草稿需检查后单独处理。

首次启用需要将 `.github/workflows/ios-ota-pages.yml` 和生成脚本提交到主分支，并在主仓库 Settings → Pages 将 Source 设为 GitHub Actions。Pages 的 `github-pages` 环境须允许版本标签触发部署。发布 Ad Hoc Release 后工作流只下载公开的元数据，生成 HTTPS 安装页和指向该版本 IPA 的 plist，不接触证书。首次使用的旧版本标签可能尚不包含新工作流，需单独授权并从主分支手动运行 Pages 工作流完成首次部署。

只更新 OTA 发布设施、无需重新发布双端正式包时，提交消息加入 `[skip ci]`，避免推送触发 `android-build.yml`；之后单独运行 `ios-ota-sign.yml`，仅重新部署页面时运行 `ios-ota-pages.yml`。该标记只跳过 push / pull_request 事件，不会关闭原有正式发布工作流，也不影响手动签名和 Pages 部署。

默认安装地址为 `https://snifferhub.github.io/SniffsubPlayer/`，首次部署完成后生效。在设备 Safari 中打开，点击「安装 / 更新」并确认系统安装提示；后续版本使用同一页面覆盖更新。它不是静默更新，也不会替未登记设备注册。安装包及版本清单固定指向同一标签，避免更新页面时混装版本。自定义域名时用 `--site-url` 传入实际 Pages 地址。

证书是否被吊销、设备是否可以安装及覆盖更新，仍以真机验证为准；本地签名校验不代表这些条件已验证。

## 构建与验证记录

项目约定：不新增测试；原有测试文件保留，测试执行由维护者指定。Android 编译仅在 GitHub CI，iOS 可在本地或 CI 编译。CI 触发、Git 提交和推送须单独授权。

GitHub CI 中的 Android 编译入口（工作流注入签名环境变量和递增的构建号）：

```sh
./gradlew :app:assembleRelease -PreleaseBuildNumber="$RELEASE_BUILD_NUMBER" -PreleaseVersion="$APP_VERSION" \
  -Pkotlin.compiler.execution.strategy=in-process --no-daemon
```

iOS 真机 Release 纯编译（无需 Apple 开发者证书；CI 的 IPA 打包步骤直接定义在工作流中）：

```sh
xcodebuild build -project iosApp/SniffSubPlayer.xcodeproj \
  -scheme SniffSubPlayer -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /private/tmp/SniffSubPlayer-iOS-release \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=
```

iOS 模拟器目标纯编译（Apple Silicon）：

```sh
xcodebuild -project iosApp/SniffSubPlayer.xcodeproj \
  -scheme SniffSubPlayer \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /private/tmp/SniffSubPlayerKmpDerivedData \
  build CODE_SIGNING_ALLOWED=NO ARCHS=arm64
```

工具链固定为 Kotlin 2.2.21、Compose Multiplatform 1.9.3、AGP 8.11.1、Gradle 8.14.3。原构建记录使用 Xcode 27.1，当前环境兼容性需以实际构建结果验证。编译成功不代表 WebView 手势、跨标签页媒体、Cookie 或真机播放已验证。

2026-11-13：针对 iPad 网页黑屏报告，将当前标签页的显示与场景活动状态分开，并改用 Auto Layout 约束网页尺寸。Xcode 27.2 / iOS 27.2 SDK 的未签名真机 arm64 Debug 纯编译通过；未启动应用、模拟器或设备测试，尚未在 iPad 上确认黑屏是否解决。构建仍提示 iPad 非全屏应用应支持所有界面方向。

同日精简 Kotlin 源码目录：89 个文件移除共同的三层包名目录，逐文件哈希核对内容一致，并更新现有 JavaScript 检查脚本中的源码路径。调整后 `shared`、`composeApp` 的 iOS arm64 源码重新编译及 Swift 宿主构建通过；未执行 Android 编译或测试。

以下为原 README 保留的历史记录，本次文档调整未重新执行构建或运行验证。

2026-10-26：设置/收藏 UI 共享、iOS 偏好持久化迁移及重复 Swift 模型清理后，iOS arm64 模拟器目标本地构建通过，包含 Kotlin/Native framework、Swift 宿主及链接检查。共享嗅探脚本随应用资源打包。Android 最终改动待 GitHub CI 构建；未新增或运行测试，尚未启动应用验证，旧数据迁移与设置交互也尚未进行设备验证。Xcode 报告本机 CoreSimulator 服务版本落后于已安装 Xcode，且链接器对 ICU 数据对象的 17.2 构建版本与项目 iOS 16 部署目标给出警告；本轮没有修改系统组件或提高部署目标，iOS 16 运行兼容性仍待验证。


## 原生播放器实现备注

Android 使用 Media3，iOS 使用 AVPlayer。iOS 以自定义 `AVPlayerLayer` 承载画面，设置 `AVAudioSession.playback`，并在进入和退出播放器时管理横屏方向。播放器保留原生字幕叠层、字幕偏移与字号设置，以及控制条自动隐藏和点击唤出。

Apple 播放器使用无圆点的细进度条，已播放部分沿用自定义颜色，拖动时加粗，并保留 44 点高的触摸区域和 VoiceOver 调节。支持点击 / 拖动进度条定位、画面横向拖动、双击左右侧前后跳转 15 秒、左侧亮度 / 右侧音量手势。Android 与 iOS 的快进 / 快退按钮和双击画面均使用 15 秒步长。速度菜单提供 0.5×、0.75×、1×、1.25×、1.5×、1.75×、2×，长按画面临时使用 2×，松开恢复所选速度。跳转统一按 AVPlayerItem 的可定位时间范围处理，拖动期间暂停时间回写，完成后按用户原来的播放 / 暂停意图及所选速度恢复；没有可定位范围的直播流禁用拖动。

嗅探脚本从 `video/source/a`、`fetch`、`XMLHttpRequest` 和 `performance` 收集资源；候选分类包括 HLS、MP4、DASH、Segment、Blob 和 Other。资源识别与实际播放能力需要分别判断。

## 下一阶段

- TODO：重新设计 App 图标，并在设计完成后更新 README 首图。
- TODO：Android 多标签页浏览（标签栏、新建/切换/关闭、各页面独立历史与状态）；当前保持单会话、单 WebView。
- 将共享 Cookie 服务接入播放器请求，并验证媒体跨域、重定向和子资源行为。
- 将字幕搜索、播放器通用状态和广告规则更新流程逐步迁入共享层，原生播放与规则编译能力保留平台适配。
- 增加本地 `127.0.0.1` 代理，重写 m3u8 和分片 URL。
- 把原 userscript 的字幕样式预设、番号识别策略进一步搬进播放器。

