import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:uuid/uuid.dart';

import 'workspace.dart';

const _browserChannel = MethodChannel('muse/browser');

const _maxCookiesPerAccount = 500;
const _maxCookieBytes = 8192;
const _maxStorageOriginsPerAccount = 8;
const _maxStorageEntriesPerOrigin = 256;
const _maxStorageValueLength = 128 * 1024;
const _maxStorageBytesPerAccount = 1024 * 1024;
const _maxTrackedHostsPerAccount = 24;
const _pendingSessionTtl = Duration(hours: 24);

final _controlChars = RegExp(r'[\x00-\x1f\x7f]');
final _validDomain = RegExp(r'^\.?[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$');

/// Platform-independent HTTP Cookie representation shared across
/// macOS, iOS, Android, and Windows.
class SyncedCookie {
  const SyncedCookie({
    required this.name,
    required this.value,
    required this.domain,
    this.path = '/',
    this.expires,
    this.secure = true,
    this.httpOnly = false,
    this.sameSite,
  });

  final String name;
  final String value;
  final String domain;
  final String path;

  /// Unix timestamp in seconds, or null for session cookies.
  final int? expires;
  final bool secure;
  final bool httpOnly;

  /// Normalized value: 'Lax', 'Strict', 'None', or null.
  final String? sameSite;

  bool get isExpired =>
      expires != null &&
      expires! > 0 &&
      expires! * 1000 < DateTime.now().millisecondsSinceEpoch;

  String get normalizedHost =>
      domain.startsWith('.') ? domain.substring(1) : domain;

  /// Target HTTPS URL used when setting cookies via Android CookieManager
  /// or Windows CDP.
  String get targetUrl {
    final cleanPath = path.startsWith('/') ? path : '/$path';
    return 'https://$normalizedHost$cleanPath';
  }

  static String? normalizeSameSite(Object? raw) {
    if (raw == null) return null;
    final text = raw.toString().trim().toLowerCase();
    return switch (text) {
      'lax' => 'Lax',
      'strict' => 'Strict',
      'none' => 'None',
      _ => null,
    };
  }

  static SyncedCookie? tryParse(Map<Object?, Object?> raw) {
    final name = raw['name'];
    final value = raw['value'];
    final domain = raw['domain'];
    if (name is! String || value is! String || domain is! String) return null;
    final cleanName = name.trim();
    final cleanDomain = domain.trim().toLowerCase();
    if (cleanName.isEmpty ||
        cleanName.length > 256 ||
        _controlChars.hasMatch(cleanName) ||
        cleanName.contains('=') ||
        cleanName.contains(';')) {
      return null;
    }
    if (_controlChars.hasMatch(value) ||
        value.contains(';') ||
        utf8.encode(value).length > _maxCookieBytes) {
      return null;
    }
    if (cleanDomain.isEmpty ||
        cleanDomain.length > 255 ||
        !_validDomain.hasMatch(cleanDomain)) {
      return null;
    }
    final rawPath = raw['path'];
    final path = (rawPath is String &&
            rawPath.startsWith('/') &&
            rawPath.length <= 1024 &&
            !_controlChars.hasMatch(rawPath) &&
            !rawPath.contains(';'))
        ? rawPath
        : '/';
    int? expires;
    final rawExpires = raw['expires'];
    if (rawExpires is num && rawExpires.isFinite && rawExpires > 0) {
      expires = rawExpires.floor();
    }
    final sameSite = normalizeSameSite(raw['sameSite']);
    final secure = raw['secure'] == true || sameSite == 'None';
    final httpOnly = raw['httpOnly'] == true;
    return SyncedCookie(
      name: cleanName,
      value: value,
      domain: cleanDomain,
      path: path,
      expires: expires,
      secure: secure,
      httpOnly: httpOnly,
      sameSite: sameSite,
    );
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'value': value,
    'domain': domain,
    if (path != '/') 'path': path,
    if (expires != null) 'expires': expires,
    if (secure) 'secure': true,
    if (httpOnly) 'httpOnly': true,
    if (sameSite != null) 'sameSite': sameSite,
  };

