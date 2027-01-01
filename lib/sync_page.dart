import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'lan.dart';
import 'session_sync.dart';
import 'site.dart';
import 'sync_import_page.dart';
import 'sync_widgets.dart';
import 'workspace.dart';

class SyncPage extends StatefulWidget {
  const SyncPage(
    this.ws, {
    super.key,
    this.readAddresses = lanAddresses,
    this.exportSession,
  });
  final Workspace ws;
  final Future<List<InternetAddress>> Function() readAddresses;
  final Future<AccountSession?> Function(Account)? exportSession;

  @override
  State<SyncPage> createState() => _SyncPageState();
}

enum _Stage { choose, confirm, pairing, sent, receiving }

class _SyncPageState extends State<SyncPage> {
  static const _lifetime = Duration(minutes: 2);
  final _input = TextEditingController();
  final _ids = <String>{}, _sites = <String>{};
  final _sessionPresence = <String, bool>{};
  final _withoutSessions = <String>[];
  _Stage _stage = _Stage.choose;
  List<InternetAddress> _addresses = [];
  InternetAddress? _address;
  LanOffer? _offer;
  Socket? _connection;
  bool _includeSessions = false;
  bool _findingNetwork = false;
  int _exported = 0;
  String? _progress, _sendError, _receiveError;
  String? _code, _peer;
  Completer<bool>? _approval;
  int _attempt = 0;
  late DateTime _expiresAt;
  DateTime? _verifyUntil;
  Workspace get ws => widget.ws;
  SharedWorkspace get _selected => SharedWorkspace.select(ws, _sites, _ids);

  @override
  void initState() {
    super.initState();
    unawaited(_probeLocalSessions());
  }

  Future<void> _probeLocalSessions() async {
    for (final account in ws.accounts.toList()) {
      if (!mounted) return;
      final has = await SessionBridge.instance.hasSession(account);
      if (!mounted) return;
      setState(() => _sessionPresence[account.id] = has);
    }
  }

  @override
  void dispose() {
    _attempt++;
    _input.dispose();
    _offer?.stop();
    _connection?.destroy();
    if (_approval?.isCompleted == false) _approval!.complete(false);
    super.dispose();
  }

  Future<void> _review() async {
    final token = ++_attempt;
    setState(() {
      _stage = _Stage.confirm;
      _findingNetwork = true;
      _sendError = null;
      if (_ids.isEmpty) _includeSessions = false;
    });
    var addresses = <InternetAddress>[];
    try {
      addresses = await widget.readAddresses();
    } catch (_) {
      // Present the same retry option as when no local network is available.
    }
    if (!mounted || token != _attempt) return;
    setState(() {
      _findingNetwork = false;
      _addresses = addresses;
      if (!addresses.contains(_address)) _address = addresses.firstOrNull;
      if (_address == null) _sendError = '未找到局域网 IPv4 地址，请检查 Wi-Fi 和本地网络权限。';
    });
  }

