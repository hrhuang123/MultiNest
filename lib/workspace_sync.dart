part of 'workspace.dart';

/// Only the explicit portable fields below cross the network. Never export
/// Workspace._encode(), which includes local state and pending deletions.
class SharedWorkspace {
  SharedWorkspace._(
    this.sites,
    this.accounts, {
    this.sessions = const {},
    this.desktopModes = const {},
  });

  final List<Site> sites;
  final List<Account> accounts;

  /// Optional per-account session snapshots keyed by `account.syncId`.
  final Map<String, AccountSession> sessions;

  /// Optional per-site desktop-mode preference keyed by `site.id`.
  final Map<String, bool> desktopModes;

  bool get hasSessions => sessions.isNotEmpty;

  static Uri cleanUrl(Uri url) => Uri(
    scheme: 'https',
    host: url.host,
    port: url.hasPort ? url.port : null,
    path: url.path,
  );

  factory SharedWorkspace.select(
    Workspace ws,
    Set<String> siteIds,
    Set<String> ids, {
    Map<String, AccountSession> sessions = const {},
    bool includeDesktopModes = false,
  }) {
    final accounts = ws.accounts.where((a) => ids.contains(a.id)).toList();
    final sites = ws.sites
        .where(
          (s) => siteIds.contains(s.id) || accounts.any((a) => a.site == s),
        )
        .toList();
    final selectedSyncIds = accounts.map((a) => a.syncId).toSet();
    final filteredSessions = <String, AccountSession>{
      for (final entry in sessions.entries)
        if (selectedSyncIds.contains(entry.key) && !entry.value.isEmpty)
          entry.key: entry.value,
    };
    final modes = <String, bool>{
      if (includeDesktopModes)
        for (final s in sites)
          if (ws._desktopMode.containsKey(s.id)) s.id: ws._desktopMode[s.id]!,
    };
    return SharedWorkspace._(
      sites,
      accounts,
      sessions: filteredSessions,
      desktopModes: modes,
    );
  }

  String encode() {
    final v2 = sessions.isNotEmpty || desktopModes.isNotEmpty;
    return jsonEncode({
      'version': v2 ? 2 : 1,
      'sites': [
        for (final s in sites)
          {
            'id': s.id,
            'url': cleanUrl(s.url).toString(),
            'name': s.name,
            'color': s.toJson()['color'],
          },
      ],
      'accounts': [
        for (final a in accounts)
          {'key': a.syncId, 'name': a.name, 'site': a.site.id},
      ],
      if (v2 && desktopModes.isNotEmpty) 'desktopModes': desktopModes,
      if (v2 && sessions.isNotEmpty)
        'sessions': [for (final s in sessions.values) s.toJson()],
    });
  }

  factory SharedWorkspace.decode(String text) {
    try {
      final map = jsonDecode(text) as Map;
      final version = map['version'];
      if ((version != 1 && version != 2) ||
          map['sites'] is! List ||
          map['accounts'] is! List ||
          map['sites'].length > 200 ||
          map['accounts'].length > 1000) {
        throw const FormatException();
      }
      final sites = <Site>[], accounts = <Account>[];
      String label(dynamic x, int max) {
        if (x is! String ||
            x.trim().isEmpty ||
            x.length > max ||
            RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]').hasMatch(x)) {
          throw const FormatException();
        }
        return x.trim();
      }

      for (final row in map['sites']) {
        final site = Site.fromJson({
          'id': label(row['id'], 80),
          'name': label(row['name'], 128),
          'url': label(row['url'], 2048),
          'color': row['color'],
          'category': '自定义',
        });
        if (site.url.hasQuery ||
            site.url.hasFragment ||
            sites.any((s) => s.id == site.id || s.url == site.url)) {
          throw const FormatException();
        }
        sites.add(site);
      }
      for (final row in map['accounts']) {
        final key = row['key'];
        if (!Account.validId(key) || accounts.any((a) => a.syncId == key)) {
          throw const FormatException();
        }
        final site = sites.singleWhere((s) => s.id == row['site']);
        // Even a malicious peer can never choose the directory for a WebView.
        accounts.add(
          Account(
            const Uuid().v4(),
            label(row['name'], 192),
            site,
            syncId: key,
          ),
        );
      }
      if (sites.isEmpty) throw const FormatException();

      final sessions = <String, AccountSession>{};
      final desktopModes = <String, bool>{};
      if (version == 2) {
        final rawModes = map['desktopModes'];
        if (rawModes != null) {
          if (rawModes is! Map) throw const FormatException();
          final validSiteIds = sites.map((s) => s.id).toSet();
          for (final entry in rawModes.entries) {
            if (entry.key is String &&
                entry.value is bool &&
                validSiteIds.contains(entry.key)) {
              desktopModes[entry.key as String] = entry.value as bool;
            }
          }
        }
        final rawSessions = map['sessions'];
        if (rawSessions != null) {
          if (rawSessions is! List || rawSessions.length > accounts.length) {
            throw const FormatException();
          }
          final validSyncIds = accounts.map((a) => a.syncId).toSet();
          for (final item in rawSessions) {
            if (item is! Map) throw const FormatException();
            final session = AccountSession.fromJson(item);
            if (!validSyncIds.contains(session.syncId) ||
                sessions.containsKey(session.syncId)) {
              throw const FormatException();
            }
            if (!session.isEmpty) {
              sessions[session.syncId] = session;
            }
          }
        }
      }

      return SharedWorkspace._(
        sites,
        accounts,
        sessions: sessions,
        desktopModes: desktopModes,
      );
    } catch (_) {
      throw const FormatException('无法识别的账号配置');
    }
  }
}

