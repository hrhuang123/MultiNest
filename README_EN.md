# MultiNest

[简体中文](README.md) · [Release guide](RELEASING.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md) · [Maintenance](MAINTENANCE.md) · [Contributing](CONTRIBUTING.md)

MultiNest is a Flutter client for using multiple accounts across websites. Each account gets a separate local browser profile. Choose Muse, X, Facebook, Douyin, TikTok or Xiaohongshu, or add a custom HTTPS home page. The interface currently uses Simplified Chinese.

## Getting started

1. Open the sidebar and press **+** to add a site. Muse is available by default.
2. Select a site and use the add-account button beside MultiNest. Give the profile a local name, then sign in on the website.
3. Click a profile to return to its page. The grid button lists all accounts. Search by name, site or host, and drag the handle to reorder accounts.

Pages stay open during normal switching and can keep using the network. Memory pressure can release background pages. After a restart, each profile opens its home page. Websites control session expiry and can restrict embedded sign-in.

**Upgrading from Muse Manager** — Save unfinished work and quit the old app. Keep the original app identifier and data container. MultiNest preserves existing Muse profile IDs and saves a separate workspace record. Avoid running both versions together. Removing a profile can permanently clear its local browser data.

Profiles share the device network. There is no per-account proxy, cloud sync or app lock. Anyone with access to the client may be able to use signed-in profiles.

Built-in site icons ship with the app. Custom sites use local icon caching and fetch images directly from the site or its declared icon host without profile cookies. The first letter is a fallback. This local macOS build does not have Apple’s browser passkey entitlement for third-party websites.

## Developer builds

Version 1.2.0 is a release candidate. Check [GitHub Releases](https://github.com/hrhuang123/MultiNest/releases) for available builds or [clone the source](https://github.com/hrhuang123/MultiNest) and build locally. The Android APK uses a dedicated signing key. An older debug-signed installation cannot be upgraded in place with this APK. Preserve your data before changing installations. macOS disk images are ad hoc signed and unnotarized. The Windows x64 archive needs WebView2 and the Visual C++ runtime. Build iOS locally in Xcode with your own team.

Use the information button at the bottom of the site rail to check for updates manually. Tag builds use the current GitHub repository. For local builds, pass `--dart-define=MULTINEST_REPOSITORY=hrhuang123/MultiNest`. With no repository configured, the app makes no update requests. Release pages open in the system browser.

File upload, downloads, browser pop-ups, a desktop site preference on mobile, and keyboard shortcuts are available. Downloaded files can remain after profile removal.

## Development

Use Flutter 3.38.9 and Dart 3.10.8. Run `flutter pub get`, `flutter analyze lib test` and `flutter test`. Targets include macOS 14+, iOS 17+, Android with WebView multi-profile support, and Windows with WebView2. See [the build notes](MAINTENANCE.md) for verified targets and limitations.

The project has no open-source license yet. See [copyright and third-party materials](COPYRIGHT.md).
