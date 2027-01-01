import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import 'script_permissions.dart';
import 'scripts.dart';
import 'workspace.dart';

class ScriptPage extends StatefulWidget {
  const ScriptPage(this.workspace, this.store, {super.key});
  final Workspace workspace;
  final ScriptStore store;

  @override
  State<ScriptPage> createState() => _ScriptPageState();
}

class _ScriptPageState extends State<ScriptPage> {
  bool busy = false;
  ScriptStore get store => widget.store;
  bool get available => !busy && store.warning == null;

  String _message(Object e) =>
      e is FormatException ? e.message : '操作未完成，请检查网络、文件权限或存储空间。';

  Future<void> _work(Future<void> Function() task) async {
    if (!available) return;
    setState(() => busy = true);
    try {
      await task();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_message(e))));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String> _download(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.hasFragment ||
        uri.hasQuery ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('请输入不含登录信息、查询参数或片段的 HTTPS 脚本直链');
    }
    final response = await scriptRequest(
      uri,
      {uri.host},
      {},
      limit: scriptLimit,
      translation: uri.toString() == translationUrl,
    );
    if (response['status'] != 200) {
      throw const FormatException('下载失败，请使用脚本直链或导入本地文件');
    }
    return response['responseText'] as String;
  }

  Future<void> _install(String method, [Script? old]) async {
    if (method == 'text' || method == 'url') {
      await _input(method == 'url', old);
      return;
    }
    String? url;
    String source;
    if (method == 'file') {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: '用户脚本',
            extensions: ['js', 'txt'],
            uniformTypeIdentifiers: [
              'com.netscape.javascript-source',
              'public.plain-text',
            ],
            mimeTypes: [
              'application/javascript',
              'text/javascript',
              'text/plain',
            ],
          ),
        ],
      );
      if (file == null) return;
      if (await file.length() > scriptLimit) {
        throw const FormatException('文件超过 12 MB');
      }
      source = await file.readAsString();
    } else {
      url = method == 'translation' ? translationUrl : old!.url!;
      source = await _download(url);
    }
    if (mounted) await _review(source, url: url, old: old);
  }

  Future<bool> _review(
    String source, {
    String? url,
    Script? old,
    bool fromInput = false,
  }) async {
    final parsed = Script.parse(source, url: url);
    final existing = store.scripts
        .where(
          (s) => s.digest == parsed.digest || (url != null && s.url == url),
        )
        .firstOrNull;
    if (existing != null && existing != old) {
      if (old != null) throw const FormatException('该脚本已存在');
      old = existing;
    }
    final script = old == null
        ? parsed
        : Script.parse(
            source,
            url: url,
            id: old.id,
            accounts: old.accounts,
            enabled: old.enabled,
          );
    return _configure(
      script,
      installing: old == null,
      replacing: old != null && old.digest != script.digest,
      fromInput: fromInput,
    );
  }

  Future<void> _input(bool address, Script? old) async {
    var draft =
        old?.source ??
        (address
            ? ''
            : '// ==UserScript==\n// @name 我的脚本\n// @match https://example.org/*\n// @grant none\n// ==/UserScript==\n');
    var pending = false;
    String? error;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          Future<void> preview() async {
            set(() {
              pending = true;
              error = null;
            });
            try {
              final url = address ? draft.trim() : null;
              final source = url == null ? draft : await _download(url);
              // A cancelled dialog can still be mounted while it fades out.
              if (!ctx.mounted ||
                  ModalRoute.isCurrentOf(ctx) != true ||
                  !mounted) {
                return;
              }
              // Leave this dialog mounted underneath the permissions preview.
              // Returning keeps the original text, cursor and scroll position.
              final saved = await _review(
                source,
                url: url,
                old: old,
                fromInput: true,
              );
              if (!ctx.mounted || ModalRoute.isCurrentOf(ctx) != true) return;
              if (saved) {
                Navigator.pop(ctx);
                return;
              }
            } catch (e) {
              error = _message(e);
            }
            if (ctx.mounted) set(() => pending = false);
          }

          return AlertDialog(
            title: Text(address ? '从网址安装' : '编辑用户脚本'),
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 24,
            ),
            content: SizedBox(
              width: 560,
              child: TextFormField(
                initialValue: draft,
                onChanged: (v) {
                  draft = v;
                  if (error != null) set(() => error = null);
                },
                readOnly: pending,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: address
                    ? TextInputType.url
                    : TextInputType.multiline,
                style: address
                    ? null
                    : const TextStyle(fontFamily: 'monospace', fontSize: 14),
                decoration: InputDecoration(
                  hintText: address
                      ? 'https://example.org/script.user.js'
                      : null,
                  errorText: error,
                  errorMaxLines: 4,
                  border: const OutlineInputBorder(),
                ),
                maxLines: address ? 2 : 14,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: pending ? null : preview,
                child: Text(pending ? '处理中…' : (address ? '读取脚本' : '预览权限')),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<bool> _configure(
    Script script, {
    bool installing = false,
    bool replacing = false,
    bool fromInput = false,
  }) async {
    final result = await showDialog<Script>(
      context: context,
      builder: (_) => ScriptPermissions(
        script: script,
        workspace: widget.workspace,
        store: store,
        installing: installing,
        replacing: replacing,
        fromInput: fromInput,
      ),
    );
    if (result == null) return false;
    await store.save(result);
    return true;
  }

  Future<void> _remove(Script script) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('卸载脚本？'),
        content: Text('将删除「${script.name}」及其脚本设置，刷新已启用的页面。网站账号与登录数据会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('卸载'),
          ),
        ],
      ),
    );
    if (ok == true) await store.save(script, remove: true);
  }

  Widget _addMenu() => MenuAnchor(
    builder: (context, menu, child) => FilledButton.icon(
      onPressed: !available
          ? null
          : () => menu.isOpen ? menu.close() : menu.open(),
      icon: const Icon(Icons.add_rounded),
      label: const Text('添加扩展'),
    ),
    menuChildren: [
      for (final option in [
        ('file', '导入文件', Icons.file_open_outlined),
        ('url', '网址安装', Icons.link),
        ('text', '新建脚本', Icons.code),
      ])
        MenuItemButton(
          leadingIcon: Icon(option.$3),
          onPressed: () => _work(() => _install(option.$1)),
          child: Text(option.$2),
        ),
    ],
  );

  Widget _recommendation() {
    final theme = Theme.of(context);
    final compact = store.scripts.isNotEmpty;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!compact) ...[
          Icon(
            Icons.translate_rounded,
            size: 32,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 10),
          Text('沉浸式翻译', style: theme.textTheme.titleLarge),
          const SizedBox(height: 6),
        ],
        const Text('从官网下载油猴脚本，翻译内容可能发送给所选翻译服务。兼容性测试中。'),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: available
              ? () => _work(() => _install('translation'))
              : null,
          icon: const Icon(Icons.download_rounded),
          label: const Text('获取官方脚本'),
        ),
      ],
    );
    if (compact) {
      return ExpansionTile(
        leading: const Icon(Icons.translate_rounded),
        title: const Text('沉浸式翻译'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [content],
      );
    }
    return Card(
      color: theme.colorScheme.primaryContainer,
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Padding(padding: const EdgeInsets.all(20), child: content),
    );
  }

  Widget _scriptTile(Script script) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ids = widget.workspace.accounts
        .map((a) => a.id)
        .where(script.accounts.contains)
        .toList();
    final failed = ids.any((id) => store.failed(id, script.id));
    final (label, icon, color) = switch ((
      script.enabled,
      ids.isEmpty,
      failed,
    )) {
      (false, _, _) => (
        '已停用',
        Icons.pause_circle_outline,
        colors.onSurfaceVariant,
      ),
      (_, true, _) => ('待授权', Icons.person_add_alt, colors.error),
      (_, _, true) => ('加载失败', Icons.error_outline, colors.error),
      _ => ('已启用', Icons.check_circle_outline, colors.primary),
    };
    return Card(
      key: ValueKey(script.id),
      color: colors.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
        onTap: available ? () => _work(() => _configure(script)) : null,
        title: Text(script.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 5),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, color: color, size: 16),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        label,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ),
                Text(
                  '${script.enabled ? '已授权' : '已选'} ${ids.length} 个账号',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${script.version} · ${script.url == null ? '本地脚本' : Uri.tryParse(script.url!)?.host ?? '未知来源'}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          tooltip: '管理脚本',
          enabled: available,
          onSelected: (v) => _work(
            () => switch (v) {
              'settings' => _configure(script),
              'remove' => _remove(script),
              _ => _install(v, script),
            },
          ),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'settings', child: Text('启用与授权')),
            if (script.url != null)
              PopupMenuItem(
                value: 'update',
                child: Text(script.url == translationUrl ? '检查官方更新' : '检查更新'),
              ),
            if (utf8.encode(script.source).length < 150000)
              const PopupMenuItem(value: 'text', child: Text('编辑脚本')),
            PopupMenuItem(
              value: 'remove',
              child: Text('卸载', style: TextStyle(color: colors.error)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('扩展管理')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: StreamBuilder<void>(
              stream: store.statusChanges,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.all(18),
                children: [
                  if (busy && ModalRoute.isCurrentOf(context) == true)
                    const LinearProgressIndicator(),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    runSpacing: 10,
                    spacing: 8,
                    children: [
                      Text(
                        '已安装 · ${store.scripts.length}',
                        style: theme.textTheme.titleMedium,
                      ),
                      _addMenu(),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (store.warning != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.error_outline,
                        color: theme.colorScheme.error,
                      ),
                      title: Text(
                        store.warning!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    )
                  else ...[
                    for (final script in store.scripts) _scriptTile(script),
                    if (!store.scripts.any((s) => s.url == translationUrl))
                      _recommendation(),
                    if (store.scripts.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Text(
                          '也可以点击「添加扩展」导入 .user.js 文件、从网址安装或编写脚本。安装后选择账号并启用，脚本命令会显示在浏览器工具栏。',
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
