# MultiNest 开发者安装与发布

安装包通过 [GitHub Releases](https://github.com/hrhuang123/MultiNest/releases) 分发。当前已发布版本为 [v1.2.0](https://github.com/hrhuang123/MultiNest/releases/tag/v1.2.0)（构建号 4）。向 main 提交源码不会自动发布安装包。项目保留版权，详见[版权说明](COPYRIGHT.md)。安装前请阅读[隐私说明](PRIVACY.md)。

1.3.0+5 为开发版本，下载 1.2.0 无法使用[扩展和局域网同步](EXTENSIONS_AND_SYNC.md)。发布 1.3.0 前检查两端扫码或粘贴、授权范围和旧账号保留。确保不打包第三方脚本、测试数据和临时配对信息。

## 下载安装

| 平台 | 选择的文件 | 操作和限制 |
| --- | --- | --- |
| macOS 14+ | macOS-arm64.dmg 或 macOS-x86_64.dmg | Apple 芯片选 arm64，Intel 选 x86_64。保存未提交的网页内容，退出旧版，打开磁盘映像，将应用拖到「应用程序」。本地临时签名，未公证 |
| Android 7+ | Android-universal.apk | 包含 arm64-v8a、armeabi-v7a、x86_64。系统 WebView 必须支持 MULTI_PROFILE。可通过文件管理器或已授权的 ADB 安装 |
| Windows x64 | Windows-x64.zip | 解压整个目录再运行 MultiNest.exe，保留 DLL 和 data。需 [WebView2 Runtime](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/distribution) 与 Visual C++ 运行库。未签名，真机运行仍待验证 |
| iOS 17+ | 对应标签源码 | 需要 Mac、Xcode 和自己的 Apple 账号，按下方流程自签。模拟器构建不能直接装到 iPhone |

**先保护原数据。** Android 旧版本使用调试签名，1.2.0 起使用新的独立发行签名。旧签名不同就无法直接覆盖安装，`adb install -r` 也无法解决签名不匹配。请保留原安装与应用数据，先确认账号可恢复。没有提供跨签名迁移登录状态的工具。自行编译并长期使用的开发者应继续保管原签名密钥。

Mac 上请勿同时运行旧版和新版，不要删除沙盒目录。Windows 的浏览器数据保存在本机应用支持目录，复制 ZIP 不会搬迁账号。新版本均沿用旧存储标识，网站仍可要求重新登录。

### 验证下载

从可信发布页下载对应文件和 SHA256SUMS。在下载目录中对照同名条目核验摘要。

```sh
# macOS 和 Linux，文件名按实际版本替换
shasum -a 256 MultiNest-1.2.0-macOS-arm64.dmg
# Android SDK Build Tools
apksigner verify --print-certs MultiNest-1.2.0-Android-universal.apk
```

```powershell
Get-FileHash .\MultiNest-1.2.0-Windows-x64.zip -Algorithm SHA256
```

Android 证书 SHA-256 指纹见 [android/release-cert.sha256](android/release-cert.sha256)。系统可能限制未公证或未签名应用。请核实来源，必要时自行从源码构建。参考 [Apple 安全打开应用](https://support.apple.com/zh-cn/102445)、[SmartScreen](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation) 和 [Android 开发者验证 FAQ](https://developer.android.com/developer-verification/guides/faq)。

## 从源码构建

使用 Flutter 3.38.9、Dart 3.10.8。仓库根目录执行 `flutter pub get --enforce-lockfile`。日常开发使用调试构建，无需发行密钥。构建正式版前先看[维护手册](MAINTENANCE.md)中的升级测试清单。

### macOS

安装 Xcode 和 CocoaPods。在 Mac 上分别执行以下命令。脚本使用单架构构建，检查版本和各框架的架构，保留沙盒、网络、用户选择文件的读写权限，生成并校验 dist 目录中的磁盘映像。同名 DMG 已存在时先将旧产物另存。

```sh
./tool/build_macos.sh arm64
./tool/build_macos.sh x86_64
```

默认使用临时签名，`codesign --verify` 和 `hdiutil verify` 不代表完成 [Apple 公证](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。构建脚本读取 GITHUB_REPOSITORY。未提供时在线检查更新不可用。

### Android

使用 JDK 17、Android SDK 与 Build Tools 36.0.0。调试使用 `flutter build apk --debug`。构建发行版时遵循[应用签名说明](https://developer.android.com/studio/publish/app-signing)。

**维护已有项目时先恢复原密钥，不要重新生成。** 当前本机密钥放在 `~/.config/multinest/android/`，只有当前用户可读。请将 release.p12 和 password 分别做加密离线备份。支持用 MULTINEST_SIGNING_DIR 指定仓库外的绝对路径。密码文件为单行文本。密钥别名为 multinest。不要上传到仓库、Release 或公开日志。

只有全新独立发行身份才执行 `./tool/create_signing_key.sh`。脚本拒绝覆盖已有目录。独立分支如使用新密钥，先从自己签名的 APK 核验发行证书，确认是预期身份后将对应 SHA-256 十六进制小写指纹写入自己分支的 android/release-cert.sha256。切勿为绕过校验而修改原项目的指纹。

```sh
flutter build apk --release --no-pub
./tool/package_android.sh
```

打包脚本核对 APK 证书、应用 ID、版本及三组运行库。生成的 APK 在 dist 目录。若需要手动指定更新来源，请为 Flutter 构建命令增加 `--dart-define=MULTINEST_REPOSITORY=hrhuang123/MultiNest`，替换为实际公开仓库。

### Windows

在 Windows 上安装 Visual Studio C++ 桌面工具、NuGet CLI 和 Flutter。执行 `flutter build windows --release`，把 build/windows/x64/runner/Release 的全部内容压缩成 ZIP。请在未安装开发工具的机器测试 WebView2、运行库与覆盖升级。参阅 [Flutter Windows 分发说明](https://docs.flutter.dev/deployment/windows)。

### iOS 自签

1. 检出指定版本，安装 Flutter、CocoaPods 和 Xcode。执行 `flutter pub get --enforce-lockfile`，再运行 `(cd ios && pod install)`。
2. 在 Xcode 打开 ios/Runner.xcworkspace。选中 Runner 的 Signing & Capabilities，在自己的设备上使用自动签名、自己的 Team 和可用的唯一 Bundle ID。团队配置可用未纳入 Git 的 ios/Flutter/LocalSigning.xcconfig 设置 `DEVELOPMENT_TEAM = 你的团队标识`。
3. 连接个人测试设备，按系统提示配置开发者模式并运行。后续保持自己的团队和 Bundle ID 一致。[免费 Personal Team 描述文件有效期为 7 天](https://developer.apple.com/support/compare-memberships/)，到期后重新构建安装。

## 维护者首次发布前的准备

1. 先运行 `python3 tool/check_release.py`，检查 Git 候选文件、工作区路径和签名配置。再人工复核暂存内容、第三方图标和依赖授权。此检查不扫描远端或历史记录，不能代替人工复核。
2. 发布前确认项目可见范围与[版权说明](COPYRIGHT.md)，开启私密漏洞报告。为 main 分支和 v 开头的发布标签设置保护规则，仅允许可信维护者创建发布标签。审查构建脚本、Actions 和依赖变更。
3. 默认在本机签名。仅在决定启用云端签名时，才在项目的 Actions Secrets 配置下表两项，并将仓库变量 `MULTINEST_CLOUD_SIGNING` 设为 `true`。不要写进 YAML、终端历史或 Issue。Base64 只是编码。已有密钥的维护者必须使用同一份密钥及密码。本地签名方式无需上传密钥。
4. 确认 GitHub Actions 可运行，发布任务具有仓库内容写权限。普通检查任务只读，签名凭据只传给 Android 打包步骤。构建脚本和依赖运行时可以访问该步骤的密钥，因此只发布经过审查的提交。

| Secret | 内容 |
| --- | --- |
| MULTINEST_KEY_BASE64 | 原 release.p12 二进制文件的单行 Base64 |
| MULTINEST_KEY_PASSWORD | password 文件中的密码，不含换行 |

## 版本发布流程

- [检查流程](.github/workflows/checks.yml)在 main 推送及拉取请求时检查候选文件、格式、静态分析、Flutter 测试及 iOS 模拟器单架构编译，不使用发行密钥。
- 同步 pubspec.yaml 的版本与构建号、lib/updates.dart 的 appVersion、更新日志、中英文 README 和验收记录。按[维护手册](MAINTENANCE.md)使用可丢弃配置测试升级、弹窗归属、上传取消、下载重定向、后台媒体和不同网站登录。
- [发布流程](.github/workflows/release.yml)默认使用本地签名。在 Actions → Release → Run workflow 选择待发布分支，等待检查及三个桌面构建通过。下载 `package-*` 产物并解压外层压缩包。保留 Windows 内层 ZIP。
- 用同一提交在本机按上文构建并验签 Android APK，显式指定更新来源。将四个文件放在独立目录，执行 `shasum -a 256 *.apk *.dmg *.zip > SHA256SUMS` 和 `shasum -a 256 -c SHA256SUMS`。将版本标签指向已验证的提交，上传四个安装包及校验文件，核对再公开。
- 仅启用云端签名后，推送 v 开头的标签才会自动构建并发布。示例标签 v1.2.0 必须与 pubspec.yaml 中 1.2.0+4 的公开版本一致。
- 自动发布流程复用检查任务，构建 macOS arm64、macOS x86_64、Windows x64 和 Android 通用 APK。四个产物全部到齐才生成 SHA256SUMS 并发布。iOS 仅提供源码自签。工作流使用实际的 GitHub 仓库名注入更新来源，客户端只手动查询正式版本。
- 发布后逐包核对下载摘要与 Android 证书。用测试配置做干净安装及覆盖升级。不要把任何安装了真实账号的目录打包。
