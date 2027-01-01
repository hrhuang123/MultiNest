import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multinest/scripts.dart';
import 'package:multinest/workspace.dart';
import 'package:multinest/script_session.dart';
import 'package:multinest/main.dart';
import 'package:multinest/site.dart';
import 'package:shared_preferences/shared_preferences.dart';

const fixture = '''// ==UserScript==
// @name Test
// @match *://*.muse.ai/*
// @exclude https://muse.ai/secret*
// @grant GM_setValue
// @grant GM_getValue
// @grant GM_xmlhttpRequest
// @grant GM_registerMenuCommand
// @connect example.org
// @connect localhost
// @connect 127.0.0.1
// ==/UserScript==
GM_setValue("seen", true);''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ScriptStore store;
  late Directory root;
  const id = '00000000-0000-4000-8000-000000000001';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('multinest-script-test-');
    store = ScriptStore(root);
  });
  tearDown(() async => root.delete(recursive: true));

  test(
    'scripts require explicit account and exact origin, with match/exclude checks',
    () {
      final base = Site.muse.url;
      final script = Script.parse(fixture);
      expect(script.matches(base, base, id), false);
      final active = script.configure({id}, true);
      expect(active.matches(base, base, id), true);
      expect(active.matches(base, base, 'other'), false);
      expect(active.matches(base.resolve('/secret/form'), base, id), false);
      expect(active.matches(Uri.parse('https://x.muse.ai/'), base, id), false);
      expect(
        active.matches(Uri.parse('https://muse.ai.example.org/'), base, id),
        false,
      );
      expect(active.hosts, {'example.org'});
      for (final bad in [
        'alert(1)',
        fixture.replaceFirst('GM_getValue', 'GM_cookie'),
        fixture.replaceFirst('@name', '@require'),
      ]) {
        expect(() => Script.parse(bad), throwsFormatException);
      }
    },
  );

  test('host globs include the apex and cannot swallow path segments', () {
    final base = Site.muse.url;
    final script = Script.parse(
      fixture
          .replaceFirst('*://*.muse.ai/*', 'https://*/read/*')
          .replaceFirst(
            '@exclude https://muse.ai/secret*',
            '@exclude-match https://*.muse.ai/read/private*',
          ),
    ).configure({id}, true);
    expect(script.matches(base.resolve('/read/book?x=1'), base, id), true);
    expect(script.matches(base.resolve('/other/read/book'), base, id), false);
    expect(script.matches(base.resolve('/read/private'), base, id), false);
    final sub = Uri.parse('https://sub.muse.ai/');
    expect(script.matches(sub.resolve('/read/private'), sub, id), false);
  });

  test('restore and uninstall preserve separate account stores', () async {
    final script = Script.parse(fixture).configure({id}, true);
    await store.save(script);
    await store.writeValues(id, script, {'key': 3});
    expect(await store.values('other', script), isEmpty);
    final restored = ScriptStore(root);
    await restored.load();
    expect(restored.warning, isNull);
    expect(restored.scripts.single.accounts, {id});
    expect(restored.scripts.single.digest, script.digest);
    expect(await restored.values(id, script), {'key': 3});
    await restored.save(restored.scripts.single, remove: true);
    expect(await restored.values(id, script), isEmpty);
    await restored.load();
    expect(restored.scripts, isEmpty);
  });

  test(
    'one injection per document, invalidated messages cannot mutate the profile',
    () async {
      final s = Script.parse(fixture).configure({id}, true);
      await store.save(s);
      final sources = <String>[];
      final session = ScriptSession(Account(id, 'Test', Site.muse), store, (
        js,
      ) async {
        sources.add(js);
        return true;
      }, () {});
      await session.document('https://another.org');
      expect(sources, isEmpty);
      await session.document('https://muse.ai/');
      await session.document('https://muse.ai/');
      expect(sources.single, contains(fixture));
      final ticket = RegExp(
        '"ticket":"([^"]+)"',
      ).firstMatch(sources.single)![1];
      Future<bool> send(String type, dynamic data) async => jsonDecode(
        await session.message(
          jsonEncode({'id': '1', 'type': type, 'ticket': ticket, 'data': data}),
        ),
      )['ok'];
      expect(await send('store', {'visible': 1}), true);
      expect(await send('http', {'url': 'https://malicious.example/'}), false);
      expect(
        await send('menu', [
          [1, 'Translate'],
        ]),
        true,
      );
      expect(session.menu.single.label, 'Translate');
      session.clear();
      expect(await send('store', {'visible': 2}), false);
      expect(await store.values(id, s), {'visible': 1});
    },
  );

  test(
    'deny private destinations, non-HTTPS requests and nonstandard ports',
    () async {
      for (final address in [
        '127.0.0.1',
        '0.0.0.0',
        '192.168.1.1',
        '172.16.0.3',
        '169.254.169.254',
        '10.0.0.1',
        '::1',
      ]) {
        expect(publicAddress(InternetAddress(address)), false);
      }
      for (final uri in [
        'http://example.org',
        'https://example.org:8443',
        'https://127.0.0.1/',
        'https://x@example.org',
      ]) {
        await expectLater(
          scriptRequest(Uri.parse(uri), {Uri.parse(uri).host}, {}),
          throwsFormatException,
        );
      }
    },
  );

  testWidgets(
    'extension and sync pages open on a phone and return without touching profiles',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ws = Workspace(await SharedPreferences.getInstance());
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(340, 640);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MultiNestApp(workspace: ws, scripts: store));
      for (final (tip, action) in [('扩展管理', '获取官方脚本'), ('局域网同步', '接收')]) {
        await tester.tap(find.byTooltip('账号菜单'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(tip));
        await tester.pumpAndSettle();
        expect(find.text(action), findsOneWidget);
        await tester.tap(find.byType(BackButton).last);
        await tester.pumpAndSettle();
      }
      expect(ws.accounts, isEmpty);
    },
  );

  test(
    'translation DNS compatibility is limited to the known proxy range and named hosts',
    () {
      final fake = InternetAddress('198.18.4.108');
      expect(publicAddress(fake), isFalse);
      expect(
        translationProxyAddress('download.immersivetranslate.com', fake),
        isTrue,
      );
      expect(translationProxyAddress('example.org', fake), isFalse);
      expect(
        translationProxyAddress(
          'translate.googleapis.com',
          InternetAddress('192.168.0.2'),
        ),
        isFalse,
      );
    },
  );

  test(
    'saving scope changes keeps authorized sessions alive and revokes removed accounts',
    () async {
      final script = Script.parse(fixture).configure({id}, true);
      await store.save(script);
      String? ticket;
      final session = ScriptSession(Account(id, 'Test', Site.muse), store, (
        js,
      ) async {
        ticket = RegExp('"ticket":"([^"]+)"').firstMatch(js)![1];
        return true;
      }, () {});
      await session.document('https://muse.ai/');
      Future<bool> send() async => jsonDecode(
        await session.message(
          jsonEncode({
            'type': 'store',
            'id': '1',
            'ticket': ticket,
            'data': {'v': 1},
          }),
        ),
      )['ok'];
      await store.save(
        script.configure({id, '00000000-0000-4000-8000-000000000002'}, true),
      );
      expect(await send(), isTrue);
      await store.save(script.configure({}, false));
      expect(await send(), isFalse);
    },
  );

  test(
    'local script tampering disables loading without changing the workspace',
    () async {
      final s = Script.parse(fixture).configure({id}, true);
      await store.save(s);
      final file = root.listSync().whereType<File>().firstWhere(
        (f) => f.path.endsWith('.user.js'),
      );
      await file.writeAsString('$fixture\n// changed');
      final reloaded = ScriptStore(root);
      await reloaded.load();
      expect(reloaded.warning, isNotNull);
      expect(reloaded.scripts, isEmpty);
    },
  );

  final official = File('build/extension-check/official.user.js');
  test(
    'optional upstream Immersive Translate metadata smoke test',
    () async {
      final script = Script.parse(
        await official.readAsString(),
      ).configure({id}, true);
      expect(script.matches(Site.muse.url, Site.muse.url, id), true);
      expect(script.hosts, contains('translate.googleapis.com'));
      expect(script.hosts, isNot(contains('localhost')));
      final session = ScriptSession(Account(id, 'Demo', Site.muse), store, (
        js,
      ) async {
        await File('build/extension-check/assembled.js').writeAsString(js);
        return true;
      }, () {});
      await store.save(script);
      await session.document('https://muse.ai/');
      expect(session.errors, isEmpty);
    },
    skip: !official.existsSync(),
  );
}
