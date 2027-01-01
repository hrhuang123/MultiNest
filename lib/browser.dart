import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart';
import 'package:path_provider_windows/path_provider_windows.dart';

import 'session_sync.dart';
import 'site.dart';
import 'site_icon.dart';
import 'scripts.dart';
import 'script_session.dart';
import 'ui.dart';
import 'workspace.dart';

const _channel = MethodChannel('muse/browser');

const _readLocalStorageJs =
    '(function(){try{var o={};var n=window.localStorage.length;'
    'for(var i=0;i<n;i++){var k=window.localStorage.key(i);if(k!==null){'
    'var v=window.localStorage.getItem(k);'
    'if(typeof v==="string"&&v.length<=131072){o[k]=v;}}}'
    'return JSON.stringify({origin:window.location.origin,entries:o});'
    '}catch(_){return null;}})();';

({String origin, Map<String, String> entries})? _parseStorageJsResult(
  Object? raw,
) {
  if (raw == null) return null;
  Object? decoded = raw;
  if (decoded is String) {
    if (decoded.isEmpty || decoded == 'null') return null;
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      return null;
    }
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        return null;
      }
    }
  }
  if (decoded is! Map) return null;
  final origin = AccountSession.normalizeHttpsOrigin(
    decoded['origin'] as String?,
  );
  if (origin == null || decoded['entries'] is! Map) return null;
  final entries = <String, String>{};
  for (final e in (decoded['entries'] as Map).entries) {
    if (e.key is String && e.value is String) {
      entries[e.key as String] = e.value as String;
    }
  }
  return (origin: origin, entries: entries);
}

Future<void> _releaseWindowsEnvironment(
  WindowsWebViewEnvironment environment,
) async {
  final channel = MethodChannel(
    'com.pichillilorenzo/flutter_webview_environment_${environment.id}',
  );
  await channel.invokeMethod<void>('dispose');
}

Future<List<SyncedCookie>> _exportWindowsCookies(
  PlatformInAppWebViewController controller,
) async {
  dynamic raw;
  try {
    raw = await controller.callDevToolsProtocolMethod(
      methodName: 'Storage.getCookies',
      parameters: const {},
    );
  } catch (_) {
    try {
      raw = await controller.callDevToolsProtocolMethod(
        methodName: 'Network.getAllCookies',
        parameters: const {},
      );
    } catch (_) {
      return const [];
    }
  }
  final map = raw is String ? jsonDecode(raw) : raw;
  if (map is! Map || map['cookies'] is! List) return const [];
  final out = <SyncedCookie>[];
  for (final row in map['cookies'] as List) {
    if (row is! Map) continue;
    final exp = row['expires'];
    final parsed = SyncedCookie.tryParse({
      'name': row['name'],
      'value': row['value'],
      'domain': row['domain'],
      'path': row['path'],
      'expires': (exp is num && exp > 0) ? exp : null,
      'secure': row['secure'] == true,
      'httpOnly': row['httpOnly'] == true,
      'sameSite': row['sameSite'],
    });
    if (parsed != null && !parsed.isExpired) out.add(parsed);
  }
  return out;
}

Future<bool> _windowsHasSession(String accountId) async {
  try {
    final dir = await _windowsDirectory(accountId);
    if (!await dir.exists()) return false;
    final eb = Directory('${dir.path}/EBWebView');
    if (await eb.exists()) return true;
    return await dir.list().isEmpty == false;
  } catch (_) {
    return false;
  }
}

