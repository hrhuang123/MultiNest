import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:multinest/site.dart';
import 'package:multinest/workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const a = '00000000-0000-4000-8000-000000000001';
  const b = '00000000-0000-4000-8000-000000000002';
  final legacy = jsonEncode({
    'accounts': [
      {'id': a, 'name': '甲'},
      {'id': b, 'name': '乙'},
    ],
    'active': b,
    'pending': [a, '../'],
  });

  test(
    'legacy migration keeps IDs, order, selection, appearance and the original JSON',
    () async {
      SharedPreferences.setMockInitialValues({
        'workspace': legacy,
        'appearance': 'dark',
      });
      final prefs = await SharedPreferences.getInstance();
      final ws = Workspace(prefs);
      await ws.migrateIfNeeded();
      await ws.cleanUp((_) async => fail('live profile deletion'));
      final restored = Workspace(prefs);
      expect(restored.accounts.map((a) => a.id), [a, b]);
      expect(restored.accounts.map((a) => a.name), ['甲', '乙']);
      expect(
        restored.accounts.every(
          (a) => a.site.url.toString() == 'https://muse.ai/',
        ),
        isTrue,
      );
      expect(restored.active!.id, b);
      expect(restored.mode, ThemeMode.dark);
      await restored.remove(restored.active!);
      await restored.remove(restored.active!);
      final next = Workspace(prefs);
      await next.migrateIfNeeded();
      expect(next.accounts, isEmpty);
      expect(prefs.getString('workspace'), legacy);
      expect(next.pendingRemoval, {a, b});
    },
  );

  test(
    'invalid current record is not replaced with stale legacy accounts',
    () async {
      SharedPreferences.setMockInitialValues({
        'workspace': legacy,
        Workspace.storageKey: '{"version":3}',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(() => Workspace(prefs), throwsFormatException);
      expect(prefs.getString(Workspace.storageKey), '{"version":3}');
    },
  );

  test(
    'custom site home, filtered order and recent choice survive restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final ws = Workspace(prefs);
      final site = ws.customSite('示例', 'https://example.org/dashboard');
      await ws.addSite(site);
      await ws.add('工作');
      await ws.add('工作', site: site);
      final id = ws.active!.id;
      await ws.add('个人', site: ws.sites.first);
      await ws.reorder([ws.accounts.first, ws.accounts.last], 0, 2);
      expect(await ws.removeSite(site), isFalse);
      final next = Workspace(prefs);
      expect(next.accounts.map((a) => a.name), ['个人', '工作', '工作']);
      expect(next.lastFor(next.sites.last)!.id, id);
      expect(
        next.accounts[1].site.url.toString(),
        'https://example.org/dashboard',
      );
      expect(next.active!.name, '个人');
      await next.remove(next.accounts[1]);
      expect(await next.removeSite(next.sites.last), isTrue);
      expect(Workspace(prefs).sites, hasLength(1));
    },
  );

  test('catalog and custom addresses accept only valid HTTPS homes', () async {
    expect(
      (await Site.templates()).map((s) => s.id),
      containsAll(['muse', 'x', 'facebook', 'douyin', 'tiktok', 'xiaohongshu']),
    );
    for (final bad in [
      'file:///tmp',
      'http://example.org',
      'https://',
      'javascript:alert(1)',
      'https://a:b@example.org',
      'https://a b/',
      'https://a..b/',
      'https://example.org:99999',
    ]) {
      expect(Site.parseUrl(bad), isNull, reason: bad);
    }
    expect(
      Site.parseUrl('https://EXAMPLE.org')!.toString(),
      'https://example.org/',
    );
  });

  test(
    'mobile desktop mode defaults for douyin/xiaohongshu and persists overrides',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final templates = await Site.templates();
      final ws = Workspace(prefs, templates: templates);
      final douyin = templates.singleWhere((s) => s.id == 'douyin');
      final xhs = templates.singleWhere((s) => s.id == 'xiaohongshu');
      final x = templates.singleWhere((s) => s.id == 'x');
      await ws.addSite(douyin);
      await ws.addSite(xhs);
      await ws.addSite(x);

      expect(ws.prefersDesktopOnMobile(Site.muse), isFalse);
      expect(ws.prefersDesktopOnMobile(x), isFalse);
      expect(ws.prefersDesktopOnMobile(douyin), isTrue);
      expect(ws.prefersDesktopOnMobile(xhs), isTrue);

      await ws.setDesktopMode(douyin, false);
      await ws.setDesktopMode(x, true);
      final restored = Workspace(prefs, templates: templates);
      expect(
        restored.prefersDesktopOnMobile(
          restored.sites.singleWhere((s) => s.id == 'douyin'),
        ),
        isFalse,
      );
      expect(
        restored.prefersDesktopOnMobile(
          restored.sites.singleWhere((s) => s.id == 'x'),
        ),
        isTrue,
      );
    },
  );
}