  /// Standard RFC 6265 Set-Cookie header for Android CookieManager.
  String toSetCookieHeader() {
    final parts = <String>['$name=$value', 'Path=$path'];
    if (domain.startsWith('.')) {
      parts.add('Domain=$domain');
    }
    if (expires != null && expires! > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(
        expires! * 1000,
        isUtc: true,
      );
      parts.add('Expires=${HttpDate.format(dt)}');
    }
    if (secure) parts.add('Secure');
    if (httpOnly) parts.add('HttpOnly');
    if (sameSite != null) parts.add('SameSite=$sameSite');
    return parts.join('; ');
  }

  /// Chrome DevTools Protocol `Network.setCookies` parameter object.
  Map<String, Object?> toCdpMap() => {
    'name': name,
    'value': value,
    'domain': domain,
    'path': path,
    'secure': secure,
    'httpOnly': httpOnly,
    if (expires != null && expires! > 0) 'expires': expires,
    if (sameSite != null) 'sameSite': sameSite,
  };

  /// Native map passed to Apple Swift `HTTPCookie(properties:)`.
  Map<String, Object?> toNativeMap() => {
    'name': name,
    'value': value,
    'domain': domain,
    'path': path,
    if (expires != null) 'expires': expires,
    'secure': secure,
    'httpOnly': httpOnly,
    if (sameSite != null) 'sameSite': sameSite,
    'url': targetUrl,
    'header': toSetCookieHeader(),
  };
}

/// Portable session snapshot for a single synced account.
class AccountSession {
  const AccountSession({
    required this.syncId,
    this.cookies = const [],
    this.localStorage = const {},
    this.lastOrigin,
    this.capturedAt,
  });

  final String syncId;
  final List<SyncedCookie> cookies;

  /// origin ('https://host[:port]') -> { key: value }
  final Map<String, Map<String, String>> localStorage;
  final String? lastOrigin;
  final int? capturedAt;

  bool get isEmpty => cookies.isEmpty && localStorage.isEmpty;
  bool get hasCookies => cookies.isNotEmpty;
  bool get hasLocalStorage => localStorage.isNotEmpty;

  String get summary {
    final parts = <String>[];
    if (cookies.isNotEmpty) parts.add('${cookies.length} 条 Cookie');
    if (localStorage.isNotEmpty) {
      final count = localStorage.values.fold<int>(0, (n, m) => n + m.length);
      parts.add('$count 项本地存储');
    }
    return parts.isEmpty ? '无会话数据' : parts.join(' · ');
  }

  static String? normalizeHttpsOrigin(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 512) return null;
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !_validDomain.hasMatch(uri.host.toLowerCase())) {
      return null;
    }
    return uri.origin;
  }

  static Map<String, Map<String, String>> sanitizeLocalStorage(Object? raw) {
    if (raw is! Map) return const {};
    final result = <String, Map<String, String>>{};
    var totalBytes = 0;
    for (final entry in raw.entries) {
      if (result.length >= _maxStorageOriginsPerAccount) break;
      final origin = normalizeHttpsOrigin(entry.key?.toString());
      if (origin == null || entry.value is! Map) continue;
      final map = <String, String>{};
      for (final kv in (entry.value as Map).entries) {
        if (map.length >= _maxStorageEntriesPerOrigin) break;
        final k = kv.key;
        final v = kv.value;
        if (k is! String || v is! String) continue;
        if (k.isEmpty || k.length > 512) continue;
        final vBytes = utf8.encode(v).length;
        if (vBytes > _maxStorageValueLength) continue;
        final entryBytes = utf8.encode(k).length + vBytes;
        if (totalBytes + entryBytes > _maxStorageBytesPerAccount) continue;
        totalBytes += entryBytes;
        map[k] = v;
      }
      if (map.isNotEmpty) result[origin] = map;
    }
    return result;
  }

  factory AccountSession.fromJson(Map<Object?, Object?> raw) {
    final key = raw['key'];
    if (key is! String || !Account.validId(key)) {
      throw const FormatException('Invalid session key');
    }
    final cookies = <SyncedCookie>[];
    final rawCookies = raw['cookies'];
    if (rawCookies != null) {
      if (rawCookies is! List) {
        throw const FormatException('Invalid cookies list');
      }
      for (final item in rawCookies) {
        if (cookies.length >= _maxCookiesPerAccount) break;
        if (item is! Map) continue;
        final parsed = SyncedCookie.tryParse(item);
        if (parsed != null && !parsed.isExpired) cookies.add(parsed);
      }
    }
    final storage = sanitizeLocalStorage(raw['localStorage']);
    final lastOrigin = normalizeHttpsOrigin(raw['lastOrigin'] as String?);
    final rawTime = raw['capturedAt'];
    final capturedAt = rawTime is int ? rawTime : null;
    return AccountSession(
      syncId: key,
      cookies: cookies,
      localStorage: storage,
      lastOrigin: lastOrigin,
      capturedAt: capturedAt,
    );
  }

  Map<String, Object?> toJson() => {
    'key': syncId,
    if (capturedAt != null) 'capturedAt': capturedAt,
    if (lastOrigin != null) 'lastOrigin': lastOrigin,
    if (cookies.isNotEmpty)
      'cookies': [for (final c in cookies) c.toJson()],
    if (localStorage.isNotEmpty) 'localStorage': localStorage,
  };
}