Future<AccountSession?> _exportWindowsOffscreen(
  Account account,
  List<String> origins,
) async {
  final folder = await _windowsDirectory(account.id);
  if (!await folder.exists()) return null;
  WindowsWebViewEnvironment? environment;
  WindowsHeadlessInAppWebView? headless;
  try {
    environment = await WindowsWebViewEnvironment.static().create(
      settings: WebViewEnvironmentSettings(userDataFolder: folder.path),
    );
    final created = Completer<PlatformInAppWebViewController>();
    var loadDone = Completer<void>();
    headless = WindowsHeadlessInAppWebView(
      WindowsHeadlessInAppWebViewCreationParams(
        webViewEnvironment: environment,
        initialUrlRequest: URLRequest(url: WebUri('about:blank')),
        onWebViewCreated: (c) {
          if (!created.isCompleted) created.complete(c);
        },
        onLoadStop: (_, url) {
          if (!loadDone.isCompleted && url?.scheme == 'https') {
            loadDone.complete();
          }
        },
        onReceivedError: (_, request, error) {
          if (request.isForMainFrame == true && !loadDone.isCompleted) {
            loadDone.complete();
          }
        },
      ),
    );
    await headless.run();
    final controller = await created.future.timeout(const Duration(seconds: 8));
    final cookies = await _exportWindowsCookies(controller);
    final storage = <String, Map<String, String>>{};
    for (final origin in origins) {
      loadDone = Completer<void>();
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri(origin)));
      try {
        await loadDone.future.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        // Best-effort capture even if subresources are still loading.
      }
      final raw = await controller.evaluateJavascript(
        source: _readLocalStorageJs,
      );
      final parsed = _parseStorageJsResult(raw);
      if (parsed != null && parsed.entries.isNotEmpty) {
        storage[parsed.origin] = parsed.entries;
      }
    }
    final session = AccountSession(
      syncId: account.syncId,
      cookies: cookies,
      localStorage: AccountSession.sanitizeLocalStorage(storage),
      lastOrigin: origins.isNotEmpty ? origins.first : account.site.url.origin,
      capturedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    return session.isEmpty ? null : session;
  } catch (_) {
    return null;
  } finally {
    try {
      await headless?.dispose();
    } catch (_) {}
    if (environment != null) {
      try {
        await _releaseWindowsEnvironment(environment);
      } catch (_) {}
    }
  }
}

/// Registers platform-specific session hooks (Windows WebView2 offscreen export
/// and profile probing). Safe to call once on app startup.
void initSessionBridge() {
  if (Platform.isWindows) {
    SessionBridge.instance.windowsSessionProber = _windowsHasSession;
    SessionBridge.instance.windowsOffscreenExporter = _exportWindowsOffscreen;
  }
}

class BrowserController {
  Future<void> Function(String command)? _runner;
  Future<void> Function()? _copier;

  Future<void> run(String command) => _runner?.call(command) ?? Future.value();
  Future<void> copyLink() => _copier?.call() ?? Future.value();
}

Future<Directory> _windowsDirectory(String id) async {
  if (!Account.validId(id)) throw const FormatException();
  final root = await PathProviderWindows().getApplicationSupportPath();
  if (root == null) throw const FileSystemException();
  return Directory('$root/Profiles/$id');
}

Future<void> deleteBrowserData(String id) async {
  await SessionBridge.instance.clearAccount(id);
  if (Platform.isWindows) {
    final directory = await _windowsDirectory(id);
    if (await directory.exists()) await directory.delete(recursive: true);
  } else {
    try {
      await _channel.invokeMethod<void>('delete', id);
    } on PlatformException catch (e) {
      if (e.code != 'busy') rethrow;
      // The platform view can outlive Flutter's final frame briefly.
      await Future<void>.delayed(const Duration(milliseconds: 450));
      await _channel.invokeMethod<void>('delete', id);
    }
  }
}

/// Keep only pages visited during this run. Profile data lives independently
/// of these views, so releasing a page never logs the account out explicitly.
class AccountBrowsers extends StatefulWidget {
  const AccountBrowsers({
    super.key,
    required this.accounts,
    required this.activeId,
    required this.menu,
    this.scripts,
    this.visible = true,
    this.controller,
    this.onSwitchAccount,
    this.desktopModeFor,
    this.onToggleDesktopMode,
  });

  final List<Account> accounts;
  final String activeId;
  final Widget? menu;
  final ScriptStore? scripts;
  final bool visible;
  final BrowserController? controller;
  final VoidCallback? onSwitchAccount;
  final bool Function(Site site)? desktopModeFor;
  final Future<void> Function(Site site, bool enabled)? onToggleDesktopMode;

  @override
  State<AccountBrowsers> createState() => _AccountBrowsersState();
}