enum SyncChange { addition, update, overwrite }

class SyncPlan {
  SyncPlan._(
    this._before,
    this.sites,
    this.accounts,
    this.groupedChanges,
    this.conflicts,
    this.sessions,
    this.desktopModes,
    this.existingSessionMatches,
  );
  final String _before;
  final List<Site> sites;
  final List<Account> accounts;
  final Map<SyncChange, List<String>> groupedChanges;
  late final List<String> changes = groupedChanges.values
      .expand((items) => items)
      .toList();
  final List<String> conflicts;

  /// Sessions queued for hydration keyed by target **local** `Account.id`.
  final Map<String, AccountSession> sessions;

  /// Desktop mode preferences to apply keyed by target **local** `Site.id`.
  final Map<String, bool> desktopModes;

  /// Count of already-synced local accounts whose incoming payload also carries
  /// a session (used by UI to decide whether to show the overwrite toggle).
  final int existingSessionMatches;
}

extension WorkspaceSync on Workspace {
  SyncPlan preview(
    SharedWorkspace incoming, {
    bool update = false,
    bool importSessions = true,
    bool overwriteSessions = false,
  }) {
    final nextSites = sites.toList(), next = accounts.toList();
    final changes = {for (final kind in SyncChange.values) kind: <String>[]};
    final conflicts = <String>[];
    final sessionsToImport = <String, AccountSession>{};
    final modesToApply = <String, bool>{};
    final mapped = <String, Site>{};
    var existingSessionMatches = 0;

    for (final remote in incoming.sites) {
      final known = [...nextSites, ...templates, Site.muse];
      if (known.any(
        (s) =>
            (s.id == remote.id ||
                s.name.toLowerCase() == remote.name.toLowerCase()) &&
            SharedWorkspace.cleanUrl(s.url) != remote.url,
      )) {
        conflicts.add('网站冲突，保留本机 · ${remote.name}');
        continue;
      }
      var local = nextSites
          .where((s) => SharedWorkspace.cleanUrl(s.url) == remote.url)
          .firstOrNull;
      if (local == null) {
        local =
            templates.where((s) => s.url == remote.url).firstOrNull ?? remote;
        nextSites.add(local);
        changes[SyncChange.addition]!.add('添加网站 · ${local.name}');
        if (incoming.desktopModes.containsKey(remote.id)) {
          modesToApply[local.id] = incoming.desktopModes[remote.id]!;
        }
      }
      mapped[remote.id] = local;
    }

    final order = <Account>[];
    for (final a in incoming.accounts) {
      final site = mapped[a.site.id];
      if (site == null) continue;
      final i = next.indexWhere((b) => b.syncId == a.syncId);
      final duplicate = next.any(
        (b) => b.site == site && b.name == a.name && b.syncId != a.syncId,
      );
      if (duplicate ||
          i >= 0 && next[i].site != site ||
          pendingRemoval.contains(a.syncId)) {
        conflicts.add('保留本机 · ${site.name} / ${a.name}');
        continue;
      }
      final incomingSession = incoming.sessions[a.syncId];
      if (i < 0) {
        final local = Account(
          const Uuid().v4(),
          a.name,
          site,
          syncId: a.syncId,
        );
        next.add(local);
        order.add(local);
        if (importSessions && incomingSession != null) {
          sessionsToImport[local.id] = incomingSession;
          changes[SyncChange.addition]!.add(
            '添加账号（含登录态） · ${site.name} / ${a.name}',
          );
        } else {
          changes[SyncChange.addition]!.add('添加账号 · ${site.name} / ${a.name}');
        }
      } else {
        final local = next[i];
        if (local.name != a.name) {
          if (update) {
            changes[SyncChange.update]!.add(
              '${site.name} · ${local.name} → ${a.name}',
            );
            next[i] = Account(local.id, a.name, site, syncId: local.syncId);
          } else {
            conflicts.add('保留备注 · ${local.name}');
          }
        }
        if (incomingSession != null) {
          existingSessionMatches++;
          if (importSessions && overwriteSessions) {
            sessionsToImport[local.id] = incomingSession;
            changes[SyncChange.overwrite]!.add(
              '更新登录态 · ${site.name} / ${next[i].name}',
            );
          } else if (importSessions) {
            conflicts.add('保留本机登录态 · ${site.name} / ${next[i].name}');
          }
        }
        order.add(next[i]);
      }
    }
    if (update) {
      final slots = order.map(next.indexOf).toList()..sort();
      if (!listEquals(slots.map((i) => next[i]).toList(), order)) {
        changes[SyncChange.update]!.add('按发送端顺序排列所选账号');
      }
      for (var i = 0; i < slots.length; i++) {
        next[slots[i]] = order[i];
      }
    }
    return SyncPlan._(
      _encode(),
      nextSites,
      next,
      changes,
      conflicts,
      sessionsToImport,
      modesToApply,
      existingSessionMatches,
    );
  }
}