  Future<void> _start() async {
    if (_progress != null || _stage != _Stage.confirm) return;
    final token = ++_attempt;
    bool cancelled() => !mounted || _attempt != token;
    setState(() {
      _sendError = null;
      _progress = '正在准备同步内容…';
      _withoutSessions.clear();
      _exported = 0;
    });
    try {
      final exported = <String, AccountSession>{};
      if (_includeSessions) {
        final exportSession =
            widget.exportSession ?? SessionBridge.instance.exportSession;
        final accounts = _selected.accounts;
        for (var i = 0; i < accounts.length; i++) {
          if (cancelled()) return;
          final account = accounts[i];
          setState(
            () => _progress =
                '正在提取登录状态 (${i + 1}/${accounts.length}) · ${account.name}',
          );
          try {
            final snapshot = await exportSession(account);
            if (cancelled()) return;
            if (snapshot != null && !snapshot.isEmpty) {
              exported[account.syncId] = snapshot;
            }
          } catch (_) {
            // An unavailable session does not prevent sharing its configuration.
          }
          if (cancelled()) return;
          if (!exported.containsKey(account.syncId)) {
            _withoutSessions.add('${account.site.name} / ${account.name}');
          }
        }
      }
      if (cancelled()) return;
      setState(() => _progress = '正在生成配对码…');
      final payload = SharedWorkspace.select(
        ws,
        _sites,
        _ids,
        sessions: exported,
        includeDesktopModes: _includeSessions,
      ).encode();
      SharedWorkspace.decode(payload);
      _expiresAt = DateTime.now().add(_lifetime);
      final session = await LanOffer.start(
        _address!,
        payload,
        (ip, value) {
          if (cancelled()) return Future.value(false);
          final decision = Completer<bool>();
          setState(() {
            _approval = decision;
            _peer = ip;
            _code = value;
            final deadline = DateTime.now().add(const Duration(seconds: 70));
            _verifyUntil = deadline.isBefore(_expiresAt)
                ? deadline
                : _expiresAt;
          });
          return decision.future;
        },
        lifetime: _lifetime,
        compress: exported.isNotEmpty,
      );
      if (cancelled()) {
        session.stop();
        return;
      }
      setState(() {
        _offer = session;
        _stage = _Stage.pairing;
        _exported = exported.length;
        _progress = null;
      });
      final sent = await session.done;
      if (cancelled()) return;
      if (_approval?.isCompleted == false) _approval!.complete(false);
      setState(() {
        _offer = null;
        _approval = null;
        _peer = null;
        _code = null;
        _verifyUntil = null;
        _stage = sent ? _Stage.sent : _Stage.confirm;
        if (!sent) {
          _sendError = DateTime.now().isBefore(_expiresAt)
              ? '配对已结束，如需重新连接请生成新码。'
              : '配对码已过期，请重新生成。';
        }
      });
    } catch (e) {
      if (cancelled()) return;
      setState(() {
        _progress = null;
        _sendError = e is FormatException ? e.message : '无法开启同步，请检查网络和本地网络权限。';
      });
    }
  }