class _AccountBrowsersState extends State<AccountBrowsers>
    with WidgetsBindingObserver {
  final _openIds = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _openIds.add(widget.activeId);
  }

  @override
  void didUpdateWidget(AccountBrowsers oldWidget) {
    super.didUpdateWidget(oldWidget);
    _openIds
      ..retainAll(widget.accounts.map((a) => a.id))
      ..add(widget.activeId);
  }

  @override
  void didHaveMemoryPressure() {
    if (_openIds.length > 1) {
      setState(() => _openIds.retainAll([widget.activeId]));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      for (final account in widget.accounts)
        if (_openIds.contains(account.id))
          // Key the direct child so removing a preceding account never
          // transfers its native browser or navigation history to a neighbor.
          Visibility(
            key: ValueKey(account.id),
            visible: account.id == widget.activeId,
            maintainState: true,
            child: Browser(
              account: account,
              scripts: widget.scripts,
              menu: widget.menu,
              active: widget.visible && account.id == widget.activeId,
              controller: widget.controller,
              onSwitchAccount: widget.onSwitchAccount,
              desktopMode: widget.desktopModeFor?.call(account.site) ?? false,
              onToggleDesktopMode: widget.onToggleDesktopMode == null
                  ? null
                  : (enabled) =>
                        widget.onToggleDesktopMode!(account.site, enabled),
            ),
          ),
    ],
  );
}

class Browser extends StatefulWidget {
  const Browser({
    super.key,
    required this.account,
    required this.menu,
    this.scripts,
    this.active = true,
    this.controller,
    this.onSwitchAccount,
    this.desktopMode = false,
    this.onToggleDesktopMode,
  });

  final Account account;
  final Widget? menu;
  final ScriptStore? scripts;
  final bool active;
  final BrowserController? controller;
  final VoidCallback? onSwitchAccount;
  final bool desktopMode;
  final Future<void> Function(bool enabled)? onToggleDesktopMode;

  @override
  State<Browser> createState() => _BrowserState();
}

class _BrowserState extends State<Browser> {
  MethodChannel? _native;
  WindowsWebViewEnvironment? _environment;
  WindowsInAppWebViewWidget? _windowsView;
  PlatformInAppWebViewController? _controller;
  String? _error;
  late Uri _url = widget.account.site.url;
  String get _host => _url.host;
  bool _loading = true;
  bool _initialized = false;
  bool _canGoBack = false;
  bool _canGoForward = false;
  int _historyRevision = 0;
  Uri? _failedUrl;
  Brightness? _brightness;
  ScriptSession? _scripts;
  String _revision = '';
  LiveBrowserHandle? _liveHandle;
  final _windowsStorageScriptIds = <String, String>{};
  String _currentRevision() =>
      _scripts?.active.map((s) => '${s.id}:${s.digest}').join(',') ?? '';
  Future<bool> _evaluate(String source) async {
    if (Platform.isWindows) {
      final result = await _controller?.evaluateJavascript(source: source);
      return result == true || result == 'true';
    }
    return await _native?.invokeMethod<bool>('script', source) ?? false;
  }

  Future<void> _setScriptSite() async {
    if (!Platform.isAndroid) return;
    await _native?.invokeMethod<void>(
      'scriptSite',
      _revision.isEmpty ? null : widget.account.site.url.origin,
    );
  }

  void _scriptsChanged() async {
    final revision = _currentRevision();
    if (_revision == revision) return;
    _revision = revision;
    _scripts?.clear();
    if (mounted) setState(() {});
    if (_initialized) {
      await _setScriptSite();
      if (!mounted) return;
      unawaited(_command(Platform.isWindows ? 'reload' : 'reloadScripts'));
    }
  }

  void _navigating() {
    _scripts?.clear();
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _liveHandle = LiveBrowserHandle(
      currentOrigin: () => _url.scheme == 'https' ? _url.origin : null,
      readLocalStorage: _readCurrentLocalStorage,
      exportWindowsCookies: Platform.isWindows ? _readWindowsCookies : null,
      onSessionUpdated: _applyLiveSessionUpdate,
    );
    SessionBridge.instance.registerLive(widget.account.id, _liveHandle!);
    if (widget.scripts != null) {
      _scripts = ScriptSession(widget.account, widget.scripts!, _evaluate, () {
        if (mounted) setState(() {});
      });
      _revision = _currentRevision();
      widget.scripts!.addListener(_scriptsChanged);
    }
    _syncController();
    _initialize();
  }

