# MultiNest

[简体中文](README.md) · [Release guide](RELEASING.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [Maintenance](MAINTENANCE.md) · [Contributing](CONTRIBUTING.md)

MultiNest is a Flutter client for using multiple accounts across websites. Each account gets a separate local browser profile. Choose Muse, X, Facebook, Douyin, TikTok or Xiaohongshu, or add a custom HTTPS home page. The interface currently uses Simplified Chinese.

## Getting started

1. Open the sidebar and press **+** to add a site. Muse is available by default.
2. Select a site and use the add-account button beside MultiNest. Give the profile a local name, then sign in on the website.
3. Click a profile to return to its page. The grid button lists all accounts. Search by name, site or host. Hover over a desktop row to drag its handle, or long press a row on mobile to reorder. Select the account name in the browser toolbar to switch accounts.

Pages stay open during normal switching and can keep using the network. Memory pressure can release background pages. After a restart, each profile opens its home page. Websites control session expiry and can restrict embedded sign-in.

**Upgrading from Muse Manager** — Save unfinished work and quit the old app. Keep the original app identifier and data container. MultiNest preserves existing Muse profile IDs and saves a separate workspace record. Avoid running both versions together. Removing a profile can permanently clear its local browser data.

Profiles share the device network. There is no per-account proxy, cloud sync or app lock. Anyone with access to the client may be able to use signed-in profiles.

Built-in site icons ship with the app. Custom sites use local icon caching and fetch images directly from the site or its declared icon host without profile cookies. The first letter is a fallback. This local macOS build does not have Apple’s browser passkey entitlement for third-party websites.

## Version 1.3.0 in development

Use the puzzle icon to fetch the official Immersive Translate userscript, import a local file or an HTTPS URL, or write a script. Scripts start disabled. Select accounts and enable only trusted scripts. Saving changes can refresh affected pages. This experimental userscript runtime implements a subset of GM APIs. Third-party scripts can access page contents and contact external services.

For a one-time LAN transfer, choose sites and profiles on the sender, then review the content and generate a pairing code. Scan the QR code on mobile or paste the invitation, compare the six digits on both devices and approve. Review changes on the receiving device. Configuration is shared by default. Login state can be included explicitly, and updating previously synced labels and ordering is optional. See the [guide in Chinese](EXTENSIONS_AND_SYNC.md). Version 1.2.0 does not include these features.

## Developer builds

Download [MultiNest v1.2.0](https://github.com/hrhuang123/MultiNest/releases/tag/v1.2.0) for Android, macOS or Windows or [clone the source](https://github.com/hrhuang123/MultiNest) and build locally. The Android APK uses a dedicated signing key. An older debug-signed installation cannot be upgraded in place with this APK. Preserve your data before changing installations. macOS disk images are ad hoc signed and unnotarized. The Windows x64 archive needs WebView2 and the Visual C++ runtime. Build iOS locally in Xcode with your own team.

Open Settings and choose About and updates at the bottom of the site rail to check for updates manually. Tag builds use the current GitHub repository. For local builds, pass `--dart-define=MULTINEST_REPOSITORY=hrhuang123/MultiNest`. With no repository configured, the app makes no update requests. Release pages open in the system browser.

File upload, downloads, browser pop-ups, a desktop site preference on mobile, and keyboard shortcuts are available. Downloaded files can remain after profile removal.

## Development

Use Flutter 3.38.9 and Dart 3.10.8. Run `flutter pub get`, `flutter analyze lib test` and `flutter test`. Targets include macOS 14+, iOS 17+, Android with WebView multi-profile support, and Windows with WebView2. See [the build notes](MAINTENANCE.md) for verified targets and limitations.

The project has no open-source license yet. See [copyright and third-party materials](COPYRIGHT.md).
