import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'site.dart';

class Account {
  const Account(this.id, this.name, this.site);
  final String id;
  final String name;
  final Site site;

  // Only generated UUIDs may be used as browser directory names.
  static final _valid = RegExp(
    r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
  );
  static bool validId(String id) => _valid.hasMatch(id);
}

class Workspace extends ChangeNotifier {
  Workspace(this._prefs, {this.templates = const []}) {
    mode = ThemeMode.values.firstWhere(
      (m) => m.name == _prefs.getString('appearance'),
      orElse: () => ThemeMode.system,
    );
    final current = _prefs.getString(storageKey);
    final legacy = current == null;
    final data =
        jsonDecode(
              current ?? _prefs.getString('workspace') ?? '{"accounts":[]}',
            )
            as Map;
    if (legacy) {
      sites.add(Site.muse);
    } else {
      if (data['version'] != 2) {
        throw const FormatException('Unsupported workspace');
      }
      for (final row in data['sites'] as List) {
        final site = Site.fromJson(row);
        if (sites.any((s) => s.id == site.id)) {
          throw const FormatException('Duplicate site');
        }
        sites.add(site);
      }
      if (sites.isEmpty) throw const FormatException('Missing sites');
    }
    for (final row in data['accounts'] as List) {
      final id = row['id'] as String;
      if (!Account.validId(id) || accounts.any((a) => a.id == id)) {
        throw const FormatException('Invalid account');
      }
      final site = legacy
          ? Site.muse
          : sites.singleWhere((s) => s.id == row['site']);
      accounts.add(Account(id, row['name'], site));
    }
    active =
        accounts.where((a) => a.id == data['active']).firstOrNull ??
        accounts.firstOrNull;
    for (final account in accounts) {
      if (data['recent']?[account.site.id] == account.id) {
        _recent[account.site.id] = account.id;
      }
    }
    if (active != null) _recent[active!.site.id] = active!.id;
    final desktop = data['desktopMode'];
    if (desktop is Map) {
      for (final entry in desktop.entries) {
        if (entry.key is String && entry.value is bool) {
          _desktopMode[entry.key as String] = entry.value as bool;
        }
      }
    }
    pendingRemoval.addAll(
      List<String>.from(
        data['pending'] ?? [],
      ).where((id) => Account.validId(id) && !accounts.any((a) => a.id == id)),
    );
  }

  static const storageKey = 'multinest.workspace.v2';
  final SharedPreferences _prefs;
  final List<Site> templates;
  final sites = <Site>[];
  final accounts = <Account>[];
  final pendingRemoval = <String>{};
  final _recent = <String, String>{};
  final _desktopMode = <String, bool>{};
  late ThemeMode mode;
  Account? active;
  bool saveFailed = false;

  Future<void> migrateIfNeeded() async {
    if (!_prefs.containsKey(storageKey) && _prefs.containsKey('workspace')) {
      if (!await _save()) throw StateError('Migration failed');
      await _prefs.reload();
      if (_prefs.getString(storageKey) != _encode()) {
        throw StateError('Migration verification failed');
      }
    }
  }

  Future<bool> setMode(ThemeMode value) {
    mode = value;
    return _persist('appearance', mode.name);
  }

  bool hasSite(String name, Uri url) => sites.any(
    (s) => s.name.toLowerCase() == name.trim().toLowerCase() || s.url == url,
  );

  Future<bool> addSite(Site site) {
    if (sites.any((s) => s.id == site.id) || hasSite(site.name, site.url)) {
      throw ArgumentError('Duplicate site');
    }
    sites.add(site);
    return _save();
  }

  Site customSite(String name, String url) => Site.fromJson({
    'id': const Uuid().v4(),
    'name': name,
    'url': url,
    'category': '自定义',
    'color': '14786E',
  });

  Future<bool> removeSite(Site site) {
    if (sites.length <= 1 ||
        accounts.any((a) => a.site == site) ||
        !sites.remove(site)) {
      return Future.value(false);
    }
    _recent.remove(site.id);
    _desktopMode.remove(site.id);
    return _save();
  }

  bool prefersDesktopOnMobile(Site site) {
    final override = _desktopMode[site.id];
    if (override != null) return override;
    if (site.desktopOnMobile) return true;
    return templates.any(
      (t) =>
          (t.id == site.id || t.url.origin == site.url.origin) &&
          t.desktopOnMobile,
    );
  }

  Future<bool> setDesktopMode(Site site, bool enabled) {
    _desktopMode[site.id] = enabled;
    return _save();
  }

  Account? lastFor(Site site) {
    final group = accounts.where((a) => a.site == site);
    return group.where((a) => a.id == _recent[site.id]).firstOrNull ??
        group.firstOrNull;
  }

  Future<bool> add(String name, {Site? site}) {
    final account = Account(
      const Uuid().v4(),
      name.trim(),
      site ?? active?.site ?? sites.first,
    );
    accounts.add(account);
    return select(account);
  }

  Future<bool> select(Account account) {
    active = account;
    _recent[account.site.id] = account.id;
    return _save();
  }

  Future<bool> rename(Account account, String name) {
    final updated = Account(account.id, name.trim(), account.site);
    accounts[accounts.indexOf(account)] = updated;
    if (active == account) active = updated;
    return _save();
  }

  // Replace only the visible slots, leaving the other sites in order.
  Future<bool> reorder(List<Account> visible, int from, int to) {
    final slots = visible.map(accounts.indexOf).toList();
    final ordered = visible.toList();
    ordered.insert(to > from ? to - 1 : to, ordered.removeAt(from));
    for (var i = 0; i < slots.length; i++) {
      accounts[slots[i]] = ordered[i];
    }
    return _save();
  }

  Future<bool> remove(Account account) {
    if (!accounts.remove(account)) return Future.value(false);
    if (_recent[account.site.id] == account.id) _recent.remove(account.site.id);
    if (active == account) {
      active = lastFor(account.site) ?? accounts.firstOrNull;
      if (active != null) _recent[active!.site.id] = active!.id;
    }
    pendingRemoval.add(account.id);
    return _save();
  }

  // WebView2 and Android can hold a profile open until the process exits.
  Future<void> cleanUp(Future<void> Function(String) delete) async {
    for (final id in pendingRemoval.toList()) {
      try {
        await delete(id);
      } on Exception {
        continue;
      }
      pendingRemoval.remove(id);
      await _save();
    }
  }

  String _encode() => jsonEncode({
    'version': 2,
    'sites': [for (final site in sites) site.toJson()],
    'accounts': [
      for (final a in accounts) {'id': a.id, 'name': a.name, 'site': a.site.id},
    ],
    'active': active?.id,
    'recent': _recent,
    if (_desktopMode.isNotEmpty) 'desktopMode': _desktopMode,
    'pending': pendingRemoval.toList(),
  });

  Future<bool> _save() => _persist(storageKey, _encode());

  final _failedKeys = <String>{};
  Future<bool> _persist(String key, String value) async {
    notifyListeners();
    try {
      if (await _prefs.setString(key, value)) {
        _failedKeys.remove(key);
      } else {
        _failedKeys.add(key);
      }
    } on Exception {
      _failedKeys.add(key);
    }
    if (saveFailed != _failedKeys.isNotEmpty) {
      saveFailed = _failedKeys.isNotEmpty;
      notifyListeners();
    }
    return !_failedKeys.contains(key);
  }
}