  Future<({String origin, Map<String, String> entries})?>
  _readCurrentLocalStorage() async {
    try {
      if (Platform.isWindows) {
        final raw = await _controller?.evaluateJavascript(
          source: _readLocalStorageJs,
        );
        return _parseStorageJsResult(raw);
      }
      final res = await _native?.invokeMethod<Map<Object?, Object?>>(
        'readLocalStorage',
      );
      if (res == null) return null;
      final origin = AccountSession.normalizeHttpsOrigin(
        res['origin'] as String?,
      );
      if (origin == null || res['entries'] is! Map) return null;
      final entries = <String, String>{};
      for (final e in (res['entries'] as Map).entries) {
        if (e.key is String && e.value is String) {
          entries[e.key as String] = e.value as String;
        }
      }
      return (origin: origin, entries: entries);
    } catch (_) {
      return null;
    }
  }

  Future<List<SyncedCookie>> _readWindowsCookies() async {
    final c = _controller;
    if (c == null) return const [];
    return _exportWindowsCookies(c);
  }

  Future<void> _installPendingNativeStorage() async {
    final pending = await (await SessionBridge.instance.store())?.readPending(
      widget.account.id,
    );
    if (pending == null || pending.session.localStorage.isEmpty) return;
    final scripts = <String, String>{
      for (final entry in pending.session.localStorage.entries)
        entry.key: buildLocalStorageInjectionScript(entry.key, entry.value),
    };
    await _native?.invokeMethod<void>('setPendingLocalStorage', scripts);
  }

  Future<void> _hydrateWindowsController(
    PlatformInAppWebViewController c,
    AccountSession session, {
    required bool includeCookies,
  }) async {
    if (includeCookies && session.cookies.isNotEmpty) {
      try {
        await c.callDevToolsProtocolMethod(
          methodName: 'Network.setCookies',
          parameters: {
            'cookies': [for (final ck in session.cookies) ck.toCdpMap()],
          },
        );
      } catch (_) {}
    }
    for (final entry in session.localStorage.entries) {
      try {
        final res = await c.callDevToolsProtocolMethod(
          methodName: 'Page.addScriptToEvaluateOnNewDocument',
          parameters: {
            'source': buildLocalStorageInjectionScript(entry.key, entry.value),
          },
        );
        final map = res is String ? jsonDecode(res) : res;
        final id = map is Map ? map['identifier'] : null;
        if (id is String && id.isNotEmpty) {
          _windowsStorageScriptIds[entry.key] = id;
        }
      } catch (_) {}
    }
    final store = await SessionBridge.instance.store();
    if (store != null) {
      if (session.localStorage.isEmpty) {
        await store.clearPending(widget.account.id);
      } else if (includeCookies) {
        await store.savePending(
          widget.account.id,
          session,
          includeCookies: false,
        );
      }
    }
  }

  Future<void> _applyLiveSessionUpdate(AccountSession session) async {
    if (!_initialized || !mounted) return;
    if (Platform.isWindows) {
      final c = _controller;
      if (c == null) return;
      await _hydrateWindowsController(c, session, includeCookies: true);
      if (mounted) await _command('home');
      return;
    }
    await _installPendingNativeStorage();
    if (mounted) await _command('home');
  }

