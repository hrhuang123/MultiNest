import 'package:flutter/material.dart';

import 'scripts.dart';
import 'workspace.dart';

class ScriptPermissions extends StatefulWidget {
  const ScriptPermissions({
    super.key,
    required this.script,
    required this.workspace,
    required this.store,
    required this.installing,
    required this.replacing,
    required this.fromInput,
  });

  final Script script;
  final Workspace workspace;
  final ScriptStore store;
  final bool installing;
  final bool replacing;
  final bool fromInput;

  @override
  State<ScriptPermissions> createState() => _ScriptPermissionsState();
}

class _ScriptPermissionsState extends State<ScriptPermissions> {
  Script get script => widget.script;
  late final ids = script.accounts.intersection(
    widget.workspace.accounts.map((a) => a.id).toSet(),
  );
  late bool enabled = script.enabled && !widget.replacing;
  late final groups = {
    for (final site in widget.workspace.sites)
      site: widget.workspace.accounts.where((a) => a.site == site).toList(),
  }..removeWhere((_, accounts) => accounts.isEmpty);

  Widget _scope() {
    final theme = Theme.of(context);
    final include = [...?script.meta['match'], ...?script.meta['include']];
    final exclude = [
      ...?script.meta['exclude'],
      ...?script.meta['exclude-match'],
    ];
    final hosts = script.canRequest ? script.hosts : <String>{};
    final origins = [
      for (final group in groups.entries)
        if (group.value.any((a) => ids.contains(a.id))) group.key.url.origin,
    ];
    final details = [
      if (include.isNotEmpty) '匹配  ${include.join('、')}',
      if (exclude.isNotEmpty) '排除  ${exclude.join('、')}',
      if (hosts.isNotEmpty) '跨域请求  ${hosts.join('、')}',
      '授权  ${script.grants.isEmpty ? '无' : script.grants.join('、')}',
      'SHA-256  ${script.digest}',
    ];
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('访问范围', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            const Text('仅在所选账号与首页同源、符合规则的主页面运行。'),
            if (origins.isNotEmpty) Text('所选网站 · ${origins.join('、')}'),
            Text(
              '匹配 · ${include.isEmpty ? '所有同源页面' : include.join('、')}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (exclude.isNotEmpty)
              Text(
                '排除 · ${exclude.join('、')}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            if (script.canRequest)
              Text(
                hosts.isEmpty
                    ? 'GM 跨域请求 · 无可用域名'
                    : 'GM 跨域请求 · ${hosts.take(2).join('、')}${hosts.length > 2 ? ' 等 ${hosts.length} 个域名' : ''}',
              ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 14),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              title: Text('完整规则、权限与校验值', style: theme.textTheme.labelLarge),
              children: [
                SelectableText(
                  details.join('\n\n'),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _group(String name, String origin, List<Account> accounts) {
    final groupIds = accounts.map((a) => a.id);
    final count = groupIds.where(ids.contains).length;
    final all = count == accounts.length;
    // Matching the home URL is only a hint. A rule can still match a deeper
    // page at the same origin, so leave the account selectable.
    final home = accounts.first.site.url;
    final probe = accounts.first.id;
    final matches = script.configure({probe}, true).matches(home, home, probe);
    return Column(
      children: [
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('$name · $count/${accounts.length}'),
          subtitle: Text(matches ? origin : '$origin\n首页与脚本规则不匹配'),
          tristate: true,
          value: all
              ? true
              : count > 0
              ? null
              : false,
          onChanged: (_) => setState(() {
            if (all) {
              ids.removeAll(groupIds);
            } else {
              ids.addAll(groupIds);
            }
          }),
        ),
        for (final a in accounts)
          CheckboxListTile(
            contentPadding: const EdgeInsetsDirectional.only(start: 18),
            title: Text(a.name),
            subtitle: !widget.replacing && widget.store.failed(a.id, script.id)
                ? Text(
                    '当前页面加载失败',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  )
                : null,
            value: ids.contains(a.id),
            onChanged: (v) => setState(() {
              if (v == true) {
                ids.add(a.id);
              } else {
                ids.remove(a.id);
              }
            }),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final invalid = enabled && ids.isEmpty;
    final source = script.url == null
        ? '本地脚本'
        : Uri.tryParse(script.url!)?.host ?? '未知来源';
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(script.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 500,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '版本 ${script.version} · $source',
              style: theme.textTheme.bodySmall,
            ),
            if (widget.replacing)
              Text(
                '脚本内容有变化，保存将替换旧版。请重新确认权限。',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            const SizedBox(height: 10),
            const Text('脚本可读写网页并向第三方发送内容，请仅安装可信脚本。更改启用范围会刷新相关页面，请先保存输入。'),
            const SizedBox(height: 12),
            _scope(),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('启用脚本'),
              subtitle: Text('已选 ${ids.length} 个账号'),
              value: enabled,
              onChanged: (v) => setState(() => enabled = v),
            ),
            if (invalid)
              Semantics(
                liveRegion: true,
                child: Text(
                  '启用脚本前，请至少选择一个账号。',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            if (groups.isEmpty) const Text('暂无账号，可先停用并安装，添加账号后再授权。'),
            for (final group in groups.entries)
              _group(group.key.name, group.key.url.origin, group.value),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.fromInput ? '返回编辑' : '取消'),
        ),
        FilledButton(
          onPressed: invalid
              ? null
              : () => Navigator.pop(context, script.configure(ids, enabled)),
          child: Text(widget.installing ? '确认安装' : '保存'),
        ),
      ],
    );
  }
}
