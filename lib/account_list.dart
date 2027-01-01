import 'package:flutter/material.dart';

import 'site_icon.dart';
import 'ui.dart';
import 'workspace.dart';

bool matchesAccount(Account account, String query) {
  final needle = query.toLowerCase();
  return account.name.toLowerCase().contains(needle) ||
      account.site.name.toLowerCase().contains(needle) ||
      account.site.url.host.toLowerCase().contains(needle);
}

class AccountTile extends StatefulWidget {
  const AccountTile({
    super.key,
    required this.account,
    required this.selected,
    required this.query,
    required this.showPlatform,
    required this.onTap,
    this.dragIndex,
    this.onRename,
    this.onRemove,
  });

  final Account account;
  final bool selected;
  final bool showPlatform;
  final String query;
  final int? dragIndex;
  final VoidCallback onTap;
  final VoidCallback? onRename, onRemove;

  @override
  State<AccountTile> createState() => _AccountTileState();
}

class _AccountTileState extends State<AccountTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final account = widget.account;
    final index = widget.dragIndex;
    final selected = widget.selected;
    final platform = widget.showPlatform;
    final host = account.site.url.host;
    final mobile = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };
    final showHandle = !mobile && index != null;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : uiDuration;
    final row = Row(
      children: [
        if (showHandle)
          ReorderableDragStartListener(
            index: index,
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: SizedBox(
                width: 21,
                height: 44,
                child: AnimatedOpacity(
                  opacity: _hovered ? 1 : 0,
                  duration: duration,
                  child: Icon(
                    Icons.drag_indicator_rounded,
                    size: 16,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          )
        else
          const SizedBox(width: 12),
        if (platform) ...[
          SiteIcon(account.site, size: 28),
          const SizedBox(width: 9),
        ],
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AccountLabel(
                  account.name,
                  query: widget.query,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? colors.primary : colors.onSurface,
                  ),
                ),
                if (platform)
                  SearchMatch(
                    widget.query.isNotEmpty &&
                            host.contains(widget.query.toLowerCase())
                        ? host
                        : '${account.site.name} · $host',
                    query: widget.query,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (selected)
          Padding(
            padding: const EdgeInsets.only(left: 3),
            child: Icon(Icons.check_rounded, size: 17, color: colors.primary),
          ),
        if (widget.onRename != null)
          PopupMenuButton<String>(
            tooltip: '管理账号',
            icon: const Icon(Icons.more_horiz),
            onSelected: (action) => action == 'edit'
                ? widget.onRename?.call()
                : widget.onRemove?.call(),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('修改备注')),
              PopupMenuItem(
                value: 'remove',
                child: Text('移除账号', style: TextStyle(color: colors.error)),
              ),
            ],
          )
        else
          const SizedBox(width: 12),
      ],
    );
    final content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: platform ? 58 : 48),
      child: row,
    );
    return Semantics(
      selected: selected,
      button: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: selected ? colors.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Material(
            type: MaterialType.transparency,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onHover: showHandle
                  ? (value) => setState(() => _hovered = value)
                  : null,
              onTap: widget.onTap,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  if (mobile && index != null)
                    ReorderableDelayedDragStartListener(
                      index: index,
                      child: content,
                    )
                  else
                    content,
                  AnimatedContainer(
                    duration: duration,
                    height: selected ? 24 : 0,
                    width: 3,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(3),
                      color: colors.primary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Switch without changing the search scope of the main sidebar.
class AccountSwitcher extends StatefulWidget {
  const AccountSwitcher(this.workspace, {super.key});
  final Workspace workspace;

  @override
  State<AccountSwitcher> createState() => _AccountSwitcherState();
}

class _AccountSwitcherState extends State<AccountSwitcher> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final ws = widget.workspace;
    final visible = ws.accounts.where((a) => matchesAccount(a, _query));
    final active = ws.active;
    final accounts = [
      ...visible.where((a) => a.site == active?.site),
      ...visible.where((a) => a.site != active?.site),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 760;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 500),
        child: LayoutBuilder(
          builder: (context, constraints) => Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (constraints.maxHeight >= 220)
                  Row(
                    children: [
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '切换账号',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      const CloseButton(),
                    ],
                  ),
                TextField(
                  autofocus: wide,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '搜索全部账号',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (text) => setState(() => _query = text.trim()),
                  onSubmitted: (_) {
                    if (accounts.isNotEmpty) {
                      Navigator.pop(context, accounts.first);
                    }
                  },
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: accounts.isEmpty
                      ? const SingleChildScrollView(
                          child: Padding(
                            padding: EdgeInsets.all(18),
                            child: Text('没有匹配的账号'),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: accounts.length,
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          itemBuilder: (context, index) {
                            final account = accounts[index];
                            return AccountTile(
                              key: ValueKey(account.id),
                              account: account,
                              selected: account == active,
                              showPlatform: true,
                              query: _query,
                              onTap: () => Navigator.pop(context, account),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
