import 'package:flutter/material.dart';

import 'session_sync.dart';
import 'sync_widgets.dart';
import 'workspace.dart';

class SyncImportPage extends StatefulWidget {
  const SyncImportPage(
    this.workspace,
    this.incoming, {
    super.key,
    this.importSession,
  });

  final Workspace workspace;
  final SharedWorkspace incoming;
  final Future<SessionImportResult> Function(Account, AccountSession)?
  importSession;

  @override
  State<SyncImportPage> createState() => _SyncImportPageState();
}

class _SyncImportPageState extends State<SyncImportPage> {
  bool _update = false;
  late bool _importSessions = widget.incoming.hasSessions;
  bool _overwrite = false;
  String? _progress, _error;
  SyncPlan? _finished;
  final _failed = <String>[];

  late SyncPlan _plan = _preview();
  SyncPlan _preview() => widget.workspace.preview(
    widget.incoming,
    update: _update,
    importSessions: _importSessions,
    overwriteSessions: _overwrite,
  );

  void _change(VoidCallback edit) {
    setState(() {
      edit();
      _error = null;
      _plan = _preview();
    });
  }

  Future<void> _confirm() async {
    final plan = _plan;
    setState(() {
      _error = null;
      _progress = '正在保存账号配置…';
    });
    final ok = await widget.workspace.applySync(plan);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _progress = null;
        _plan = _preview();
        _error = '保存失败或本机配置已变化。请重新核对变更。';
      });
      return;
    }
    final byId = {for (final a in plan.accounts) a.id: a};
    final importSession =
        widget.importSession ?? SessionBridge.instance.importSession;
    var index = 0;
    for (final entry in plan.sessions.entries) {
      final account = byId[entry.key]!;
      index++;
      if (mounted) {
        setState(
          () => _progress =
              '正在导入登录状态 ($index/${plan.sessions.length}) · ${account.name}',
        );
      }
      try {
        final result = await importSession(account, entry.value);
        if (!result.ok ||
            (!result.deferredAll &&
                result.cookiesWritten == 0 &&
                result.storageOriginsQueued == 0)) {
          _failed.add('${account.site.name} / ${account.name}');
        }
      } catch (_) {
        _failed.add('${account.site.name} / ${account.name}');
      }
    }
    if (!mounted) return;
    setState(() {
      _progress = null;
      _finished = plan;
    });
  }

  Widget _review() {
    final data = widget.incoming;
    final busy = _progress != null;
    final changes = _plan.groupedChanges;
    final overwriteCount = changes[SyncChange.overwrite]!.length;
    final sessions = _plan.sessions.length;
    return SyncStep(
      key: const ValueKey('preview'),
      number: 3,
      title: '导入预览',
      description:
          '收到 ${data.sites.length} 个平台、${data.accounts.length} 个账号。请核对网址和变更，确认后才会写入本机。',
      progress: _progress,
      error: _error,
      summary: _plan.changes.isEmpty
          ? '没有需要导入的变化'
          : [
              '共 ${_plan.changes.length} 项变更',
              sessions == 0 ? '仅配置' : '$sessions 个登录状态',
              if (overwriteCount > 0) '将覆盖 $overwriteCount 个账号',
            ].join(' · '),
      secondary: busy
          ? null
          : TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('返回'),
            ),
      action: FilledButton(
        onPressed: busy || _plan.changes.isEmpty ? null : _confirm,
        child: const Text('确认导入'),
      ),
      children: [
        SyncDetails('平台网址', [
          for (final site in data.sites) '${site.name}\n${site.url}',
        ], expanded: data.sites.length <= 3),
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          elevation: 0,
          child: Column(
            children: [
              SwitchListTile(
                title: const Text('更新备注和排序'),
                subtitle: const Text('仅影响之前同步过的账号，默认保留本机设置。'),
                value: _update,
                onChanged: busy ? null : (v) => _change(() => _update = v),
              ),
              if (data.hasSessions) ...[
                const Divider(height: 1),
                SwitchListTile(
                  title: const Text('导入登录状态'),
                  subtitle: Text('收到 ${data.sessions.length} 个登录状态，默认只写入新增账号。'),
                  value: _importSessions,
                  onChanged: busy
                      ? null
                      : (v) => _change(() {
                          _importSessions = v;
                          if (!v) _overwrite = false;
                        }),
                ),
                if (_importSessions && _plan.existingSessionMatches > 0)
                  SwitchListTile(
                    title: const Text('覆盖本机已有账号的登录状态'),
                    subtitle: Text('涉及 ${_plan.existingSessionMatches} 个已有账号'),
                    value: _overwrite,
                    onChanged: busy
                        ? null
                        : (v) => _change(() => _overwrite = v),
                  ),
              ],
            ],
          ),
        ),
        if (sessions > 0)
          SyncNotice(
            overwriteCount > 0
                ? '将覆盖 $overwriteCount 个账号的本机登录状态，当前登录可能失效。请确认来源可信。'
                : '请仅导入本人可信设备的登录状态。部分网站仍可能要求重新登录或验证身份。',
            alert: true,
          ),
        SyncDetails('新增', changes[SyncChange.addition]!, expanded: true),
        SyncDetails('更新备注和排序', changes[SyncChange.update]!, expanded: true),
        SyncDetails(
          '覆盖登录状态',
          changes[SyncChange.overwrite]!,
          expanded: true,
          alert: true,
        ),
        SyncDetails('保留本机', _plan.conflicts, expanded: true),
      ],
    );
  }

  Widget _result(SyncPlan plan) {
    final success = plan.sessions.length - _failed.length;
    final additions = plan.groupedChanges[SyncChange.addition]!.length;
    final updates = plan.groupedChanges[SyncChange.update]!.length;
    final config = [
      if (additions > 0) '新增 $additions 项',
      if (updates > 0) '更新 $updates 项',
      if (plan.conflicts.isNotEmpty) '保留本机 ${plan.conflicts.length} 项',
      if (plan.sessions.isNotEmpty)
        '登录状态导入成功 $success / ${plan.sessions.length}',
    ];
    return SyncStep(
      key: const ValueKey('result'),
      number: 4,
      title: _failed.isEmpty ? '导入完成' : '部分登录状态导入失败',
      description: config.join(' · '),
      action: FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('完成'),
      ),
      children: [
        if (_failed.isNotEmpty) ...[
          const SyncNotice('以下账号未能导入登录状态。请打开对应账号，按网站提示手动登录。', alert: true),
          SyncDetails('需手动登录', _failed, expanded: true, alert: true),
        ],
        if (success > 0)
          const SyncNotice('部分登录数据会在首次打开账号时应用。网站仍可能要求重新登录或验证身份。')
        else if (plan.sessions.isEmpty && additions > 0)
          const SyncNotice('本次未导入登录状态。新增账号需要在网站上登录。'),
        SyncDetails(
          '已新增',
          plan.groupedChanges[SyncChange.addition]!
              .map((item) => item.replaceFirst('添加账号（含登录态）', '添加账号'))
              .toList(),
        ),
        SyncDetails('已更新', plan.groupedChanges[SyncChange.update]!),
        SyncDetails('保留本机', plan.conflicts),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _progress == null,
    child: Scaffold(
      appBar: AppBar(title: const Text('接收同步')),
      body: SafeArea(
        child: _finished == null ? _review() : _result(_finished!),
      ),
    ),
  );
}
