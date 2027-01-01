import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';
import 'scripts.dart';
import 'workspace.dart';

typedef ScriptMenuItem = ({String label, String command});

class ScriptSession {
  ScriptSession(this.account, this.store, this.evaluate, this.refresh);
  final Account account;
  final ScriptStore store;
  final Future<bool> Function(String) evaluate;
  final void Function() refresh;
  final _tickets = <String, Script>{};
  final _menus = <String, List<ScriptMenuItem>>{};
  List<ScriptMenuItem> get menu => _menus.values.expand((x) => x).toList();
  List<Script> get active => store.scripts
      .where((s) => s.enabled && s.accounts.contains(account.id))
      .toList();
  final errors = <String>{};
  int _epoch = 0, _pending = 0;
  Future<void> _writes = Future.value();
  bool _started = false;
  void clear() {
    _epoch++;
    _tickets.clear();
    _menus.clear();
    errors.clear();
    store.clearFailures(account.id);
    _started = false;
  }

  Future<void> document(String? location) async {
    final uri = Uri.tryParse(location ?? '');
    if (_started ||
        uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.origin != account.site.url.origin) {
      return;
    }
    _started = true;
    final epoch = _epoch;
    for (final script in active) {
      if (epoch != _epoch) return;
      if (!script.matches(uri, account.site.url, account.id)) continue;
      try {
        final runtime = await rootBundle.loadString('assets/userscript.js');
        await _writes;
        final values = await store.values(account.id, script);
        if (epoch != _epoch) return;
        final ticket = const Uuid().v4();
        _tickets[ticket] = script;
        final data = {
          'ticket': ticket,
          'origin': uri.origin,
          'href': location,
          'host': Platform.isAndroid
              ? 'android'
              : Platform.isWindows
              ? 'windows'
              : 'apple',
          'values': values,
          'grants': script.grants,
          'script': {
            'id': script.id,
            'name': script.meta['name']!.first,
            'version': script.version,
            'namespace': script.meta['namespace']?.first ?? '',
          },
          'header': script.source.substring(
            0,
            script.source.indexOf('// ==/UserScript==') +
                '// ==/UserScript=='.length,
          ),
        };
        final source = runtime
            .replaceFirst('/*CONFIG*/', jsonEncode(data))
            .replaceFirst('/*SOURCE*/', script.source);
        if (!await evaluate(source)) throw const FormatException();
      } catch (_) {
        if (epoch != _epoch) return;
        errors.add(script.name);
        store.reportFailure(account.id, script.id);
        refresh();
      }
    }
    if (epoch == _epoch) refresh();
  }

  bool _permitted(Script script) =>
      active.any((s) => s.id == script.id && s.digest == script.digest);

  Future<String> message(String raw) async {
    String? id;
    final epoch = _epoch;
    try {
      if (raw.length > 2097152 || _tickets.isEmpty) {
        throw const FormatException();
      }
      final request = jsonDecode(raw) as Map;
      id = request['id'] as String;
      final script = _tickets[request['ticket']];
      if (script == null || id.length > 80 || !_permitted(script)) {
        throw const FormatException();
      }
      final data = request['data'];
      Object? result;
      switch (request['type']) {
        case 'http':
          if (!script.canRequest || _pending >= 16) {
            throw const FormatException();
          }
          _pending++;
          try {
            result = await scriptRequest(
              Uri.parse(data['url']),
              script.hosts,
              data,
              translation: script.url == translationUrl,
            );
          } finally {
            _pending--;
          }
        case 'store':
          if (!script.grants.any(
            (g) => g.endsWith('setValue') || g.endsWith('deleteValue'),
          )) {
            throw const FormatException();
          }
          final save = _writes.then((_) async {
            if (_permitted(script)) {
              await store.writeValues(account.id, script, data as Map);
            }
          });
          _writes = save.catchError((Object _) {});
          await save;
        case 'menu':
          if (!script.grants.any((g) => g.endsWith('registerMenuCommand'))) {
            throw const FormatException();
          }
          _menus[script.id] = [
            for (final item in (data as List).take(32))
              if (item[0] is int && item[1] is String)
                (
                  label: (item[1] as String).characters.take(72).toString(),
                  command: 'window["__mn_${script.id}"]?.(${item[0]})',
                ),
          ];
          refresh();
        default:
          throw const FormatException();
      }
      if (epoch == _epoch && _permitted(script)) {
        return jsonEncode({'ok': true, 'id': id, 'value': result});
      }
    } catch (_) {
      /* Never send native network or filesystem details to the page. */
    }
    return jsonEncode({'ok': false, 'id': id});
  }
}