  Future<void> _receive() async {
    final token = ++_attempt;
    FocusScope.of(context).unfocus();
    setState(() {
      _stage = _Stage.receiving;
      _receiveError = null;
    });
    late SharedWorkspace incoming;
    try {
      final info = Invitation.parse(_input.text);
      final data = await info.receive(
        (value) {
          if (mounted && _attempt == token) setState(() => _code = value);
        },
        connected: (socket) {
          if (!mounted || _attempt != token) {
            socket.destroy();
          } else {
            _connection = socket;
          }
        },
      );
      if (!mounted || _attempt != token) return;
      incoming = SharedWorkspace.decode(data);
      _input.clear();
    } catch (e) {
      if (mounted && _attempt == token) {
        _receiveError = e is FormatException
            ? '配对码或账号配置无效，请检查后重试。'
            : '连接失败或对方未确认，请检查网络并重新配对。';
      }
      return;
    } finally {
      if (mounted && _attempt == token) {
        setState(() {
          _stage = _Stage.choose;
          _code = null;
          _connection = null;
        });
      }
    }
    if (!mounted) return;
    final done = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => SyncImportPage(ws, incoming)),
    );
    if (!mounted) return;
    if (done == true) {
      Navigator.pop(context);
    } else {
      unawaited(_probeLocalSessions());
    }
  }

  void _back() {
    if (_stage == _Stage.pairing) {
      _offer?.stop();
      return;
    }
    _attempt++;
    if (_progress != null) {
      setState(() {
        _progress = null;
        _withoutSessions.clear();
      });
      return;
    }
    _connection?.destroy();
    setState(() {
      _connection = null;
      _code = null;
      _stage = _Stage.choose;
    });
  }

  Future<void> _scan() async {
    var found = false;
    final text = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: const Text('扫描 MultiNest 配对码')),
          body: MobileScanner(
            onDetect: (capture) {
              final raw = capture.barcodes.firstOrNull?.rawValue;
              if (!found &&
                  raw != null &&
                  raw.startsWith('MN1:') &&
                  ctx.mounted) {
                found = true;
                Navigator.pop(ctx, raw);
              }
            },
          ),
        ),
      ),
    );
    if (!mounted || text == null) return;
    _input.text = text;
    await _receive();
  }

  Widget _siteGroup(Site site) {
    final accounts = ws.accounts.where((a) => a.site == site).toList();
    final selected = accounts.where((a) => _ids.contains(a.id)).length;
    final explicit = _sites.contains(site.id);
    final all = accounts.isEmpty ? explicit : selected == accounts.length;
    final some = selected > 0 || explicit;
    void toggle(bool? _) {
      setState(() {
        final group = accounts.map((a) => a.id);
        if (all) {
          _sites.remove(site.id);
          _ids.removeAll(group);
        } else {
          _sites.add(site.id);
          _ids.addAll(group);
        }
      });
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: accounts.isEmpty
          ? CheckboxListTile(
              title: Text(site.name),
              subtitle: const Text('仅平台配置'),
              controlAffinity: ListTileControlAffinity.leading,
              value: all,
              onChanged: toggle,
            )
          : ExpansionTile(
              key: PageStorageKey(site.id),
              initiallyExpanded: ws.sites.length <= 3,
              shape: const Border(),
              tilePadding: const EdgeInsets.only(left: 4, right: 12),
              leading: Checkbox(
                semanticLabel: '全选${site.name}',
                value: all
                    ? true
                    : some
                    ? null
                    : false,
                tristate: true,
                onChanged: toggle,
              ),
              title: Text(site.name),
              subtitle: Text(
                selected == 0 && explicit
                    ? '仅平台配置'
                    : '已选 $selected / ${accounts.length} 个账号',
              ),
              children: [
                for (final account in accounts)
                  CheckboxListTile(
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: const EdgeInsets.only(left: 24, right: 12),
                    title: Text(account.name),
                    subtitle: Text(switch (_sessionPresence[account.id]) {
                      true => '检测到本地登录数据',
                      false => '未检测到本地登录数据',
                      null => '正在检测登录数据…',
                    }),
                    value: _ids.contains(account.id),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        _ids.add(account.id);
                      } else {
                        _ids.remove(account.id);
                      }
                    }),
                  ),
              ],
            ),
    );
  }

  String _summary(SharedWorkspace selection) =>
      '已选 ${selection.sites.length} 个平台 · ${selection.accounts.length} 个账号';

  Widget _selection() {
    final selected = _selected;
    return SyncStep(
      number: 1,
      title: '选择平台和账号',
      description: '两台设备需连接同一局域网。勾选平台可全选账号，也可展开单独选择。',
      summary: _summary(selected),
      action: FilledButton(
        onPressed: selected.sites.isEmpty ? null : _review,
        child: const Text('下一步'),
      ),
      children: [for (final site in ws.sites) _siteGroup(site)],
    );
  }

  Widget _confirmation() {
    final selected = _selected;
    return SyncStep(
      key: const ValueKey('confirm'),
      number: 2,
      title: '确认同步内容',
      description: '端到端加密传输平台配置、账号备注和排序。网址保留路径，移除查询参数和片段。',
      error: _sendError,
      progress: _progress,
      summary:
          '${_summary(selected)} · ${_includeSessions ? "尝试同步登录状态" : "仅配置"}',
      secondary: TextButton(
        onPressed: _back,
        child: Text(_progress == null ? '上一步' : '取消准备'),
      ),
      action: FilledButton(
        onPressed: _findingNetwork
            ? null
            : _address == null
            ? _review
            : _start,
        child: Text(
          _findingNetwork
              ? '检测网络中…'
              : _address == null
              ? '重新检测网络'
              : '生成配对码',
        ),
      ),
      children: [
        if (selected.accounts.isNotEmpty)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            elevation: 0,
            child: SwitchListTile(
              title: const Text('同步登录状态'),
              subtitle: const Text('同时传输可用的 Cookie、本地存储及桌面版偏好。'),
              value: _includeSessions,
              onChanged: _progress == null
                  ? (v) => setState(() => _includeSessions = v)
                  : null,
            ),
          ),
        if (_includeSessions)
          SyncNotice(
            '接收方可能直接使用这些账号，仅发送到本人的可信设备。部分网站仍需重新登录。${Platform.isAndroid ? "Android 仅能读取已访问域名的 Cookie。" : ""}',
            alert: true,
          ),
        if (_addresses.length > 1)
          DropdownButtonFormField<InternetAddress>(
            decoration: const InputDecoration(labelText: '发送地址'),
            initialValue: _address,
            isExpanded: true,
            items: [
              for (final ip in _addresses)
                DropdownMenuItem(value: ip, child: Text(ip.address)),
            ],
            onChanged: _progress != null
                ? null
                : (ip) => setState(() => _address = ip),
          ),
        for (final site in selected.sites)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(site.name),
            subtitle: Text(
              [
                SharedWorkspace.cleanUrl(site.url).toString(),
                selected.accounts
                    .where((a) => a.site == site)
                    .map((a) => a.name)
                    .join('、'),
              ].where((line) => line.isNotEmpty).join('\n'),
            ),
          ),
      ],
    );
  }

  Widget _verificationCode() => Center(
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        _code!,
        style: Theme.of(context).textTheme.displayMedium?.copyWith(
          fontWeight: FontWeight.bold,
          letterSpacing: 6,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    ),
  );

  Widget _pairing() {
    final session = _offer!;
    final verify = _peer != null;
    final sending = _approval?.isCompleted == true;
    return SyncStep(
      key: ValueKey(verify),
      number: verify ? 4 : 3,
      title: verify ? '核对数字并发送' : '等待接收设备配对',
      description: verify
          ? '设备 $_peer 请求接收。请核对两端的六位数字，若不一致请结束配对。'
          : '在另一台设备打开「局域网同步 → 接收」，扫码或粘贴一次性配对码。请勿公开分享。',
      summary: _exported == 0 ? '仅发送配置' : '包含 $_exported 个账号的登录状态',
      progress: sending ? '正在发送…' : null,
      secondary: TextButton(onPressed: session.stop, child: const Text('结束配对')),
      action: verify
          ? FilledButton(
              onPressed: sending
                  ? null
                  : () {
                      _approval!.complete(true);
                      setState(() {});
                    },
              child: const Text('数字一致，允许发送'),
            )
          : OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: session.invitation.text),
                );
                if (!mounted || session != _offer) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('配对码已复制，请仅交给可信设备。')),
                );
              },
              icon: const Icon(Icons.copy),
              label: const Text('复制配对码'),
            ),
      children: [
        if (verify) ...[
          _verificationCode(),
          if (!sending && _verifyUntil != null)
            PairingCountdown(_verifyUntil!, verification: true),
        ] else ...[
          Center(
            child: QrImageView(
              data: session.invitation.text,
              backgroundColor: Colors.white,
              size: 220,
            ),
          ),
          const SizedBox(height: 12),
          PairingCountdown(_expiresAt),
          Center(child: Text('发送地址 · ${_address!.address}')),
        ],
        const SizedBox(height: 16),
        if (_exported > 0)
          SyncNotice(
            '包含 $_exported 个账号的登录状态。接收方可能直接使用账号，请确认对方是本人可信设备。',
            alert: true,
          ),
        SyncDetails('未提取到登录状态，仅发送配置', _withoutSessions, expanded: true),
      ],
    );
  }

  Widget _sent() => SyncStep(
    key: const ValueKey('sent'),
    number: 4,
    title: '发送完成',
    description: '请在接收设备上核对变更并确认导入。',
    action: FilledButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('完成'),
    ),
    secondary: TextButton(onPressed: _back, child: const Text('再次发送')),
    children: [
      SyncNotice(
        '${_summary(_selected)}。${_exported == 0 ? "本次仅发送配置。" : "已发送 $_exported 个账号的登录状态。"}',
      ),
      SyncDetails('未提取到登录状态，仅发送配置', _withoutSessions, expanded: true),
    ],
  );

  Widget _receiver() => SyncStep(
    number: 1,
    title: '连接发送设备',
    description: '两台设备需连接同一局域网。请先在发送端选择内容并生成配对码。',
    error: _receiveError,
    action: ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (_, value, _) => FilledButton(
        onPressed: value.text.trim().isEmpty ? null : _receive,
        child: const Text('连接并预览'),
      ),
    ),
    children: [
      if (Platform.isAndroid || Platform.isIOS) ...[
        OutlinedButton.icon(
          onPressed: _scan,
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('扫描配对码'),
        ),
        const SizedBox(height: 16),
      ],
      TextField(
        controller: _input,
        autocorrect: false,
        enableSuggestions: false,
        obscureText: true,
        onSubmitted: (value) {
          if (value.trim().isNotEmpty) _receive();
        },
        decoration: const InputDecoration(
          labelText: '粘贴一次性配对码',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 16),
      const SyncNotice('连接后需要核对数字。确认导入前不会更改本机账号。'),
    ],
  );

  Widget _receiving() => SyncStep(
    number: 2,
    title: _code == null ? '正在连接…' : '核对六位数字',
    description: _code == null
        ? '正在连接发送设备，请稍候。'
        : '两端数字一致后，在发送端允许发送。若不一致，请立即取消连接。',
    action: OutlinedButton(onPressed: _back, child: const Text('取消连接')),
    children: [
      if (_code != null) _verificationCode(),
      const SizedBox(height: 20),
      const LinearProgressIndicator(),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final choosing = _stage == _Stage.choose;
    return DefaultTabController(
      length: 2,
      child: PopScope(
        canPop: choosing || _stage == _Stage.sent,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _back();
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              choosing
                  ? '局域网同步'
                  : _stage == _Stage.receiving
                  ? '接收同步'
                  : '发送同步',
            ),
            bottom: choosing
                ? const TabBar(
                    tabs: [
                      Tab(text: '发送'),
                      Tab(text: '接收'),
                    ],
                  )
                : null,
          ),
          body: SafeArea(
            child: switch (_stage) {
              _Stage.choose => TabBarView(
                children: [_selection(), _receiver()],
              ),
              _Stage.confirm => _confirmation(),
              _Stage.pairing => _pairing(),
              _Stage.sent => _sent(),
              _Stage.receiving => _receiving(),
            },
          ),
        ),
      ),
    );
  }
}

/// The same lifetime is supplied to LanOffer. Use an absolute deadline so
/// backgrounding the app or delayed timer ticks never extend the visible time.
class PairingCountdown extends StatefulWidget {
  const PairingCountdown(
    this.expiresAt, {
    super.key,
    this.verification = false,
  });
  final DateTime expiresAt;
  final bool verification;

  @override
  State<PairingCountdown> createState() => _PairingCountdownState();
}

class _PairingCountdownState extends State<PairingCountdown> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!widget.expiresAt.isAfter(DateTime.now())) timer.cancel();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.expiresAt
        .difference(DateTime.now())
        .inMilliseconds;
    final seconds = (remaining / 1000).ceil().clamp(0, 120);
    final time =
        '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, "0")}';
    return Text(
      '${widget.verification ? '核对剩余' : '配对码剩余'} $time',
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }
}
