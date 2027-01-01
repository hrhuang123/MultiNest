import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account_list.dart';
import 'browser.dart';
import 'platform_rail.dart';
import 'ui.dart';
import 'site.dart';
import 'site_picker.dart';
import 'site_icon.dart';
import 'workspace.dart';
import 'updates.dart';
import 'scripts.dart';
import 'script_page.dart';
import 'sync_page.dart';

class Home extends StatefulWidget {
  const Home({super.key, required this.workspace, this.scripts});
  final ScriptStore? scripts;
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
    var site = account?.site ?? _site;
    final canChooseSite = account == null && _all && workspace.sites.length > 1;
    var draft = account?.name ?? '';
    final form = GlobalKey<FormState>();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) {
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
                    if (canChooseSite)
                      DropdownButtonFormField<Site>(
                        initialValue: site,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: '所属平台'),
                        items: [
                          for (final candidate in workspace.sites)
                            DropdownMenuItem(
                              value: candidate,
                              child: Row(
                                children: [
                                  SiteIcon(candidate, size: 24),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      candidate.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          setDialog(() => site = value);
                          if (draft.trim().isNotEmpty) {
                            form.currentState?.validate();
                          }
                        },
                      )
                    else
                      Row(
                        children: [
                          SiteIcon(site, size: 30),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              site.name,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 8),
                    Text(
                      account == null
                          ? '备注保存在本机。请在 ${site.url.host} 完成登录。'
                          : site.url.host,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 18),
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
                          (a) =>
                              a != account && a.site == site && a.name == text,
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
      ),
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
    try {
      await widget.scripts?.clearData(account.id);
    } on Exception {
      _message("脚本数据未能清理。");
    }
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
        .where((a) => (_all || a.site == _site) && matchesAccount(a, query))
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
    _select(list[index]);
  }

  Future<void> _switchAccount() async {
    final next = await showDialog<Account>(
      context: context,
      builder: (_) => AccountSwitcher(workspace),
    );
    if (next != null && mounted) _select(next, resetSearch: true);
  }

  void _select(Account account, {bool resetSearch = false}) {
    _searchFocus.unfocus();
    setState(() {
      _empty = null;
      if (resetSearch) _search.clear();
    });
    workspace.select(account);
    _scaffold.currentState?.closeDrawer();
  }

  void _openSite(Site? site, {bool keepSearch = false}) {
    final account = site == null ? workspace.active : workspace.lastFor(site);
    setState(() {
      if (!keepSearch) _search.clear();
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
              : Drawer(
                  width: 340,
                  child: SafeArea(
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(context).bottom,
                      ),
                      child: _panel(colors),
                    ),
                  ),
                ),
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
                                  onSwitchAccount: _switchAccount,
                                  accounts: workspace.accounts,
                                  scripts: widget.scripts,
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
                                            const SizedBox(height: 12),
                                            Text(
                                              '为工作、个人等账号分别添加备注，登录状态相互独立。',
                                              textAlign: TextAlign.center,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodyMedium
                                                  ?.copyWith(
                                                    color:
                                                        colors.onSurfaceVariant,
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

  void _openScripts() {
    _scaffold.currentState?.closeDrawer();
    final store = widget.scripts;
    if (store == null) {
      _message('扩展存储当前不可用');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ScriptPage(workspace, store)),
    );
  }

  Future<void> _openSync() async {
    _scaffold.currentState?.closeDrawer();
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => SyncPage(workspace)));
    if (!mounted) return;
    if (_empty != null && workspace.lastFor(_empty!) != null) {
      _openSite(_empty);
    } else if (workspace.active == null && workspace.accounts.isNotEmpty) {
      _openSite(workspace.accounts.first.site);
    }
  }

  Widget _panel(ColorScheme colors) {
    final query = _search.text.trim();
    final accounts = _visibleAccounts();
    final platform = Theme.of(context).platform;
    final mobile =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    return Material(
      color: colors.surfaceContainerLow,
      child: Row(
        children: [
          PlatformRail(
            sites: workspace.sites,
            selected: _all ? null : _site,
            mode: workspace.mode,
            onSite: _openSite,
            onAdd: _addSite,
            onScripts: _openScripts,
            onSync: _openSync,
            onMode: (mode) => _persist(workspace.setMode(mode)),
            onAbout: () => showDialog<void>(
              context: context,
              builder: (_) => const UpdateDialog(),
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final short = constraints.maxHeight < 260;
                  return Column(
                    children: [
                      if (!short) ...[
                        Row(
                          children: [
                            Icon(
                              Icons.layers_rounded,
                              color: colors.primary,
                              size: 25,
                            ),
                            const SizedBox(width: 6),
                            const Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'MultiNest',
                                  style: TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -.5,
                                  ),
                                ),
                              ),
                            ),
                            IconButton.filled(
                              tooltip: '新建账号',
                              onPressed: _edit,
                              style: IconButton.styleFrom(
                                foregroundColor: colors.onPrimary,
                              ),
                              icon: const Icon(
                                Icons.person_add_alt_1_rounded,
                                size: 19,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                      ],
                      TextField(
                        controller: _search,
                        focusNode: _searchFocus,
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _selectByIndex(0),
                        textInputAction: TextInputAction.search,
                        style: const TextStyle(fontSize: 14),
                        decoration: InputDecoration(
                          hintText: _all ? '搜索全部账号' : '搜索当前平台',
                          isDense: true,
                          filled: true,
                          fillColor: colors.surface,
                          prefixIcon: const Icon(Icons.search, size: 19),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 38,
                            minHeight: 42,
                          ),
                          suffixIcon: _search.text.isNotEmpty
                              ? IconButton(
                                  tooltip: '清空搜索',
                                  onPressed: () => setState(_search.clear),
                                  icon: const Icon(Icons.close, size: 18),
                                )
                              : mobile ||
                                    MediaQuery.textScalerOf(context).scale(14) >
                                        17
                              ? null
                              : Padding(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: colors.outlineVariant,
                                      ),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 2,
                                        horizontal: 5,
                                      ),
                                      child: Text(
                                        platform == TargetPlatform.macOS
                                            ? '⌘ K'
                                            : 'Ctrl K',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                          suffixIconConstraints: const BoxConstraints(),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(
                              color: colors.outlineVariant,
                            ),
                          ),
                        ),
                      ),
                      if (!short) _groupTitle(colors, query, accounts.length),
                      const SizedBox(height: 5),
                      Expanded(
                        child: accounts.isEmpty
                            ? _emptyList(colors, query)
                            : ReorderableListView.builder(
                                key: ValueKey(_all ? 'all' : _site.id),
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                buildDefaultDragHandles: false,
                                itemCount: accounts.length,
                                onReorder: (from, to) =>
                                    workspace.reorder(accounts, from, to),
                                itemBuilder: (context, i) {
                                  final account = accounts[i];
                                  return AccountTile(
                                    key: ValueKey('row-${account.id}'),
                                    account: account,
                                    selected: account == workspace.active,
                                    query: query,
                                    showPlatform: _all,
                                    dragIndex: i,
                                    onTap: () => _select(account),
                                    onRename: () => _edit(account),
                                    onRemove: () => _remove(account),
                                  );
                                },
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          const VerticalDivider(width: 1),
        ],
      ),
    );
  }

  Widget _groupTitle(ColorScheme colors, String query, int count) {
    final canRemove = !_all && workspace.sites.length > 1;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 5, top: 12, bottom: 10),
          child: Row(
            children: [
              if (!_all) ...[
                SiteIcon(_site, size: 28),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SearchMatch(
                      _all ? '全部账号' : _site.name,
                      query: _all ? '' : query,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (!_all)
                      Tooltip(
                        message: _site.url.host,
                        child: SearchMatch(
                          _site.url.host,
                          query: query,
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.only(left: 5, right: canRemove ? 0 : 10),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              if (canRemove)
                PopupMenuButton<String>(
                  tooltip: '管理平台',
                  onSelected: (_) => _removeSite(),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'remove',
                      child: Text(
                        '移除平台',
                        style: TextStyle(color: colors.error),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }

  Widget _emptyList(ColorScheme colors, String query) {
    final searching = query.isNotEmpty;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              searching
                  ? Icons.search_off_rounded
                  : Icons.person_outline_rounded,
              color: colors.onSurfaceVariant,
              size: 26,
            ),
            const SizedBox(height: 8),
            Text(
              searching ? '没有匹配的账号' : '暂无账号',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            if (searching && !_all && workspace.sites.length > 1)
              TextButton(
                onPressed: () => _openSite(null, keepSearch: true),
                child: const Text('在全部平台搜索'),
              )
            else if (!searching && MediaQuery.sizeOf(context).width < 760)
              TextButton(onPressed: _edit, child: const Text('添加账号')),
          ],
        ),
      ),
    );
  }
}