  @override
  void didUpdateWidget(Browser oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncController();
    if (oldWidget.active != widget.active) {
      _applyActive();
    }
    if (oldWidget.desktopMode != widget.desktopMode) {
      _syncDesktopModeAndReload();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = Theme.of(context).brightness;
    if (_brightness != current) {
      _brightness = current;
      _applyAppearance();
    }
  }

  void _syncController() {
    final controller = widget.controller;
    if (controller == null) return;
    if (widget.active) {
      controller._runner = _command;
      controller._copier = _copyLink;
    } else if (controller._runner == _command) {
      controller._runner = null;
      controller._copier = null;
    }
  }

  Future<void> _applyAppearance() async {
    try {
      if (Platform.isWindows) {
        await _controller?.callDevToolsProtocolMethod(
          methodName: 'Emulation.setEmulatedMedia',
          parameters: {
            'features': [
              {'name': 'prefers-color-scheme', 'value': _brightness?.name},
            ],
          },
        );
      } else {
        await _native?.invokeMethod<void>('appearance', _brightness?.name);
      }
    } on PlatformException {
      // Older engines may only honor the OS color scheme.
    }
  }

  Future<void> _applyActive() async {
    try {
      if (Platform.isWindows) {
        if (!widget.active) {
          await _controller?.evaluateJavascript(
            source:
                "document.querySelectorAll('video,audio').forEach(function(m){m.pause();});",
          );
        }
        await _controller?.callDevToolsProtocolMethod(
          methodName: 'Page.setWebLifecycleState',
          parameters: {'state': widget.active ? 'active' : 'frozen'},
        );
      } else {
        await _native?.invokeMethod<void>('active', widget.active);
      }
    } on Exception {
      // Ignore engines that do not expose lifecycle suspension.
    }
  }

  Future<void> _applyDesktopMode() async {
    if (Platform.isWindows) return;
    try {
      await _native?.invokeMethod<void>('desktopMode', widget.desktopMode);
    } on Exception {
      // Ignore if the native engine is not ready or does not support it.
    }
  }

  Future<void> _syncDesktopModeAndReload() async {
    await _applyDesktopMode();
    if (!mounted || !_initialized) return;
    // Leave mobile-only subdomains (e.g. m.douyin.com) when switching to desktop.
    final switchedOffMobileHost =
        widget.desktopMode && _host != widget.account.site.url.host;
    await _command(switchedOffMobileHost ? 'home' : 'reload');
  }

  Future<void> _toggleDesktopMode() async {
    final next = !widget.desktopMode;
    await widget.onToggleDesktopMode?.call(next);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(next ? '已切换为桌面版网页。' : '已切换为移动版网页。')),
      );
  }

  Future<void> _initialize() async {
    try {
      if (Platform.isWindows) {
        final folder = await _windowsDirectory(widget.account.id);
        await folder.create(recursive: true);
        final pending = await (await SessionBridge.instance.store())
            ?.readPending(widget.account.id);
        final needsHydration = pending != null && !pending.session.isEmpty;
        final environment = await WindowsWebViewEnvironment.static().create(
          settings: WebViewEnvironmentSettings(userDataFolder: folder.path),
        );
        if (!mounted) {
          await _releaseWindowsEnvironment(environment);
          return;
        }
        _environment = environment;
        _windowsView = WindowsInAppWebViewWidget(
          WindowsInAppWebViewWidgetCreationParams(
            webViewEnvironment: environment,
            initialSettings: InAppWebViewSettings(
              javaScriptCanOpenWindowsAutomatically: true,
            ),
            initialUrlRequest: URLRequest(
              url: WebUri(
                needsHydration
                    ? 'about:blank'
                    : widget.account.site.url.toString(),
              ),
            ),
            onWebViewCreated: (c) async {
              if (!mounted) return;
              _controller = c;
              c.addJavaScriptHandler(
                handlerName: 'multiNest',
                callback: (args) async {
                  if (args.length != 1 || args.first is! String) return '{}';
                  return await _scripts?.message(args.first) ?? '{}';
                },
              );
              _applyAppearance();
              if (!widget.active) _applyActive();
              if (needsHydration) {
                await _hydrateWindowsController(
                  c,
                  pending.session,
                  includeCookies: pending.includeCookies,
                );
                if (mounted) {
                  await c.loadUrl(
                    urlRequest: URLRequest(
                      url: WebUri(widget.account.site.url.toString()),
                    ),
                  );
                }
              }
            },
            onLoadStart: (_, url) {
              _navigating();
              _event('loading', url?.toString());
            },
            onUpdateVisitedHistory: (_, url, _) {
              _updateHistoryLocation(url?.toString());
              unawaited(_readWindowsHistory());
            },
            onLoadStop: (_, url) {
              final loc = url?.toString();
              _event('ready', loc);
              unawaited(_readWindowsHistory());
              final origin = AccountSession.normalizeHttpsOrigin(loc);
              if (origin != null) {
                final scriptId = _windowsStorageScriptIds.remove(origin);
                if (scriptId != null) {
                  unawaited(
                    _controller?.callDevToolsProtocolMethod(
                      methodName: 'Page.removeScriptToEvaluateOnNewDocument',
                      parameters: {'identifier': scriptId},
                    ),
                  );
                  unawaited(
                    SessionBridge.instance.store().then(
                      (s) => s?.markOriginHydrated(widget.account.id, origin),
                    ),
                  );
                }
              }
              unawaited(_scripts?.document(loc));
            },
            onReceivedError: (_, request, error) {
              if (request.isForMainFrame == true) {
                _event('failure', request.url.toString());
                unawaited(_readWindowsHistory());
              }
            },
            shouldOverrideUrlLoading: (_, action) async {
              final uri = action.request.url;
              final scheme = uri?.scheme.toLowerCase();
              if (scheme == 'https' ||
                  scheme == 'blob' ||
                  uri?.toString() == 'about:blank') {
                return NavigationActionPolicy.ALLOW;
              }
              return NavigationActionPolicy.CANCEL;
            },
          ),
        );
      } else {
        await _channel.invokeMethod<void>('check');
      }
      if (mounted) setState(() => _initialized = true);
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is PlatformException && e.code == 'unsupported'
            ? e.message
            : Platform.isWindows
            ? '无法打开浏览器，请检查 WebView2 运行时。'
            : '无法打开独立浏览器。';
      });
    }
  }

  Future<void> _readWindowsHistory() async {
    final controller = _controller;
    if (controller == null || !mounted) return;
    final revision = ++_historyRevision;
    try {
      final state = await Future.wait([
        controller.canGoBack(),
        controller.canGoForward(),
      ]);
      if (revision == _historyRevision) _updateHistory(state[0], state[1]);
    } on Exception {
      // A view may have closed during a navigation.
    }
  }

  void _updateHistory(bool back, bool forward) {
    if (!mounted || (_canGoBack == back && _canGoForward == forward)) return;
    setState(() {
      _canGoBack = back;
      _canGoForward = forward;
    });
  }

  // A pushState navigation can change the current link without a page load.
  void _updateHistoryLocation(String? location) {
    if (_error != null || location == null || location == _url.toString()) {
      return;
    }
    _event('history', location);
  }

  void _event(String event, String? location) {
    if (!mounted) return;
    setState(() {
      if (location != null && location.isNotEmpty) {
        final parsed = Uri.tryParse(location);
        if (parsed != null &&
            parsed.scheme == 'https' &&
            parsed.host.isNotEmpty) {
          _url = parsed;
          unawaited(
            SessionBridge.instance.recordVisitedUrl(
              widget.account.id,
              parsed.toString(),
            ),
          );
        }
      }
      if (event == 'history') return;
      _loading = event == 'loading';
      if (_loading) {
        _error = null;
        _failedUrl = null;
      }
      if (event == 'failure') {
        _error = '网页加载失败，请检查网络连接。';
        _failedUrl = Site.parseUrl(location ?? _url.toString());
      }
    });
  }

  Future<void> _created(int id) async {
    if (!mounted) return;
    final channel = MethodChannel('muse/browser/$id');
    _native = channel;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'scriptMessage') {
        return await _scripts?.message(call.arguments as String) ?? '{}';
      }
      if (call.method == 'history') {
        final state = call.arguments as Map;
        _updateHistory(state['back'] == true, state['forward'] == true);
        _updateHistoryLocation(state['url'] as String?);
        return null;
      }
      if (call.method == 'storageHydrated') {
        final origin = call.arguments as String?;
        if (origin != null) {
          unawaited(
            SessionBridge.instance.store().then(
              (s) => s?.markOriginHydrated(widget.account.id, origin),
            ),
          );
        }
        return null;
      }
      if (call.method == 'navigating') {
        _navigating();
        return null;
      }
      if (call.method == 'document') {
        unawaited(_scripts?.document(call.arguments as String?));
        return null;
      }
      _event(call.method, call.arguments as String?);
      return null;
    });
    _applyAppearance();
    if (!widget.active) _applyActive();
    if (widget.onToggleDesktopMode != null) {
      await _applyDesktopMode();
    }
    await _setScriptSite();
    await _installPendingNativeStorage();
    if (!mounted) return;
    _command('home');
  }

  Future<void> _command(String command) async {
    if (!_initialized) {
      setState(() {
        _loading = true;
        _error = null;
      });
      await _initialize();
      return;
    }
    // A failed provisional load may leave the previous page in the WebView.
    // Retry the attempted URL, keeping normal refreshes native.
    final target = switch (command) {
      'home' => widget.account.site.url,
      'reload' => _failedUrl,
      _ => null,
    };
    try {
      if (!Platform.isWindows) {
        await _native?.invokeMethod<void>(command, target?.toString());
        return;
      }
      final controller = _controller;
      if (controller == null) return;
      if (target != null) {
        await controller.loadUrl(
          urlRequest: URLRequest(url: WebUri(target.toString())),
        );
        return;
      }
      switch (command) {
        case 'back':
          await controller.goBack();
        case 'forward':
          await controller.goForward();
        case 'reload':
          await controller.reload();
      }
    } on Exception {
      _event('failure', null);
    }
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _url.toString()));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已复制当前网页链接。')));
  }

  @override
  void dispose() {
    if (_liveHandle != null) {
      SessionBridge.instance.unregisterLive(widget.account.id, _liveHandle!);
    }
    if (widget.controller?._runner == _command) {
      widget.controller?._runner = null;
      widget.controller?._copier = null;
    }
    widget.scripts?.removeListener(_scriptsChanged);
    _scripts?.clear();
    _native?.setMethodCallHandler(null);
    _windowsView?.dispose();
    if (_environment != null) {
      unawaited(_releaseWindowsEnvironment(_environment!));
    }
    super.dispose();
  }

  Widget _view(BuildContext context) {
    final id = widget.account.id;
    const codec = StandardMessageCodec();
    if (Platform.isWindows) return _windowsView!.build(context);
    if (Platform.isMacOS) {
      return AppKitView(
        viewType: _channel.name,
        creationParams: id,
        creationParamsCodec: codec,
        onPlatformViewCreated: _created,
      );
    }
    if (Platform.isIOS) {
      return UiKitView(
        viewType: _channel.name,
        creationParams: id,
        creationParamsCodec: codec,
        onPlatformViewCreated: _created,
      );
    }
    return AndroidView(
      viewType: _channel.name,
      creationParams: id,
      creationParamsCodec: codec,
      onPlatformViewCreated: _created,
    );
  }

  VoidCallback? _navigation(String action) {
    if (!_initialized ||
        (action == 'back' && !_canGoBack) ||
        (action == 'forward' && !_canGoForward)) {
      return null;
    }
    return () => _command(action);
  }

  Widget _accountButton(ColorScheme colors, double width) {
    final onSwitch = widget.onSwitchAccount;
    final showIcon = width >= 360;
    final showArrow = onSwitch != null && width >= 220;
    final label = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (showIcon) ...[
          SiteIcon(widget.account.site, size: 24),
          const SizedBox(width: 8),
        ],
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: showIcon
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              AccountLabel(
                widget.account.name,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              AccountLabel(
                _host,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
            ],
          ),
        ),
        if (showArrow) ...[
          const SizedBox(width: 4),
          const Icon(Icons.expand_more_rounded, size: 18),
        ],
      ],
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380, minHeight: 48),
        child: onSwitch == null
            ? label
            : Semantics(
                button: true,
                hint: '切换账号',
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: onSwitch,
                  child: Tooltip(
                    message: '${widget.account.name}\n$_host',
                    excludeFromSemantics: true,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: label,
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  PopupMenuItem<VoidCallback> _menuItem(String title, VoidCallback? action) =>
      PopupMenuItem(enabled: action != null, value: action, child: Text(title));

  List<PopupMenuEntry<VoidCallback>> _scriptItems() {
    final scripts = _scripts!;
    return [
      for (final script in scripts.active)
        PopupMenuItem(
          enabled: false,
          child: Text(
            scripts.errors.contains(script.name)
                ? '加载失败 · ${script.name}'
                : script.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      for (final item in scripts.menu)
        _menuItem(item.label, () => _evaluate(item.command)),
    ];
  }

  Widget _toolbar(BuildContext context, BoxConstraints constraints) {
    final colors = Theme.of(context).colorScheme;
    final width = constraints.maxWidth;
    final narrow = width < 440;
    final compact = width < 560;
    final showBack = width >= 280;
    final hasScripts = _scripts?.active.isNotEmpty == true;
    final scriptError = _scripts?.errors.isNotEmpty == true;
    final homeLabel = '返回 ${widget.account.site.name} 首页';
    final modeLabel = widget.desktopMode ? '切换为移动版' : '切换为桌面版';

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: narrow ? 4 : 8, vertical: 6),
      child: Row(
        children: [
          ?widget.menu,
          if (showBack)
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: '后退',
              onPressed: _navigation('back'),
            ),
          if (!compact)
            IconButton(
              icon: const Icon(Icons.arrow_forward_rounded),
              tooltip: '前进',
              onPressed: _navigation('forward'),
            ),
          Expanded(child: _accountButton(colors, width)),
          if (!compact && hasScripts)
            PopupMenuButton<VoidCallback>(
              tooltip: '脚本命令',
              icon: Icon(
                Icons.extension_outlined,
                color: scriptError ? colors.error : null,
              ),
              itemBuilder: (_) => _scriptItems(),
              onSelected: (action) => action(),
            ),
          if (!compact && widget.onToggleDesktopMode != null)
            IconButton(
              icon: Icon(
                widget.desktopMode
                    ? Icons.desktop_windows_rounded
                    : Icons.smartphone_rounded,
                color: widget.desktopMode ? colors.primary : null,
              ),
              tooltip: modeLabel,
              onPressed: _toggleDesktopMode,
            ),
          if (!narrow) ...[
            IconButton(
              icon: const Icon(Icons.link_rounded),
              tooltip: '复制当前链接',
              onPressed: _copyLink,
            ),
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: '刷新',
              onPressed: _navigation('reload'),
            ),
          ],
          if (!compact)
            IconButton(
              icon: const Icon(Icons.home_outlined),
              tooltip: homeLabel,
              onPressed: _navigation('home'),
            )
          else
            PopupMenuButton<VoidCallback>(
              tooltip: '更多操作',
              icon: Badge(
                isLabelVisible: scriptError,
                child: const Icon(Icons.more_vert_rounded),
              ),
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                if (!showBack) _menuItem('后退', _navigation('back')),
                _menuItem('前进', _navigation('forward')),
                if (narrow) ...[
                  _menuItem('刷新', _navigation('reload')),
                  _menuItem('复制当前链接', _copyLink),
                ],
                _menuItem(homeLabel, _navigation('home')),
                if (widget.onToggleDesktopMode != null)
                  _menuItem(modeLabel, _toggleDesktopMode),
                if (hasScripts) ...[
                  const PopupMenuDivider(),
                  _menuItem('脚本命令', null),
                  ..._scriptItems(),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _errorPage(ColorScheme colors) => ColoredBox(
    color: colors.surface,
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _initialized ? Icons.cloud_off_outlined : Icons.web_asset_off,
              size: 38,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => _command('reload'),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(_initialized ? '重试当前页' : '重试'),
                ),
                if (_initialized)
                  OutlinedButton(
                    onPressed: () => _command('home'),
                    child: const Text('返回平台首页'),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        LayoutBuilder(builder: _toolbar),
        SizedBox(
          height: 2,
          child: _loading
              ? const LinearProgressIndicator()
              : const Divider(height: 1),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_initialized) _view(context),
              if (_error != null) _errorPage(colors),
            ],
          ),
        ),
      ],
    );
  }
}
