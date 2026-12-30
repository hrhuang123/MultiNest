# MultiNest 维护手册

当前版本 **1.2.0+4**。版本号以 [pubspec.yaml](pubspec.yaml) 为准。功能说明见 [README](README.md)，变更历史见 [CHANGELOG](CHANGELOG.md)。另见[开发者发布清单](RELEASING.md)、[隐私说明](PRIVACY.md)、[安全报告](SECURITY.md)和[版权说明](COPYRIGHT.md)。

## 当前进度

| 内容 | 状态 | 证据或待办 |
| --- | --- | --- |
| 账号兼容 | 保留旧配置和路径 | 沿用工作区 v2 与平台存储标识。只读检查原有配置与 WebKit 目录，未登录或删除真实账号。发布前仍需做隔离环境下的升级实测 |
| 平台与账号 | 已实现 | 本地 JSON 模板、自定义 HTTPS 地址、搜索、拖动排序、按平台记忆最近账号 |
| 浏览器生命周期 | 有自动化覆盖 | 通过模拟 macOS 平台通道检查首次导航、切换、空平台、删除和内存压力。需另做真机登录验收 |
| 本地文件上传与下载 | 四端代码已接入 | macOS 使用 `NSOpenPanel` / `NSSavePanel` 与用户选定读写沙盒权限，iOS 下载落盘临时目录后调系统分享面板并补齐拍摄权限说明，Android 接管 `onShowFileChooser`（防私有目录越权）与按独立 Profile 携带 Cookie 的 `DownloadManager`，Windows 由 WebView2 原生接管 |
| 弹窗、UA 与后台静音 | 四端代码已接入 | Apple/Android 补齐标准 Safari/Chrome UA 并支持同账号隔离存储的内嵌子窗口（保留 `window.opener` 与 `window.close()`）；切后台自动挂起/暂停媒体；支持复制当前链接与桌面快捷键 |
| macOS | arm64 和 x86_64 Release 各一份 | 签名、应用标识、框架架构和 DMG 校验通过。临时签名，未公证。未覆盖安装或验证 Intel 真机 |
| iOS | arm64 模拟器 Debug 构建通过 | 在不含个人团队配置的干净工程中编译通过。真机自签和登录待测 |
| Android | 发行密钥签名的通用 APK 通过验签 | 三个 ABI 均包含引擎和应用运行库。无密钥时发布预检失败，调试预检可用。未安装到用户设备 |
| Windows | x64 ZIP 由 Windows Runner 构建 | 真机运行库和 WebView2 重启恢复仍待验证 |
| GitHub 发布 | [v1.2.0](https://github.com/hrhuang123/MultiNest/releases/tag/v1.2.0) | [源码提交 6b27bc7](https://github.com/hrhuang123/MultiNest/commit/6b27bc787896f61fe5ff5afcc5a2371c2c049d77)。macOS 两种架构和 Android 在本地构建并签名，Windows x64 由 [GitHub Actions](https://github.com/hrhuang123/MultiNest/actions/runs/52662359803) 构建。四个安装包及校验清单的 SHA-256 已与发布页逐项核对 |

## 代码入口

| 文件 | 职责 |
| --- | --- |
| [lib/main.dart](lib/main.dart) | 载入模板、恢复配置、迁移、清理、启动和主题 |
| [lib/site.dart](lib/site.dart) 与 [templates/sites.json](templates/sites.json) | 地址校验与平台模板，新增步骤见[贡献指南](CONTRIBUTING.md) |
| [lib/site_picker.dart](lib/site_picker.dart) 与 [lib/home.dart](lib/home.dart) | 平台选择、侧栏、抽屉、账号操作和搜索 |
| [lib/workspace.dart](lib/workspace.dart) | 持久化、选中项、账号排序和待清理队列 |
| [lib/site_icon.dart](lib/site_icon.dart) 与 [lib/favicon.dart](lib/favicon.dart) | 图标展示、按来源匹配内置图片、自定义图标发现与缓存 |
| [lib/browser.dart](lib/browser.dart) | 以账号 UUID 为键保活页面，管理 Windows 浏览器与原生通道 |
| [apple/MuseBrowser.swift](apple/MuseBrowser.swift) | macOS 和 iOS 共用 WKWebView 实现 |
| [MainActivity.kt](android/app/src/main/kotlin/com/muse/manager/muse_manager/MainActivity.kt) | Android 多配置能力检测、WebView 创建和移除 |
| [lib/updates.dart](lib/updates.dart) | 版本显示和手动更新。通过 MULTINEST_REPOSITORY 注入来源，不读取任何工作区信息 |
| [tool/check_release.py](tool/check_release.py) | 检查 Git 候选文件中常见敏感信息、应用标识与存储路径 |
| [tool/icons.swift](tool/icons.swift) | 在 macOS 仓库根目录执行 `swift tool/icons.swift`，重新生成四端图标 |

## 迁移和兼容性

1. 启动先读 SharedPreferences 的 `multinest.workspace.v2`。只有该键不存在时才读取旧 `workspace`，把所有旧账号分配给 Muse。外观继续使用 `appearance`。
2. 首次迁移写入新键，再重新读取校验。旧键原样保留。v2 即便没有账号也优先使用，避免移除过的账号复现。无法读取工作区时，先排查版本、格式和磁盘空间，避免清空数据或重置到旧记录。
3. v2 保存版本、平台快照、账号数组、选中 UUID、各平台最近使用的 UUID 和清理队列。平台快照包含实际首页。修改模板不会自动改变现有平台。账号顺序由数组决定，重排只替换筛选结果占用的位置。
4. 更改展示名称时保持原生应用标识及路径稳定。Apple 端使用 WKWebsiteDataStore 的 UUID，Android 使用独立 WebView profile，Windows 使用应用支持目录下的 Profiles/UUID。保留 Windows 的 CompanyName 和 ProductName。Dart 包名为 `multinest`。Mac 与 Windows 主程序改为 MultiNest，仍保留原 Bundle ID、Android applicationId 和通道 `muse/browser`。这些兼容标识不进行全局替换。
5. 只有明确移除的账号进入清理队列。过滤格式不合法及仍在使用的 ID。数据被占用时下次启动重试。旧版和新版共用底层存储，旧配置不能当作浏览器备份。

升级故障排查只记录账号数量、标识是否匹配和错误类型。勿将设备偏好文件、真实账号、会话数据或用户网页截图放进仓库。

## 构建与回归

从仓库根目录执行。SDK 参考版本为 Flutter 3.38.9、Dart 3.10.8。已缓存依赖时可用 `flutter pub get --offline`。

```sh
flutter pub get --enforce-lockfile
python3 tool/check_release.py
dart format --output=none --set-exit-if-changed lib test
flutter analyze --no-pub lib test
flutter test --no-pub -r expanded
```

- [迁移测试](test/migration_test.dart)检查双账号、损坏记录、重启、筛选排序与网址。
- [页面测试](test/account_switch_test.dart)依赖 macOS 测试宿主。其他平台会跳过，发布前在 Mac 上补跑。
- [界面测试](test/widget_test.dart)检查主题、手机抽屉、账号增删、搜索、模板和自定义网址。

- [更新测试](test/updates_test.dart)检查版本一致性、正式标签、离线处理路径、未配置时无网络请求和按需检查。正式更新只读取 GitHub 公开发行版元数据，不自动执行下载文件。
- 当前 Flutter 测试共 18 项，在本机和独立源码副本均通过。修改系统桥接后继续验证原生用例与真机。

### macOS 与 iOS

本机 Flutter 对多架构框架的 lipo 检查可能误报架构缺失，改用 Flutter 生成配置和 Xcode 单架构构建。首次构建需 Xcode 和 CocoaPods。

```sh
./tool/build_macos.sh arm64
./tool/build_macos.sh x86_64
./tool/check_ios.sh
```

Mac 可执行程序位于 `build/macos/Build/Products/Release/MultiNest.app`。两个架构共用构建路径，应依次运行。每次构建会单独打包到 dist，校验实际架构和各 Framework。iOS 的 `ios/Flutter/LocalSigning.xcconfig` 可选，已从 Git 排除。

### Android 与 Windows

Android 正式构建和签名备份流程见[发布手册](RELEASING.md)。Android 常规构建用 `flutter build apk --debug --target-platform android-arm64`。本机 Flutter 自动选用 JDK 25 时，Gradle 在解析版本号阶段失败。先确保 android/local.properties 中的版本与 pubspec 一致，再用 JDK 17 和已有缓存构建。

```sh
export JAVA_HOME="$(/usr/libexec/java_home -v 17)"
(cd android && ./gradlew :app:assembleDebug --offline -Ptarget-platform=android-arm64)
```

Windows 在具备 Visual Studio C++ 桌面工具、NuGet CLI 和 WebView2 Runtime 的主机上执行 `flutter build windows`。使用两个测试配置验证独立目录、导航、重启和删除后的目录释放。

## 网站图标

- 内置图标按 HTTPS 来源匹配。旧版账号无需迁移。原始资源来自 [Muse](https://muse.ai/favicon.ico)、[X](https://abs.twimg.com/responsive-web/client-web/icon-ios.77d25eba.png)、[Facebook](https://www.facebook.com/favicon.ico)、[抖音](https://www.douyin.com/favicon.ico)、[TikTok](https://www.tiktok.com/apple-touch-icon.png)、[小红书](https://picasso-static.xiaohongshu.com/fe-platform/f43dc4a8baf03678996c62d8db6ebc01a82256ff.png)。新增模板时同步更新 assets/icons、bundledIcons 和此处来源。公开分发前核对第三方品牌资源使用条件。
- 自定义平台使用独立 HTTP 客户端读取站点根路径的前 96 KiB，优先尝试触屏图标或 PNG，再尝试其他图标和 /favicon.ico。仅访问 HTTPS，允许网站指定的外部 CDN。请求不传登录 Cookie、账号备注、配置地址中的路径和查询参数。
- 单个下载上限 512 KiB，每边不超过 2048 像素。解码失败或只提供 SVG 且无可用位图时显示首字。按来源合并请求，内存保留 5 分钟。临时目录下的 multinest-icons-v1 使用来源摘要作为文件名，7 天后尝试刷新。获取失败时可复用旧图标。移除平台后，系统清理临时文件前图标缓存仍可能存在。
- 运行 [图标测试](test/favicon_test.dart)，检查资源解码、候选链接、错误响应、离线回退和同源请求复用。发布前在两种主题下检查侧栏、账号、空状态、平台选择窗口。

## macOS 通行密钥

1.2.0 使用 WKWebView 和本地临时签名，启用沙盒、网络客户端与用户选定文件的读写权限。未获得面向任意网站的浏览器通行密钥授权。普通应用的[关联域名方式](https://developer.apple.com/documentation/authenticationservices/supporting-passkeys)需要服务方配合，不能自行声明 Google 等外部域名完成授权。

如需支持任意第三方网站，应先评估 [Apple 浏览器权限申请条件](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential)。组织开发者账号持有人提交申请并获批后，配置签名与授权，由 [WebKit 和系统](https://developer.apple.com/documentation/authenticationservices/passkey-use-in-web-browsers)处理验证并向用户请求许可。需分别验收本机、手机跨设备及取消后的回退。不要在未获批的构建中直接加入受限权限。

[Google 帮助](https://support.google.com/accounts/answer/13548313?hl=zh-Hans)说明了手机跨设备验证的蓝牙要求和其他登录方式。外部浏览器的登录状态不会自动同步到独立账号。

## macOS 拼音输入排查

X 登录框出现多段倒序拼音时，先按 Esc 取消候选，清空输入框，切到 ABC 后重新输入。也可一次性粘贴邮箱或用户名。排查只用模拟字符，无需提交登录。

[离线诊断工具](tool/ime_probe.swift)在独立的非持久 WKWebView 中对比系统组合输入和直接输入。它只载入内置 HTML，不访问 X 或读取用户配置。运行方式如下。

```sh
mkdir -p build
swiftc -parse-as-library tool/ime_probe.swift -o build/input-check
build/input-check
```

本机 macOS 27.3 测试中，普通框和邮箱框均将临时拼音更新为 `hybj`。组合期间每次把光标移到开头得到 `hybjhybhyh`，清空再重写字段则得到 `hhyhybhybj`。等组合结束再移动光标时结果正常。该实验只证明这些操作足以引起重复。X 空白登录页直接输入英文正常，未在真实页面复现中文候选状态，具体触发方待确认。不要按字符串去重，邮箱和用户名中可能本来就有连续相同的字母。

## 每次发布前

GitHub Releases 交付、签名、安装包验收和 iOS 自签说明见[开发者发布清单](RELEASING.md)。

- 同步中英文 README、更新日志、本文件的版本、实测结果和待办。平台验证要区分编译、运行、网站登录三种结果。
- 用匿名测试数据完成旧版升级、重复启动、同站双账号、跨站切换和空平台返回。检查 A、B 登录身份，输入和滚动位置，应用重启后分别确认网站会话。
- 使用可丢弃测试账号移除 B，验证 A 未受影响。不要用真实账号做删除测试。
- 确认三种主题、窄屏抽屉、账号搜索和拖动顺序。不支持多配置的 Android 环境应提示升级，不得回退到共享配置。
- 发布前检查依赖、品牌资源、签名和隐私数据。按维护者决定保留版权，尚未选定开源许可证。

## 后续计划

优先补齐 Windows 和移动端实测，并记录各网站内嵌登录限制。后续候选功能包括长时间闲置页面休眠、分屏、账号代理与 Clash 接入、加密备份、应用锁、多语言和跨平台安装测试。按实际进度移入更新日志。