/// Builds a self-contained script safe to run at `document-start` that restores
/// localStorage entries only when `window.location.origin` matches exactly.
String buildLocalStorageInjectionScript(
  String origin,
  Map<String, String> entries,
) {
  final safeOrigin = jsonEncode(origin);
  final safeEntries = jsonEncode(entries);
  return '(function(){try{if(window.location.origin!==$safeOrigin)return;'
      'var d=$safeEntries;for(var k in d){if(Object.prototype.hasOwnProperty.call(d,k)){'
      'try{window.localStorage.setItem(k,d[k]);}catch(_){}}}}catch(_){}})();';
}

/// Computes the registrable/base domain guess (e.g. 'www.douyin.com' -> 'douyin.com')
/// for Android CookieManager fallback probing.
String baseDomainOf(String host) {
  final lower = host.toLowerCase();
  final parts = lower.split('.').where((p) => p.isNotEmpty).toList();
  if (parts.length <= 2) return lower;
  const twoPartTlds = {
    'co.uk',
    'org.uk',
    'ac.uk',
    'com.cn',
    'net.cn',
    'org.cn',
    'gov.cn',
    'com.hk',
    'com.tw',
    'co.jp',
    'ne.jp',
    'or.jp',
    'com.au',
    'co.kr',
    'com.sg',
    'com.br',
  };
  final lastTwo = '${parts[parts.length - 2]}.${parts.last}';
  if (twoPartTlds.contains(lastTwo) && parts.length >= 3) {
    return '${parts[parts.length - 3]}.$lastTwo';
  }
  return lastTwo;
}

/// Parses an Android `CookieManager.getCookie(url)` string (`k1=v1; k2=v2`) into
/// [SyncedCookie] entries associated with [domain].
List<SyncedCookie> parseCookieHeaderString(
  String header, {
  required String domain,
  bool secure = true,
}) {
  final cleanDomain = domain.trim().toLowerCase();
  if (header.trim().isEmpty || !_validDomain.hasMatch(cleanDomain)) {
    return const [];
  }
  final result = <SyncedCookie>[];
  final seen = <String>{};
  for (final pair in header.split(';')) {
    final trimmed = pair.trim();
    if (trimmed.isEmpty) continue;
    final eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    final name = trimmed.substring(0, eq).trim();
    final value = trimmed.substring(eq + 1).trim();
    if (name.isEmpty ||
        !seen.add(name) ||
        _controlChars.hasMatch(name) ||
        _controlChars.hasMatch(value)) {
      continue;
    }
    final parsed = SyncedCookie.tryParse({
      'name': name,
      'value': value,
      'domain': cleanDomain,
      'path': '/',
      'secure': secure,
      'httpOnly': false,
    });
    if (parsed != null) result.add(parsed);
  }
  return result;
}

/// Encrypted, ephemeral local storage for session data waiting to be hydrated
/// on first open (localStorage on all platforms; cookies + localStorage on Windows).
/// Never stores credentials in SharedPreferences.
class PendingSessionStore {
  PendingSessionStore(this.directory);

  final Directory directory;
  static final _cipher = Chacha20.poly1305Aead();
  static final _random = Random.secure();
  SecretKey? _key;

  static Future<Directory> defaultDirectory() async {
    final root = Platform.isWindows
        ? await PathProviderWindows().getApplicationSupportPath()
        : await _browserChannel.invokeMethod<String>('support');
    if (root == null) throw const FileSystemException('Missing support dir');
    return Directory('$root/MultiNestPendingSessions');
  }

  static Future<PendingSessionStore> open() async {
    final store = PendingSessionStore(await defaultDirectory());
    await store.pruneExpired();
    return store;
  }

