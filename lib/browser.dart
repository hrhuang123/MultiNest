import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart';
import 'package:path_provider_windows/path_provider_windows.dart';

import 'site.dart';
import 'workspace.dart';

const _channel = MethodChannel('muse/browser');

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
    this.visible = true,
    this.controller,
    this.desktopModeFor,
    this.onToggleDesktopMode,
  });

  final List<Account> accounts;
  final String activeId;
  final Widget? menu;
  final bool visible;
  final BrowserController? controller;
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
              menu: widget.menu,
              active: widget.visible && account.id == widget.activeId,
              controller: widget.controller,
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
    this.active = true,
    this.controller,
    this.desktopMode = false,
    this.onToggleDesktopMode,
  });

  final Account account;
  final Widget? menu;
  final bool active;
  final BrowserController? controller;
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
  late String _host = _url.host;
  bool _loading = true;
  bool _initialized = false;
  Brightness? _brightness;

  @override
  void initState() {
    super.initState();
    _syncController();
    _initialize();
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
        final environment = await WindowsWebViewEnvironment.static().create(
          settings: WebViewEnvironmentSettings(userDataFolder: folder.path),
        );
        if (!mounted) {
          await _release(environment);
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
              url: WebUri(widget.account.site.url.toString()),
            ),
            onWebViewCreated: (c) {
              if (!mounted) return;
              _controller = c;
              _applyAppearance();
              if (!widget.active) _applyActive();
            },
            onLoadStart: (_, url) => _event('loading', url?.toString()),
            onLoadStop: (_, url) => _event('ready', url?.toString()),
            onReceivedError: (_, request, error) {
              if (request.isForMainFrame == true) _event('failure', null);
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

  // The 0.6.0 Windows plugin binds dispose() to the factory's channel.
  // Target the created environment's own ID to release its directory.
  Future<void> _release(WindowsWebViewEnvironment environment) async {
    final channel = MethodChannel(
      'com.pichillilorenzo/flutter_webview_environment_${environment.id}',
    );
    await channel.invokeMethod<void>('dispose');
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
          _host = parsed.host;
        } else {
          _host = location;
        }
      }
      _loading = event == 'loading';
      if (_loading) _error = null;
      if (event == 'failure') _error = '网页加载失败，请检查网络连接。';
    });
  }

  Future<void> _created(int id) async {
    if (!mounted) return;
    final channel = MethodChannel('muse/browser/$id');
    _native = channel;
    channel.setMethodCallHandler(
      (call) async => _event(call.method, call.arguments as String?),
    );
    _applyAppearance();
    if (!widget.active) _applyActive();
    if (widget.onToggleDesktopMode != null) {
      await _applyDesktopMode();
    }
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
    if (command == 'home') {
      _url = widget.account.site.url;
      _host = _url.host;
    }
    try {
      if (!Platform.isWindows) {
        await _native?.invokeMethod<void>(
          command,
          command == 'home' ? widget.account.site.url.toString() : null,
        );
        return;
      }
      final controller = _controller;
      if (controller == null) return;
      switch (command) {
        case 'back':
          await controller.goBack();
        case 'forward':
          await controller.goForward();
        case 'home':
          await controller.loadUrl(
            urlRequest: URLRequest(
              url: WebUri(widget.account.site.url.toString()),
            ),
          );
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
    if (widget.controller?._runner == _command) {
      widget.controller?._runner = null;
      widget.controller?._copier = null;
    }
    _native?.setMethodCallHandler(null);
    _windowsView?.dispose();
    if (_environment != null) unawaited(_release(_environment!));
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

  Widget _button(IconData icon, String label, String action) => IconButton(
    icon: Icon(icon),
    tooltip: label,
    onPressed: _initialized ? () => _command(action) : null,
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 520;
    final desktopToggle = widget.onToggleDesktopMode == null
        ? null
        : IconButton(
            icon: Icon(
              widget.desktopMode
                  ? Icons.desktop_windows_rounded
                  : Icons.smartphone_rounded,
              color: widget.desktopMode ? colors.primary : null,
            ),
            tooltip: widget.desktopMode ? '当前为桌面版，点击切换移动版' : '当前为移动版，点击切换桌面版',
            onPressed: _toggleDesktopMode,
          );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              ?widget.menu,
              _button(Icons.arrow_back_rounded, '后退', 'back'),
              if (!compact)
                _button(Icons.arrow_forward_rounded, '前进', 'forward'),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      widget.account.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      _host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              ?desktopToggle,
              if (!compact)
                IconButton(
                  icon: const Icon(Icons.link_rounded),
                  tooltip: '复制当前链接',
                  onPressed: _copyLink,
                ),
              _button(Icons.refresh_rounded, '刷新', 'reload'),
              if (!compact)
                _button(
                  Icons.home_outlined,
                  '返回 ${widget.account.site.name} 首页',
                  'home',
                )
              else
                PopupMenuButton<String>(
                  tooltip: '更多操作',
                  icon: const Icon(Icons.more_vert_rounded),
                  onSelected: (action) {
                    if (action == 'copy') {
                      _copyLink();
                    } else if (_initialized) {
                      _command(action);
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'copy', child: Text('复制当前链接')),
                    PopupMenuItem(
                      value: 'forward',
                      enabled: _initialized,
                      child: const Text('前进'),
                    ),
                    PopupMenuItem(
                      value: 'home',
                      enabled: _initialized,
                      child: Text('返回 ${widget.account.site.name} 首页'),
                    ),
                  ],
                ),
            ],
          ),
        ),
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
              if (_error != null)
                ColoredBox(
                  color: colors.surface,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.cloud_off_outlined, size: 38),
                        const SizedBox(height: 16),
                        Text(_error!, textAlign: TextAlign.center),
                        TextButton(
                          onPressed: () => _command('home'),
                          child: const Text('重新加载'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
