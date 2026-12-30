import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'browser.dart';
import 'site.dart';
import 'site_picker.dart';
import 'site_icon.dart';
import 'workspace.dart';
import 'updates.dart';

class Home extends StatefulWidget {
  const Home({super.key, required this.workspace});
  final Workspace workspace;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  Workspace get workspace => widget.workspace;
  final _scaffold = GlobalKey<ScaffoldState>();

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<bool> _persist(Future<bool> change) async {
    try {
      if (await change) return true;
    } on Exception {
      // Leave the user's current selection intact for this session.
    }
    _message('本次更改未能保存到设备。');
    return false;
  }

  Future<void> _edit([Account? account]) async {
    _scaffold.currentState?.closeDrawer();
    final site = account?.site ?? _site;
    var draft = account?.name ?? '';
    final form = GlobalKey<FormState>();
    final name = await showDialog<String>(
      context: context,
      builder: (context) {
        void save() {
          if (form.currentState!.validate()) {
            Navigator.pop(context, draft.trim());
          }
        }

        return AlertDialog(
          title: Text(account == null ? '添加账号' : '修改备注'),
          scrollable: true,
          content: SizedBox(
            width: 340,
            child: Form(
              key: form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (account == null) ...[
                    Text('备注仅保存在本机。请在 ${site.url.host} 网页完成登录。'),
                    const SizedBox(height: 22),
                  ],
                  TextFormField(
                    autofocus: true,
                    maxLength: 48,
                    initialValue: draft,
                    decoration: const InputDecoration(
                      labelText: '账号备注',
                      hintText: '例如 工作账号',
                    ),
                    onChanged: (v) => draft = v,
                    onFieldSubmitted: (_) => save(),
                    validator: (value) {
                      final text = value!.trim();
                      if (text.isEmpty) return '请输入账号备注';
                      if (workspace.accounts.any(
                        (a) => a != account && a.site == site && a.name == text,
                      )) {
                        return '该备注已存在';
                      }
                      return null;
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: save,
              child: Text(account == null ? '打开 ${site.name}' : '保存'),
            ),
          ],
        );
      },
    );
    if (name == null || !mounted) return;
    if (account == null) {
      setState(() {
        _empty = null;
        _search.clear();
      });
    }
    await _persist(
      account == null
          ? workspace.add(name, site: site)
          : workspace.rename(account, name),
    );
  }

  Future<void> _remove(Account account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除账号？'),
        content: Text(
          '将从此设备移除「${account.name}」并清理它的浏览器数据。${account.site.name} 官网账号会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (!await _persist(workspace.remove(account))) return;
    await WidgetsBinding.instance.endOfFrame;
    await workspace.cleanUp(deleteBrowserData);
    if (workspace.pendingRemoval.contains(account.id)) {
      _message('账号已移除。浏览器数据暂时被占用，下次启动会重试清理。');
    }
  }

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _browser = BrowserController();
  Site? _empty;
  bool _all = false;
  bool _collapsed = false;
  Site get _site => _empty ?? workspace.active?.site ?? workspace.sites.first;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<Account> _visibleAccounts() {
    final query = _search.text.trim().toLowerCase();
    return workspace.accounts
        .where(
          (a) =>
              (_all || a.site == _site) &&
              '${a.name} ${a.site.name} ${a.site.url.host}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
  }

  void _focusSearch() {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    if (wide) {
      if (_collapsed) setState(() => _collapsed = false);
    } else {
      _scaffold.currentState?.openDrawer();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _selectByIndex(int index) {
    final list = _visibleAccounts();
    if (index < 0 || index >= list.length) return;
    setState(() => _empty = null);
    workspace.select(list[index]);
    _scaffold.currentState?.closeDrawer();
  }

  void _openSite(Site? site) {
    final account = site == null ? workspace.active : workspace.lastFor(site);
    setState(() {
      _search.clear();
      _empty = account == null ? site : null;
      _all = site == null;
    });
    if (account != null && workspace.active != account) {
      workspace.select(account);
    }
  }

  Future<void> _addSite() async {
    final site = await pickSite(context, workspace);
    if (site == null || !mounted) return;
    workspace.addSite(site);
    _openSite(site);
    _scaffold.currentState?.closeDrawer();
  }

  Future<void> _removeSite() async {
    final site = _site;
    if (workspace.accounts.any((a) => a.site == site)) {
      _message('该平台仍有账号，请先移除相关账号。');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('移除「${site.name}」？'),
        content: Text(site.url.toString()),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    workspace.removeSite(site);
    _openSite(workspace.active?.site ?? workspace.sites.first);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final visible = wide && !_collapsed;
    final menu = IconButton(
      tooltip: wide ? (visible ? '收起侧栏' : '展开侧栏') : '账号菜单',
      onPressed: () => wide
          ? setState(() => _collapsed = !_collapsed)
          : _scaffold.currentState?.openDrawer(),
      icon: Icon(wide ? Icons.view_sidebar_outlined : Icons.menu_rounded),
    );
    final active = workspace.active;
    final empty = _empty != null || active == null;
    final mobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    final apple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    const digits = [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    final shortcuts = <ShortcutActivator, VoidCallback>{
      SingleActivator(
        LogicalKeyboardKey.keyR,
        meta: apple,
        control: !apple,
      ): () {
        if (!empty) _browser.run('reload');
      },
      const SingleActivator(LogicalKeyboardKey.f5): () {
        if (!empty) _browser.run('reload');
      },
      if (apple)
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true): () {
          if (!empty) _browser.run('back');
        }
      else
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
          if (!empty) _browser.run('back');
        },
      if (apple)
        const SingleActivator(LogicalKeyboardKey.bracketRight, meta: true): () {
          if (!empty) _browser.run('forward');
        }
      else
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () {
          if (!empty) _browser.run('forward');
        },
      SingleActivator(
        LogicalKeyboardKey.keyC,
        meta: apple,
        control: !apple,
        shift: true,
      ): () {
        if (!empty) _browser.copyLink();
      },
      SingleActivator(LogicalKeyboardKey.keyK, meta: apple, control: !apple):
          _focusSearch,
      for (var i = 0; i < digits.length; i++)
        SingleActivator(digits[i], meta: apple, control: !apple): () =>
            _selectByIndex(i),
    };
    return CallbackShortcuts(
      bindings: shortcuts,
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffold,
          drawer: wide
              ? null
              : Drawer(width: 340, child: SafeArea(child: _panel(colors))),
          body: SafeArea(
            child: Column(
              children: [
                if (workspace.saveFailed)
                  Material(
                    color: colors.errorContainer,
                    child: const Center(child: Text('未能保存本次更改，请检查设备存储空间。')),
                  ),
                Expanded(
                  child: Row(
                    children: [
                      if (visible)
                        SizedBox(
                          width: MediaQuery.sizeOf(context).width < 980
                              ? 304
                              : 340,
                          child: _panel(colors),
                        ),
                      Expanded(
                        key: const ValueKey('content'),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (active != null)
                              Visibility(
                                visible: !empty,
                                maintainState: true,
                                child: AccountBrowsers(
                                  accounts: workspace.accounts,
                                  activeId: active.id,
                                  menu: menu,
                                  visible: !empty,
                                  controller: _browser,
                                  desktopModeFor: mobile
                                      ? workspace.prefersDesktopOnMobile
                                      : null,
                                  onToggleDesktopMode: mobile
                                      ? (site, enabled) => _persist(
                                          workspace.setDesktopMode(
                                            site,
                                            enabled,
                                          ),
                                        )
                                      : null,
                                ),
                              ),
                            if (empty)
                              Column(
                                children: [
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Padding(
                                      padding: const EdgeInsets.all(8),
                                      child: menu,
                                    ),
                                  ),
                                  Expanded(
                                    child: Center(
                                      child: SingleChildScrollView(
                                        padding: const EdgeInsets.all(16),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            SiteIcon(_site, size: 60),
                                            const SizedBox(height: 18),
                                            Text(
                                              _site.name,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .headlineSmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                            ),
                                            Text(
                                              _site.url.host,
                                              style: TextStyle(
                                                color: colors.onSurfaceVariant,
                                              ),
                                            ),
                                            const SizedBox(height: 22),
                                            FilledButton.icon(
                                              onPressed: _edit,
                                              icon: const Icon(
                                                Icons.person_add_alt,
                                              ),
                                              label: const Text('添加第一个账号'),
                                            ),
                                            const SizedBox(height: 8),
                                            TextButton(
                                              onPressed: _addSite,
                                              child: const Text('添加其他平台'),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _railButton(Site? site) {
    final selected = site == null ? _all : !_all && site == _site;
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Tooltip(
        message: site?.name ?? '全部账号',
        child: Semantics(
          selected: selected,
          button: true,
          child: Material(
            color: selected ? colors.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(15),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _openSite(site),
              child: SizedBox.square(
                dimension: 50,
                child: Center(
                  child: site == null
                      ? Icon(Icons.grid_view_rounded, color: colors.primary)
                      : SiteIcon(site),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _panel(ColorScheme colors) {
    final query = _search.text.trim().toLowerCase();
    final accounts = _visibleAccounts();
    return Material(
      color: colors.surfaceContainerLow,
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Column(
              children: [
                const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        _railButton(null),
                        const SizedBox(width: 30, child: Divider(height: 16)),
                        for (final site in workspace.sites) _railButton(site),
                      ],
                    ),
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: '添加平台',
                  onPressed: _addSite,
                  icon: const Icon(Icons.add_rounded),
                ),
                IconButton(
                  tooltip: '关于与更新',
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const UpdateDialog(),
                  ),
                  icon: const Icon(Icons.info_outline_rounded),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.layers_rounded,
                        color: colors.primary,
                        size: 25,
                      ),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'MultiNest',
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -.5,
                          ),
                        ),
                      ),
                      IconButton.filled(
                        tooltip: '新建账号',
                        onPressed: _edit,
                        icon: const Icon(
                          Icons.person_add_alt_1_rounded,
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _search,
                    focusNode: _searchFocus,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: _all ? '搜索全部账号' : '搜索当前平台',
                      isDense: true,
                      filled: true,
                      fillColor: colors.surface,
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              onPressed: () => setState(_search.clear),
                              icon: const Icon(Icons.close),
                            ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: colors.outlineVariant),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 50,
                    child: Row(
                      children: [
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _all ? '全部账号' : _site.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(
                          '${accounts.length}',
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                        if (!_all && workspace.sites.length > 1)
                          PopupMenuButton<String>(
                            tooltip: '管理平台',
                            onSelected: (_) => _removeSite(),
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'remove',
                                child: Text('移除平台'),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: accounts.isEmpty
                        ? Center(
                            child: Text(
                              query.isEmpty ? '暂无账号' : '没有匹配的账号',
                              style: TextStyle(color: colors.onSurfaceVariant),
                            ),
                          )
                        : ReorderableListView.builder(
                            buildDefaultDragHandles: false,
                            itemCount: accounts.length,
                            onReorder: (from, to) =>
                                workspace.reorder(accounts, from, to),
                            itemBuilder: (context, i) =>
                                _tile(accounts[i], i, colors),
                          ),
                  ),
                  const Divider(height: 24),
                  _appearance(colors),
                ],
              ),
            ),
          ),
          const VerticalDivider(width: 1),
        ],
      ),
    );
  }

  Widget _tile(Account a, int index, ColorScheme colors) {
    final selected = a == workspace.active;
    return Padding(
      key: ValueKey('row-${a.id}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: selected ? colors.primaryContainer : colors.surface,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            workspace.select(a);
            _scaffold.currentState?.closeDrawer();
          },
          child: SizedBox(
            height: 62,
            child: Row(
              children: [
                ReorderableDragStartListener(
                  index: index,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 14,
                      ),
                      child: Icon(
                        Icons.drag_indicator_rounded,
                        size: 16,
                        color: colors.outline,
                      ),
                    ),
                  ),
                ),
                SiteIcon(a.site, size: 28),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        a.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: selected ? colors.primary : colors.onSurface,
                        ),
                      ),
                      Text(
                        a.site.url.host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '管理账号',
                  icon: const Icon(Icons.more_horiz),
                  onSelected: (action) =>
                      action == 'edit' ? _edit(a) : _remove(a),
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('修改备注')),
                    PopupMenuItem(
                      value: 'remove',
                      child: Text(
                        '移除账号',
                        style: TextStyle(color: colors.error),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _appearance(ColorScheme colors) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(12),
      color: colors.onSurface.withValues(alpha: .05),
    ),
    child: Padding(
      padding: const EdgeInsets.all(3),
      child: Row(
        children: [
          for (final (mode, label, icon) in const [
            (ThemeMode.system, '跟随系统', Icons.brightness_auto_outlined),
            (ThemeMode.light, '浅色', Icons.light_mode_outlined),
            (ThemeMode.dark, '深色', Icons.dark_mode_outlined),
          ])
            Expanded(
              flex: mode == ThemeMode.system ? 4 : 3,
              child: Semantics(
                selected: workspace.mode == mode,
                button: true,
                child: Material(
                  color: workspace.mode == mode
                      ? colors.surface
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => workspace.setMode(mode),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 8,
                        horizontal: 3,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          children: [
                            Icon(
                              icon,
                              size: 15,
                              color: workspace.mode == mode
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              label,
                              style: TextStyle(
                                fontSize: 12,
                                color: workspace.mode == mode
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
