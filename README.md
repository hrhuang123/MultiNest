# MultiNest

MultiNest 是一个用 Flutter 开发的多网站、多账号浏览器。每个账号有独立的浏览器存储。你可以给同一个网站添加「工作」和「个人」两个账号，分别登录，之后点一下备注就能切换。

[安装与发布](RELEASING.md) · [隐私](PRIVACY.md) · [安全](SECURITY.md) · [维护手册](MAINTENANCE.md) · [更新日志](CHANGELOG.md) · [贡献指南](CONTRIBUTING.md) · [English](README_EN.md)

## 开发者安装

[GitHub 仓库](https://github.com/hrhuang123/MultiNest)提供源码。当前版本为 1.2.0 候选版，已发布的安装包见 [Releases](https://github.com/hrhuang123/MultiNest/releases)。若尚无安装包，请按下方开发步骤从源码构建。根据设备选择 Android 通用 APK、Apple 芯片或 Intel Mac 对应的 DMG。Windows x64 ZIP 需在 Windows 构建验证后提供。iOS 通过 Xcode 从源码自签。详见[安装与校验](RELEASING.md)。

**Android 升级提醒**　1.2.0 开始使用独立发行签名。旧调试签名版不能直接覆盖升级。请保留旧应用和数据，确认账号恢复方式后再决定如何切换。不要为了解决签名冲突直接卸载。

## 从 Muse Manager 升级

先保存网页中尚未提交的内容并退出旧版。使用保留原应用标识的 MultiNest 升级，无需卸载或清空数据。首次启动会把已有账号归到 Muse，保留原备注、顺序、选中项、外观和浏览器标识。不要同时运行两个版本。

旧版配置会保留，但新旧客户端共用浏览器数据。新版的增删改不会同步到旧版配置。**移除账号会清理对应的本机浏览器数据，旧配置不能恢复已删除的登录会话。**

## 快速开始

1. 默认平台是 Muse。点平台栏下方的 **＋**，可添加 X、Facebook、抖音、TikTok、小红书，或选择「自定义网站」填写 HTTPS 首页。手机上先点左上角菜单。
2. 选中平台，点 MultiNest 旁的新建账号按钮。输入一个本机备注，同一平台内备注应当唯一。
3. 在网页内完成登录。使用 Muse 邮箱验证码时，在官网输入邮箱，再把收到的验证码填回官网。客户端不提供邮箱收件服务。
4. 点平台图标返回该平台最近使用的账号。点九宫格查看全部账号，可按备注、平台名称或域名搜索。拖动账号左侧的手柄可以排序。
5. 账号右侧的菜单可修改备注或移除账号。平台菜单可移除空平台，至少保留一个平台。侧栏底部可选择跟随系统、浅色或深色，网页是否响应由网站决定。

## 浏览器和版本更新

- 支持文件选择、下载、网页子窗口与复制链接。移动端可按平台选择桌面模式。桌面快捷键包括 Cmd/Ctrl + K 搜索、Cmd/Ctrl + 数字 1–9 切换账号、Cmd/Ctrl + R 刷新、Cmd/Ctrl + Shift + C 复制链接。
- 在平台栏底部点击「关于与更新」。配置了 GitHub 仓库的版本可手动检查正式发布，确认后在系统浏览器打开对应发布页。应用不会自动下载、安装或覆盖本地数据。
- 未指定仓库时只显示版本和配置提示。手动构建可添加 `--dart-define=MULTINEST_REPOSITORY=hrhuang123/MultiNest`。如需使用其他更新来源，请替换为自己信任的仓库。标签发布流程会自动使用当前仓库。

## 网站图标

内置平台使用随应用打包的官方网站图标。自定义网站会从站点根地址和网站指定的图标服务器加载图片并在本机缓存，不使用账号 Cookie。找不到可用图标时显示平台名称的首字。

## 数据和使用边界

- 当前 macOS 本地版本未取得第三方浏览器通行密钥权限。若 Google 无法调起通行密钥，可在网页选择「试试其他方式」。

- 登录数据由本机浏览器引擎保存。重启后会重新打开首页，网站会话仍有效时可以继续使用。临时会话、网页输入和滚动位置不保证跨重启恢复。
- 正常切换会复用已打开的网页。后台页面可能继续联网。系统内存紧张时，应用会释放非当前页面，下次访问需要重新加载。
- 账号隔离覆盖浏览器配置。网络出口仍使用设备网络，当前没有独立 IP、Clash 订阅、云同步或应用锁。能打开客户端的人可能使用未过期的会话。
- 平台模板仅提供网页入口。各网站的登录、验证码、弹窗和媒体兼容性需要分别验证。自定义地址和备注保存在本机偏好设置中，请勿填写密钥或临时登录链接。

## 开发

使用 Flutter 3.38.9、Dart 3.10.8 开发。首次构建前准备目标平台工具链。

```sh
git clone https://github.com/hrhuang123/MultiNest.git
cd MultiNest
flutter pub get --enforce-lockfile
flutter analyze lib test
flutter test
flutter run -d macos
```

| 目标 | 浏览器存储 | 构建条件 |
| --- | --- | --- |
| macOS 14+ | WKWebView 独立持久存储 | Xcode、CocoaPods |
| iOS 17+ | WKWebView 独立持久存储 | Xcode、CocoaPods，真机需签名 |
| Android | AndroidX WebKit 多配置 | JDK 17，系统 WebView 需支持 MULTI_PROFILE |
| Windows | WebView2 独立用户目录 | Visual Studio C++ 桌面工具、NuGet CLI、WebView2 Runtime |

[维护手册](MAINTENANCE.md)包含构建命令、数据迁移规则和各端验收状态。项目暂时保留版权，尚未选定开源许可证，详见[版权说明](COPYRIGHT.md)。
