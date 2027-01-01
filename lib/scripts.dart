import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:uuid/uuid.dart';

export 'script_network.dart';

const translationUrl =
    'https://download.immersivetranslate.com/immersive-translate.user.js';
const scriptLimit = 12 * 1024 * 1024;

class Script {
  Script._(
    this.source,
    this.id,
    this.meta,
    this.accounts,
    this.enabled,
    this.url,
  );
  final String source, id;
  final Map<String, List<String>> meta;
  final Set<String> accounts;
  final bool enabled;
  final String? url;
  String get name => meta['name:zh-CN']?.first ?? meta['name']!.first;
  String get version => meta['version']?.first ?? '未标版本';
  late final digest = sha256.convert(utf8.encode(source)).toString();
  List<String> get grants => meta['grant'] ?? [];
  Set<String> get hosts => (meta['connect'] ?? [])
      .map((s) => s.toLowerCase())
      .where((s) => RegExp(r'^[a-z0-9.-]+\.[a-z]{2,}$').hasMatch(s))
      .toSet();
  bool get canRequest =>
      grants.any((g) => g == 'GM_xmlhttpRequest' || g == 'GM.xmlHttpRequest');
  static const supported = {
    'none',
    'GM_info',
    'GM.info',
    'GM.getValue',
    'GM.setValue',
    'GM.deleteValue',
    'GM.listValues',
    'GM_addStyle',
    'GM.addStyle',
    'GM.addElement',
    'GM_addElement',
    'GM_getValue',
    'GM_setValue',
    'GM_deleteValue',
    'GM_listValues',
    'GM_addValueChangeListener',
    'GM_removeValueChangeListener',
    'GM.addValueChangeListener',
    'GM.removeValueChangeListener',
    'GM_registerMenuCommand',
    'GM.registerMenuCommand',
    'GM_unregisterMenuCommand',
    'GM.unregisterMenuCommand',
    'GM_openInTab',
    'GM.openInTab',
    'GM_xmlhttpRequest',
    'GM.xmlHttpRequest',
  };
  factory Script.parse(
    String source, {
    String? url,
    String? id,
    Set<String> accounts = const {},
    bool enabled = false,
  }) {
    if (source.length > scriptLimit ||
        utf8.encode(source).length > scriptLimit) {
      throw const FormatException('脚本超过 12 MB');
    }
    final end = source.indexOf('// ==/UserScript==');
    if (end < 0 ||
        end > 65536 ||
        !source.trimLeft().startsWith('// ==UserScript==')) {
      throw const FormatException('缺少 UserScript 元数据头');
    }
    final meta = <String, List<String>>{};
    for (final line in const LineSplitter().convert(source.substring(0, end))) {
      final m = RegExp(r'^\s*//\s*@(\S+)\s+(.+)$').firstMatch(line);
      if (m != null) (meta[m[1]!] ??= []).add(m[2]!.trim());
    }
    if ((meta['name']?.first ?? '').isEmpty) {
      throw const FormatException('缺少 @name');
    }
    // Only Tampermonkey on Chrome MV3 needs this redirect workaround.
    // MultiNest's own HTTP client runs requests concurrently. Never fetch it.
    const mv3Patch =
        'https://raw.githubusercontent.com/Tampermonkey/utils/refs/heads/main/requires/gh_2215_make_GM_xhr_more_parallel_again.js';
    if (meta.containsKey('resource') ||
        (meta['require'] ?? []).any((v) => v != mv3Patch)) {
      throw const FormatException('暂不支持外部脚本或资源');
    }
    for (final g in meta['grant'] ?? <String>[]) {
      if (!supported.contains(g)) throw FormatException('暂不支持 $g');
    }
    if (![
      'document-end',
      'document-idle',
      null,
    ].contains(meta['run-at']?.first)) {
      throw const FormatException('目前仅支持网页加载后运行的脚本');
    }
    for (final k in ['match', 'include', 'exclude', 'exclude-match']) {
      for (final v in meta[k] ?? <String>[]) {
        if (v.length > 1024 ||
            v.startsWith('/') ||
            '*'.allMatches(v).length > 24) {
          throw FormatException('不支持的 @$k 地址规则');
        }
      }
    }
    return Script._(
      source,
      id ?? const Uuid().v4(),
      meta,
      accounts,
      enabled,
      url,
    );
  }
  Script configure(Set<String> ids, bool on) =>
      Script._(source, id, meta, Set.unmodifiable(ids), on, url);
  bool matches(Uri uri, Uri home, String account) {
    if (!enabled ||
        !accounts.contains(account) ||
        uri.scheme != 'https' ||
        uri.origin != home.origin) {
      return false;
    }
    final href = uri.removeFragment().toString();
    bool glob(String pattern, String value) {
      // A linear scan avoids running untrusted regular expressions.
      final parts = pattern.split('*');
      if (parts.length == 1) return value == pattern;
      if (!value.startsWith(parts.first) || !value.endsWith(parts.last)) {
        return false;
      }
      var pos = parts.first.length;
      for (final part in parts.skip(1).take(parts.length - 2)) {
        final next = value.indexOf(part, pos);
        if (next < 0) return false;
        pos = next + part.length;
      }
      return pos <= value.length - parts.last.length;
    }

    bool match(String pattern) {
      if (pattern == '<all_urls>') return true;
      final separator = pattern.indexOf('://');
      if (separator < 0) return glob(pattern, href);
      final scheme = pattern.substring(0, separator).toLowerCase();
      if (scheme != '*' && scheme != uri.scheme) return false;
      final start = separator + 3;
      final slash = pattern.indexOf('/', start);
      if (slash < 0) return glob(pattern, href);
      // A host wildcard cannot consume a path segment. A leading "*."
      // also includes the apex domain, including in exclusion rules.
      final host = pattern.substring(start, slash).toLowerCase();
      final target = host.contains(':') ? uri.authority : uri.host;
      if (!glob(host, target) &&
          !(host.startsWith('*.') && target == host.substring(2))) {
        return false;
      }
      final path = uri.path.isEmpty ? '/' : uri.path;
      return glob(
        pattern.substring(slash),
        uri.hasQuery ? '$path?${uri.query}' : path,
      );
    }

    final include = [...?meta['match'], ...?meta['include']];
    return (include.isEmpty || include.any(match)) &&
        ![...?meta['exclude'], ...?meta['exclude-match']].any(match);
  }
}

