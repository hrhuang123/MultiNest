import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:multinest/lan.dart';
import 'package:multinest/session_sync.dart';
import 'package:multinest/workspace.dart';
import 'package:multinest/site.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<Workspace> empty() async {
    SharedPreferences.setMockInitialValues({});
    return Workspace(await SharedPreferences.getInstance());
  }

  SharedWorkspace send(Workspace w) => SharedWorkspace.decode(
    SharedWorkspace.select(
      w,
      w.sites.map((s) => s.id).toSet(),
      w.accounts.map((a) => a.id).toSet(),
    ).encode(),
  );

  test(
    'transfer uses only selected metadata; URLs lose secrets and local profile IDs are never assigned by the peer',
    () async {
      final a = await empty();
      final site = a.customSite(
        '服务',
        'https://example.org/path?token=secret#user',
      );
      await a.addSite(site);
      await a.add('工作', site: site);
      final selected = a.active!;
      await a.add('private');
      final text = SharedWorkspace.select(a, {}, {selected.id}).encode();
      for (final word in [
        'pending',
        'recent',
        'token',
        'secret',
        'user',
        'private',
        'active',
        'script',
        'cookie',
      ]) {
        expect(text, isNot(contains(word)));
      }
      final b = await empty();
      await b.add('本机');
      final current = b.active;
      final incoming = SharedWorkspace.decode(text);
      final plan = b.preview(incoming);
      expect(plan.changes.length, 2);
      expect(await b.applySync(plan), isTrue);
      expect(b.active, same(current));
      expect(b.accounts.last.id, isNot(selected.id));
      expect(b.accounts.last.syncId, selected.id);
      expect(b.accounts.last.site.url.toString(), 'https://example.org/path');
      final restored = Workspace(await SharedPreferences.getInstance());
      expect(restored.accounts.map((e) => e.id), b.accounts.map((e) => e.id));
      expect(restored.preview(incoming).changes, isEmpty);
      expect(restored.pendingRemoval, isEmpty);
    },
  );

  test(
    'explicit merge preserves browser IDs, recent choice and unrelated profiles',
    () async {
      final a = await empty();
      await a.add('A');
      await a.add('B');
      final b = await empty();
      await b.add('Local');
      await b.applySync(b.preview(send(a)));
      await b.select(b.accounts[1]);
      final id = b.active!.id;
      await a.rename(a.accounts.first, 'Updated');
      await a.reorder(a.accounts.toList(), 0, 2);
      expect(b.preview(send(a)).changes, isEmpty);
      final plan = b.preview(send(a), update: true);
      expect(await b.applySync(plan), isTrue);
      expect(b.accounts.map((a) => a.name), ['Local', 'B', 'Updated']);
      expect(b.active!.id, id);
      expect(b.lastFor(Site.muse)!.id, id);
      await a.remove(a.accounts.first);
      expect(b.preview(send(a), update: true).changes, isEmpty);
      expect(b.accounts.length, 3);
    },
  );

  test(
    'duplicates, website conflicts, malformed payloads and stale previews fail closed',
    () async {
      final a = await empty();
      await a.add('x');
      await a.add('y');
      final b = await empty();
      await b.add('x');
      final plan = b.preview(send(a));
      expect(plan.conflicts.length, 1);
      await b.add('z');
      expect(await b.applySync(plan), isFalse);
      final s = send(a).encode();
      expect(
        b
            .preview(
              SharedWorkspace.decode(s.replaceAll('muse.ai', 'example.org')),
            )
            .changes,
        isEmpty,
      );
      for (final bad in [
        '{}',
        s.replaceAll('https:', 'http:'),
        s.replaceFirst(a.accounts.first.id, '../'),
        s.replaceFirst(a.accounts.last.id, a.accounts.first.id),
      ]) {
        expect(() => SharedWorkspace.decode(bad), throwsFormatException);
      }
    },
  );

  test(
    'single-use encrypted exchange over a real loopback socket requires matching visual confirmation',
    () async {
      final consent = Completer<bool>();
      final requested = Completer<String>();
      final body = jsonEncode({'name': '多端同步' * 18000});
      final offer = await LanOffer.start(InternetAddress.loopbackIPv4, body, (
        ip,
        code,
      ) {
        requested.complete(code);
        return consent.future;
      });
      addTearDown(offer.stop);
      String? code;
      final result = offer.invitation.receive((s) => code = s);
      final seen = await requested.future.timeout(const Duration(seconds: 4));
      expect(seen, code);
      consent.complete(true);
      expect(await result, body);
      expect(await offer.done, true);
      await expectLater(
        offer.invitation.receive((_) {}),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test(
    'decline and expiry stop the listener; public and malformed invitations rejected',
    () async {
      final offer = await LanOffer.start(
        InternetAddress.loopbackIPv4,
        'private',
        (ip, code) async => false,
      );
      addTearDown(offer.stop);
      await expectLater(offer.invitation.receive((_) {}), throwsA(anything));
      expect(await offer.done, false);
      final text = offer.invitation.text;
      expect(
        () => Invitation.parse(text.replaceFirst('127.0.0.1', '8.8.8.8')),
        throwsFormatException,
      );
      expect(
        () => Invitation.parse('MN1:192.168.1.1:8080:bad'),
        throwsFormatException,
      );
      final address = text.replaceFirst('127.0.0.1', '192.168.1.2');
      expect(Invitation.parse(address).text, address);
      final expiring = await LanOffer.start(
        InternetAddress.loopbackIPv4,
        'private',
        (ip, code) async => true,
        lifetime: const Duration(milliseconds: 40),
      );
      expect(await expiring.done, false);
    },
  );

  test(
    'v2 session sync transfers cookies, localStorage, desktopMode and protects existing local sessions by default',
    () async {
      final a = await empty();
      final site = a.customSite('测试站点', 'https://app.example.org/home');
      await a.addSite(site);
      await a.setDesktopMode(site, true);
      await a.add('主号', site: site);
      final acc = a.active!;
      final futureExp =
          DateTime.now().add(const Duration(days: 7)).millisecondsSinceEpoch ~/
          1000;
      final session = AccountSession(
        syncId: acc.syncId,
        cookies: [
          SyncedCookie(
            name: 'sid',
            value: 'tok_abc123',
            domain: '.example.org',
            path: '/',
            expires: futureExp,
            secure: true,
            httpOnly: true,
            sameSite: 'Lax',
          ),
        ],
        localStorage: const {
          'https://app.example.org': {'jwt': 'eyJhbGciOiJIUzI1NiJ9'},
        },
        lastOrigin: 'https://app.example.org',
        capturedAt: 1735622400,
      );

      final encoded = SharedWorkspace.select(
        a,
        {site.id},
        {acc.id},
        sessions: {acc.syncId: session},
        includeDesktopModes: true,
      ).encode();
      final decoded = SharedWorkspace.decode(encoded);
      expect(decoded.hasSessions, isTrue);
      expect(decoded.desktopModes[site.id], isTrue);
      expect(decoded.sessions[acc.syncId]!.cookies.single.name, 'sid');
      expect(
        decoded.sessions[acc.syncId]!.localStorage['https://app.example.org']![
          'jwt'
        ],
        'eyJhbGciOiJIUzI1NiJ9',
      );

      final b = await empty();
      final plan1 = b.preview(decoded);
      expect(plan1.sessions.length, 1);
      expect(await b.applySync(plan1), isTrue);
      final localAcc = b.accounts.single;
      expect(localAcc.id, isNot(acc.id));
      expect(localAcc.syncId, acc.syncId);
      expect(plan1.sessions.containsKey(localAcc.id), isTrue);
      expect(b.prefersDesktopOnMobile(localAcc.site), isTrue);

      // Re-syncing the same account preserves the existing local session unless explicitly overwritten.
      final planKeep = b.preview(decoded);
      expect(planKeep.sessions, isEmpty);
      expect(planKeep.existingSessionMatches, 1);
      expect(planKeep.conflicts.any((c) => c.contains('保留本机登录态')), isTrue);

      final planOverwrite = b.preview(decoded, overwriteSessions: true);
      expect(planOverwrite.sessions.keys.single, localAcc.id);
      expect(planOverwrite.changes.any((c) => c.contains('更新登录态')), isTrue);
      expect(await b.applySync(planOverwrite), isTrue);
    },
  );

  test(
    'session validation rejects injected headers, expired cookies, non-https origins and orphan sessions',
    () {
      final validId = '11111111-1111-4111-8111-111111111111';
      final pastExp =
          DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/
          1000;
      final session = AccountSession.fromJson({
        'key': validId,
        'cookies': [
          {
            'name': 'good',
            'value': 'ok',
            'domain': '.example.org',
            'secure': true,
          },
          {
            'name': 'bad;inject',
            'value': 'x',
            'domain': '.example.org',
          },
          {
            'name': 'crlf',
            'value': 'a\r\nb',
            'domain': '.example.org',
          },
          {
            'name': 'expired',
            'value': 'old',
            'domain': '.example.org',
            'expires': pastExp,
          },
        ],
        'localStorage': {
          'http://insecure.example.org': {'k': 'v'},
          'https://safe.example.org': {'token': '123'},
        },
      });
      expect(session.cookies.map((c) => c.name), ['good']);
      expect(session.localStorage.keys, ['https://safe.example.org']);

      final header = const SyncedCookie(
        name: 'sid',
        value: 'xyz',
        domain: '.example.org',
        path: '/',
        secure: true,
        httpOnly: true,
        sameSite: 'Lax',
      ).toSetCookieHeader();
      expect(header, contains('sid=xyz'));
      expect(header, contains('Domain=.example.org'));
      expect(header, contains('Secure'));
      expect(header, contains('HttpOnly'));
      expect(header, contains('SameSite=Lax'));

      final parsedHeader = parseCookieHeaderString(
        'a=1; b=hello=world; bad; a=dup',
        domain: 'www.douyin.com',
      );
      expect(parsedHeader.map((c) => '${c.name}=${c.value}'), [
        'a=1',
        'b=hello=world',
      ]);
      expect(baseDomainOf('www.douyin.com'), 'douyin.com');
      expect(baseDomainOf('sub.site.com.cn'), 'site.com.cn');

      final script = buildLocalStorageInjectionScript(
        'https://safe.example.org',
        const {'k': 'v'},
      );
      expect(script, contains('https://safe.example.org'));
      expect(script, contains('window.localStorage.setItem'));
    },
  );

  test(
    'PendingSessionStore encrypts at rest, hydrates per origin and deletes after completion',
    () async {
      final dir = await Directory.systemTemp.createTemp('multinest-pending-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final store = PendingSessionStore(dir);
      const id = '22222222-2222-4222-8222-222222222222';
      const secretToken = 'super_secret_jwt_token_value';
      final session = const AccountSession(
        syncId: id,
        cookies: [
          SyncedCookie(name: 'auth', value: 'cookie_secret', domain: '.x.com'),
        ],
        localStorage: {
          'https://x.com': {'token': secretToken},
        },
      );
      await store.savePending(id, session, includeCookies: false);

      // Verify plaintext secret is never written to disk.
      final encFile = File('${dir.path}/$id.session.enc');
      expect(await encFile.exists(), isTrue);
      final rawOnDisk = utf8.decode(
        await encFile.readAsBytes(),
        allowMalformed: true,
      );
      expect(rawOnDisk, isNot(contains(secretToken)));

      final loaded = await store.readPending(id);
      expect(loaded, isNotNull);
      expect(loaded!.includeCookies, isFalse);
      expect(loaded.session.localStorage['https://x.com']!['token'], secretToken);

      await store.markOriginHydrated(id, 'https://x.com');
      expect(await encFile.exists(), isFalse);
      expect(await store.readPending(id), isNull);

      await store.recordVisitedOrigin(id, 'https://x.com/home');
      expect(await store.readVisitedOrigins(id), ['https://x.com']);
      await store.pruneExpired(validAccountIds: const {});
      expect(await store.readVisitedOrigins(id), isEmpty);
    },
  );

  test(
    'compressed encrypted loopback transfer handles large v2 session payloads',
    () async {
      final consent = Completer<bool>();
      final payload = jsonEncode({
        'version': 2,
        'blob': 'session-token-' * 50000,
      });
      final offer = await LanOffer.start(
        InternetAddress.loopbackIPv4,
        payload,
        (ip, code) => consent.future,
        compress: true,
      );
      addTearDown(offer.stop);
      final received = offer.invitation.receive((_) {});
      consent.complete(true);
      expect(await received, payload);
      expect(await offer.done, isTrue);
    },
  );
}