  File get _keyFile => File('${directory.path}/.vault.key');
  File _sessionFile(String accountId) {
    if (!Account.validId(accountId)) throw const FormatException();
    return File('${directory.path}/$accountId.session.enc');
  }

  File _originsFile(String accountId) {
    if (!Account.validId(accountId)) throw const FormatException();
    return File('${directory.path}/$accountId.origins.json');
  }

  Future<SecretKey> _loadOrCreateKey() async {
    if (_key != null) return _key!;
    await directory.create(recursive: true);
    if (await _keyFile.exists()) {
      final raw = await _keyFile.readAsBytes();
      if (raw.length == 32) {
        _key = SecretKey(raw);
        return _key!;
      }
    }
    final bytes = Uint8List.fromList(
      List<int>.generate(32, (_) => _random.nextInt(256)),
    );
    final tmp = File('${_keyFile.path}.${const Uuid().v4()}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_keyFile.path);
    if (Platform.isMacOS || Platform.isLinux) {
      await _chmod600(_keyFile.path);
    }
    _key = SecretKey(bytes);
    return _key!;
  }

  Future<void> _chmod600(String path) async {
    try {
      await Process.run('chmod', ['600', path]);
    } catch (_) {
      // Best-effort POSIX permission hardening.
    }
  }

  Future<void> savePending(
    String accountId,
    AccountSession session, {
    required bool includeCookies,
  }) async {
    final payload = {
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'includeCookies': includeCookies,
      'session': AccountSession(
        syncId: session.syncId,
        cookies: includeCookies ? session.cookies : const [],
        localStorage: session.localStorage,
        lastOrigin: session.lastOrigin,
        capturedAt: session.capturedAt,
      ).toJson(),
    };
    if (!includeCookies && session.localStorage.isEmpty) {
      await clearPending(accountId);
      return;
    }
    final key = await _loadOrCreateKey();
    final plain = utf8.encode(jsonEncode(payload));
    final box = await _cipher.encrypt(
      plain,
      secretKey: key,
      aad: utf8.encode('MN-PENDING/$accountId'),
    );
    final file = _sessionFile(accountId);
    final tmp = File('${file.path}.${const Uuid().v4()}.tmp');
    await tmp.writeAsBytes(box.concatenation(), flush: true);
    await tmp.rename(file.path);
    if (Platform.isMacOS || Platform.isLinux) {
      await _chmod600(file.path);
    }
  }

  Future<({AccountSession session, bool includeCookies})?> readPending(
    String accountId,
  ) async {
    final file = _sessionFile(accountId);
    if (!await file.exists()) return null;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length < 28) {
        await clearPending(accountId);
        return null;
      }
      final key = await _loadOrCreateKey();
      final box = SecretBox.fromConcatenation(
        bytes,
        nonceLength: 12,
        macLength: 16,
      );
      final plain = await _cipher.decrypt(
        box,
        secretKey: key,
        aad: utf8.encode('MN-PENDING/$accountId'),
      );
      final decoded = jsonDecode(utf8.decode(plain)) as Map;
      final savedAt = decoded['savedAt'];
      if (savedAt is int) {
        final age = DateTime.now().millisecondsSinceEpoch - savedAt;
        if (age > _pendingSessionTtl.inMilliseconds) {
          await clearPending(accountId);
          return null;
        }
      }
      final includeCookies = decoded['includeCookies'] == true;
      final session = AccountSession.fromJson(decoded['session'] as Map);
      return (session: session, includeCookies: includeCookies);
    } catch (_) {
      await clearPending(accountId);
      return null;
    }
  }

  Future<void> clearPending(String accountId) async {
    if (!Account.validId(accountId)) return;
    final file = _sessionFile(accountId);
    if (await file.exists()) {
      try {
        await file.delete();
      } on FileSystemException {
        /* Ignore race with concurrent cleanup. */
      }
    }
  }

  /// Removes a single origin from pending localStorage once hydrated on load.
  /// Deletes the entire file once no pending cookies or origins remain.
  Future<void> markOriginHydrated(String accountId, String origin) async {
    final current = await readPending(accountId);
    if (current == null) return;
    final remaining = Map<String, Map<String, String>>.from(
      current.session.localStorage,
    )..remove(origin);
    if (!current.includeCookies && remaining.isEmpty) {
      await clearPending(accountId);
      return;
    }
    await savePending(
      accountId,
      AccountSession(
        syncId: current.session.syncId,
        cookies: current.session.cookies,
        localStorage: remaining,
        lastOrigin: current.session.lastOrigin,
        capturedAt: current.session.capturedAt,
      ),
      includeCookies: current.includeCookies,
    );
  }

  Future<void> recordVisitedOrigin(String accountId, String origin) async {
    final clean = AccountSession.normalizeHttpsOrigin(origin);
    if (!Account.validId(accountId) || clean == null) return;
    final existing = await readVisitedOrigins(accountId);
    final next = <String>[
      clean,
      for (final o in existing)
        if (o != clean) o,
    ].take(_maxTrackedHostsPerAccount).toList();
    if (listEquals(existing, next)) return;
    await directory.create(recursive: true);
    final file = _originsFile(accountId);
    final tmp = File('${file.path}.${const Uuid().v4()}.tmp');
    await tmp.writeAsString(jsonEncode(next), flush: true);
    await tmp.rename(file.path);
  }

  Future<List<String>> readVisitedOrigins(String accountId) async {
    if (!Account.validId(accountId)) return const [];
    final file = _originsFile(accountId);
    if (!await file.exists()) return const [];
    try {
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return const [];
      return [
        for (final item in raw)
          if (item is String &&
              AccountSession.normalizeHttpsOrigin(item) != null)
            AccountSession.normalizeHttpsOrigin(item)!,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> clearAccount(String accountId) async {
    await clearPending(accountId);
    if (!Account.validId(accountId)) return;
    final origins = _originsFile(accountId);
    if (await origins.exists()) {
      try {
        await origins.delete();
      } on FileSystemException {
        /* Ignore. */
      }
    }
  }

  Future<void> pruneExpired({Set<String>? validAccountIds}) async {
    if (!await directory.exists()) return;
    final now = DateTime.now();
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (name == '.vault.key') continue;
      final id = name.split('.').first;
      if (validAccountIds != null &&
          Account.validId(id) &&
          !validAccountIds.contains(id)) {
        try {
          await entity.delete();
        } on FileSystemException {
          // Ignore concurrent file removal.
        }
        continue;
      }
      if (name.endsWith('.session.enc')) {
        try {
          final stat = await entity.stat();
          if (now.difference(stat.modified) > _pendingSessionTtl) {
            await entity.delete();
          }
        } on FileSystemException {
          // Ignore concurrent file removal.
        }
      }
    }
  }
}

/// Handle exposed by an already-open Browser widget so session export can
/// reuse live WebView instances without spawning duplicate environments.
class LiveBrowserHandle {
  const LiveBrowserHandle({
    required this.currentOrigin,
    required this.readLocalStorage,
    this.exportWindowsCookies,
    this.onSessionUpdated,
  });

  final String? Function() currentOrigin;
  final Future<({String origin, Map<String, String> entries})?> Function()
  readLocalStorage;
  final Future<List<SyncedCookie>> Function()? exportWindowsCookies;
  final Future<void> Function(AccountSession session)? onSessionUpdated;
}

class SessionImportResult {
  const SessionImportResult({
    this.cookiesWritten = 0,
    this.storageOriginsQueued = 0,
    this.deferredAll = false,
    this.error,
  });

  final int cookiesWritten;
  final int storageOriginsQueued;
  final bool deferredAll;
  final String? error;

  bool get ok => error == null;
}

/// Cross-platform coordinator for probing, exporting, and importing browser
/// session state across macOS, iOS, Android, and Windows.
class SessionBridge {
  SessionBridge._();
  static final SessionBridge instance = SessionBridge._();

  final _live = <String, LiveBrowserHandle>{};
  PendingSessionStore? _store;
  Future<PendingSessionStore?>? _opening;

  /// Windows-specific offscreen export hook registered by `browser.dart` so
  /// this file stays decoupled from `flutter_inappwebview_windows`.
  Future<AccountSession?> Function(Account account, List<String> origins)?
  windowsOffscreenExporter;

  /// Windows-specific profile existence probe registered by `browser.dart`.
  Future<bool> Function(String accountId)? windowsSessionProber;

  void registerLive(String accountId, LiveBrowserHandle handle) {
    _live[accountId] = handle;
  }

  void unregisterLive(String accountId, LiveBrowserHandle handle) {
    if (identical(_live[accountId], handle)) {
      _live.remove(accountId);
    }
  }

  Future<PendingSessionStore?> store() async {
    if (_store != null) return _store;
    _opening ??= PendingSessionStore.open().then<PendingSessionStore?>(
      (s) => _store = s,
      onError: (_) => null,
    );
    return _opening!;
  }

  Future<void> recordVisitedUrl(String accountId, String? url) async {
    final origin = AccountSession.normalizeHttpsOrigin(url);
    if (origin == null) return;
    final s = await store();
    await s?.recordVisitedOrigin(accountId, origin);
  }

  Future<void> clearAccount(String accountId) async {
    final s = await store();
    await s?.clearAccount(accountId);
  }

  Future<void> prune(Set<String> validAccountIds) async {
    final s = await store();
    await s?.pruneExpired(validAccountIds: validAccountIds);
  }

  Future<List<String>> candidateOrigins(Account account) async {
    final origins = <String>{account.site.url.origin};
    final liveOrigin = AccountSession.normalizeHttpsOrigin(
      _live[account.id]?.currentOrigin(),
    );
    if (liveOrigin != null) origins.add(liveOrigin);
    final s = await store();
    if (s != null) {
      origins.addAll(await s.readVisitedOrigins(account.id));
    }
    return origins.toList();
  }

  List<String> _androidCookieUrls(Account account, List<String> origins) {
    final urls = <String>{account.site.url.toString(), account.site.url.origin};
    final base = baseDomainOf(account.site.url.host);
    urls.add('https://$base/');
    urls.add('https://www.$base/');
    for (final origin in origins) {
      urls.add(origin);
      final uri = Uri.tryParse(origin);
      if (uri != null && uri.host.isNotEmpty) {
        final b = baseDomainOf(uri.host);
        urls.add('https://$b/');
      }
    }
    return urls.toList();
  }

  /// Fast probe used in the sync sender UI to indicate which accounts have
  /// local session data.
  Future<bool> hasSession(Account account) async {
    try {
      if (Platform.isWindows) {
        final prober = windowsSessionProber;
        return prober != null ? await prober(account.id) : false;
      }
      if (Platform.isAndroid) {
        final origins = await candidateOrigins(account);
        return await _browserChannel.invokeMethod<bool>('hasSession', {
              'accountId': account.id,
              'urls': _androidCookieUrls(account, origins),
            }) ??
            false;
      }
      if (Platform.isMacOS || Platform.isIOS) {
        return await _browserChannel.invokeMethod<bool>(
              'hasSession',
              account.id,
            ) ??
            false;
      }
    } catch (_) {
      // Never block sync UI on probe failure.
    }
    return false;
  }

  /// Exports cookies + on-demand localStorage for [account].
  Future<AccountSession?> exportSession(Account account) async {
    final origins = await candidateOrigins(account);
    final live = _live[account.id];
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final lastOrigin =
        AccountSession.normalizeHttpsOrigin(live?.currentOrigin()) ??
        (origins.length > 1 ? origins[1] : account.site.url.origin);

    if (Platform.isWindows) {
      if (live?.exportWindowsCookies != null) {
        final cookies = await live!.exportWindowsCookies!();
        final storage = <String, Map<String, String>>{};
        final read = await live.readLocalStorage();
        if (read != null && read.entries.isNotEmpty) {
          storage[read.origin] = read.entries;
        }
        final session = AccountSession(
          syncId: account.syncId,
          cookies: cookies.where((c) => !c.isExpired).toList(),
          localStorage: AccountSession.sanitizeLocalStorage(storage),
          lastOrigin: lastOrigin,
          capturedAt: nowSec,
        );
        return session.isEmpty ? null : session;
      }
      final exporter = windowsOffscreenExporter;
      if (exporter == null) return null;
      return exporter(account, origins.take(2).toList());
    }

    final cookies = <SyncedCookie>[];
    final storage = <String, Map<String, String>>{};

    if (Platform.isMacOS || Platform.isIOS) {
      final rawCookies = await _browserChannel.invokeMethod<List<Object?>>(
        'exportCookies',
        account.id,
      );
      if (rawCookies != null) {
        for (final row in rawCookies) {
          if (row is Map) {
            final parsed = SyncedCookie.tryParse(row);
            if (parsed != null && !parsed.isExpired) cookies.add(parsed);
          }
        }
      }
      if (live != null) {
        final read = await live.readLocalStorage();
        if (read != null && read.entries.isNotEmpty) {
          storage[read.origin] = read.entries;
        }
      } else {
        final hasStorage =
            await _browserChannel.invokeMethod<bool>(
              'hasLocalStorage',
              account.id,
            ) ??
            false;
        if (hasStorage) {
          final targetOrigins = <String>{
            account.site.url.origin,
            lastOrigin,
          }.toList();
          final rawStorage = await _browserChannel.invokeMethod<Map<Object?, Object?>>(
            'exportLocalStorageOffscreen',
            {'accountId': account.id, 'origins': targetOrigins},
          );
          storage.addAll(AccountSession.sanitizeLocalStorage(rawStorage));
        }
      }
    } else if (Platform.isAndroid) {
      final rawCookies = await _browserChannel.invokeMethod<List<Object?>>(
        'exportCookies',
        {
          'accountId': account.id,
          'urls': _androidCookieUrls(account, origins),
        },
      );
      final seen = <String>{};
      if (rawCookies != null) {
        for (final row in rawCookies) {
          if (row is Map) {
            final parsed = SyncedCookie.tryParse(row);
            if (parsed != null &&
                !parsed.isExpired &&
                seen.add('${parsed.domain}|${parsed.name}')) {
              cookies.add(parsed);
            }
          }
        }
      }
      if (live != null) {
        final read = await live.readLocalStorage();
        if (read != null && read.entries.isNotEmpty) {
          storage[read.origin] = read.entries;
        }
      } else {
        final targetOrigins = <String>{
          account.site.url.origin,
          lastOrigin,
        }.toList();
        final rawStorage = await _browserChannel
            .invokeMethod<Map<Object?, Object?>>('exportLocalStorageOffscreen', {
              'accountId': account.id,
              'origins': targetOrigins,
            });
        storage.addAll(AccountSession.sanitizeLocalStorage(rawStorage));
      }
    }

    final session = AccountSession(
      syncId: account.syncId,
      cookies: cookies.take(_maxCookiesPerAccount).toList(),
      localStorage: AccountSession.sanitizeLocalStorage(storage),
      lastOrigin: lastOrigin,
      capturedAt: nowSec,
    );
    return session.isEmpty ? null : session;
  }

  /// Imports [session] into [localAccount].
  /// - Apple / Android: writes cookies immediately to the native profile store,
  ///   and queues localStorage for one-shot document-start hydration.
  /// - Windows: defers both cookies and localStorage to encrypted pending store
  ///   for zero-overhead first-open hydration via WebView2 CDP.
  Future<SessionImportResult> importSession(
    Account localAccount,
    AccountSession session,
  ) async {
    if (session.isEmpty) return const SessionImportResult();
    try {
      final pendingStore = await store();
      if (Platform.isWindows) {
        final live = _live[localAccount.id];
        if (live?.onSessionUpdated != null) {
          await live!.onSessionUpdated!(session);
          await pendingStore?.clearPending(localAccount.id);
          return SessionImportResult(
            cookiesWritten: session.cookies.length,
            storageOriginsQueued: session.localStorage.length,
          );
        }
        if (pendingStore == null) {
          return const SessionImportResult(error: '无法打开会话暂存目录');
        }
        await pendingStore.savePending(
          localAccount.id,
          session,
          includeCookies: true,
        );
        return SessionImportResult(
          cookiesWritten: session.cookies.length,
          storageOriginsQueued: session.localStorage.length,
          deferredAll: true,
        );
      }

      var written = 0;
      if (session.cookies.isNotEmpty) {
        written =
            await _browserChannel.invokeMethod<int>('importCookies', {
              'accountId': localAccount.id,
              'cookies': [for (final c in session.cookies) c.toNativeMap()],
            }) ??
            0;
      }

      if (session.localStorage.isNotEmpty && pendingStore != null) {
        await pendingStore.savePending(
          localAccount.id,
          session,
          includeCookies: false,
        );
      } else if (pendingStore != null) {
        await pendingStore.clearPending(localAccount.id);
      }

      final live = _live[localAccount.id];
      if (live?.onSessionUpdated != null) {
        await live!.onSessionUpdated!(session);
      }

      return SessionImportResult(
        cookiesWritten: written,
        storageOriginsQueued: session.localStorage.length,
      );
    } catch (e) {
      return SessionImportResult(error: e.toString());
    }
  }
}