class ScriptStore extends ChangeNotifier {
  ScriptStore(this.directory);
  final Directory directory;
  List<Script> scripts = [];
  String? warning;

  // Only the current documents report failures. Keep this asynchronous and
  // separate from configuration notifications, which can reload WebViews.
  final _failures = <String, Set<String>>{};
  final _status = StreamController<void>.broadcast();
  Stream<void> get statusChanges => _status.stream;

  bool failed(String accountId, String scriptId) =>
      _failures[accountId]?.contains(scriptId) ?? false;

  void reportFailure(String accountId, String scriptId) {
    if ((_failures[accountId] ??= {}).add(scriptId)) _status.add(null);
  }

  void clearFailures(String accountId) {
    if (_failures.remove(accountId) != null) _status.add(null);
  }

  @override
  void dispose() {
    _status.close();
    super.dispose();
  }

  static Future<ScriptStore> open() async {
    final root = Platform.isWindows
        ? await PathProviderWindows().getApplicationSupportPath()
        : await const MethodChannel(
            'muse/browser',
          ).invokeMethod<String>('support');
    if (root == null) throw const FileSystemException();
    final store = ScriptStore(Directory('$root/MultiNestScripts'));
    await store.load();
    return store;
  }

  File get index => File('${directory.path}/index.json');
  Future<void> load() async {
    if (!await index.exists()) return;
    try {
      final list = <Script>[];
      for (final row in jsonDecode(await index.readAsString()) as List) {
        final hash = row['hash'] as String;
        if (!RegExp('^[a-f0-9]{64}\$').hasMatch(hash) ||
            !Uuid.isValidUUID(fromString: row['id'])) {
          throw const FormatException();
        }
        final src = await _source(hash).readAsString();
        final item = Script.parse(
          src,
          url: row['url'],
          id: row['id'],
          accounts: Set<String>.from(row['accounts']),
          enabled: row['enabled'],
        );
        if (item.digest != hash) throw const FormatException();
        list.add(item);
      }
      scripts = list;
    } catch (_) {
      warning = '扩展配置损坏，已暂停加载。请检查本机脚本目录。';
    }
  }

  File _source(String hash) => File('${directory.path}/$hash.user.js');
  Future<void> _write(File target, String content) async {
    await directory.create(recursive: true);
    final tmp = File('${target.path}.${const Uuid().v4()}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(target.path);
  }

  Future<void> save(Script script, {bool remove = false}) async {
    if (warning != null) throw const FormatException('扩展存储不可用');
    final previous = scripts.where((s) => s.id == script.id).firstOrNull;
    final list = [
      for (final s in scripts)
        if (s.id != script.id) s else if (!remove) script,
      if (previous == null && !remove) script,
    ];
    if (!remove && previous?.digest != script.digest) {
      await _write(_source(script.digest), script.source);
    }
    await _write(
      index,
      jsonEncode([
        for (final s in list)
          {
            'id': s.id,
            'hash': s.digest,
            'url': s.url,
            'accounts': s.accounts.toList(),
            'enabled': s.enabled,
          },
      ]),
    );
    scripts = list;
    notifyListeners();
    if (previous != null && !list.any((s) => s.digest == previous.digest)) {
      try {
        await _source(previous.digest).delete();
      } on FileSystemException {
        /* Unreferenced source only. */
      }
    }
    if (remove) await clearData(script.id);
  }

  Future<void> clearData(String id) async {
    if (!await directory.exists()) return;
    await for (final file in directory.list(followLinks: false)) {
      if (file is File &&
          file.path.endsWith('.json') &&
          file.uri.pathSegments.last.split('.').take(2).contains(id)) {
        await file.delete();
      }
    }
  }

  File _file(String account, Script script) =>
      File('${directory.path}/$account.${script.id}.json');
  Future<Map<String, dynamic>> values(String account, Script script) async {
    final f = _file(account, script);
    return await f.exists()
        ? jsonDecode(await f.readAsString())
        : <String, dynamic>{};
  }

  Future<void> writeValues(String account, Script script, Map values) async {
    final data = jsonEncode(values);
    if (data.length > 1024 * 1024) throw const FormatException('脚本存储过大');
    await _write(_file(account, script), data);
  }
}
