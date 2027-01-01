import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multinest/script_page.dart';
import 'package:multinest/script_session.dart';
import 'package:multinest/scripts.dart';
import 'package:multinest/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

const sample = '''// ==UserScript==
// @name 阅读测试
// @version 1.0
// @match https://muse.ai/*
// @exclude https://muse.ai/private/*
// @grant GM_xmlhttpRequest
// @connect api.example.org
// ==/UserScript==''';

class _MemoryStore extends ScriptStore {
  _MemoryStore() : super(Directory.systemTemp);

  @override
  Future<void> save(Script script, {bool remove = false}) async {
    scripts.removeWhere((s) => s.id == script.id);
    if (!remove) scripts.add(script);
    notifyListeners();
  }

  @override
  Future<Map<String, dynamic>> values(String account, Script script) async =>
      {};
}

void main() {
  late Workspace ws;
  late _MemoryStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ws = Workspace(await SharedPreferences.getInstance());
    await ws.add('工作');
    await ws.add('个人');
    store = _MemoryStore();
  });

  tearDown(() => store.dispose());

  Future<void> open(WidgetTester t, {bool narrow = false}) async {
    if (narrow) {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 620);
      addTearDown(t.view.reset);
    }
    await t.pumpWidget(
      MaterialApp(
        theme: narrow ? ThemeData.dark() : ThemeData.light(),
        home: ScriptPage(ws, store),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label) async {
    final item = find.text(label).last;
    await t.ensureVisible(item);
    await t.pumpAndSettle();
    await t.tap(item);
    await t.pumpAndSettle();
  }

  testWidgets('invalid addresses remain editable on a narrow phone', (t) async {
    await open(t, narrow: true);
    expect(find.text('获取官方脚本'), findsOneWidget);
    await tap(t, '添加扩展');
    expect(find.text('导入文件'), findsOneWidget);
    await tap(t, '网址安装');
    const address = 'http://example.org/test.user.js';
    await t.enterText(find.byType(TextField), address);
    await tap(t, '读取脚本');
    expect(find.textContaining('HTTPS 脚本直链'), findsOneWidget);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      address,
    );
    await tap(t, '取消');
    expect(store.scripts, isEmpty);
  });

  testWidgets(
    'invalid drafts and preview back preserve text; new installs default off',
    (t) async {
      await open(t, narrow: true);
      await tap(t, '添加扩展');
      await tap(t, '新建脚本');
      await t.enterText(find.byType(TextField), 'unfinished');
      await tap(t, '预览权限');
      expect(find.text('缺少 UserScript 元数据头'), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'unfinished',
      );
      await t.enterText(find.byType(TextField), sample);
      await tap(t, '预览权限');
      expect(find.text('匹配 · https://muse.ai/*'), findsOneWidget);
      expect(find.text('排除 · https://muse.ai/private/*'), findsOneWidget);
      expect(find.text('GM 跨域请求 · api.example.org'), findsOneWidget);
      await tap(t, '返回编辑');
      expect(store.scripts, isEmpty);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        sample,
      );
      await tap(t, '预览权限');
      await tap(t, '确认安装');
      expect(store.scripts.single.enabled, isFalse);
      expect(find.text('已停用'), findsOneWidget);
      expect(find.text('获取官方脚本'), findsNothing);
      expect(
        t.getTopLeft(find.text('阅读测试')).dy,
        lessThan(t.getTopLeft(find.text('沉浸式翻译')).dy),
      );
      await tap(t, '沉浸式翻译');
      expect(find.text('获取官方脚本'), findsOneWidget);
    },
  );

  testWidgets(
    'permission scope reflects selection and blocks empty enablement',
    (t) async {
      store.scripts.add(Script.parse(sample));
      await open(t);
      await tap(t, '阅读测试');
      await tap(t, '启用脚本');
      expect(find.textContaining('至少选择一个账号'), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存'))
            .onPressed,
        isNull,
      );
      await tap(t, '工作');
      expect(find.text('所选网站 · https://muse.ai'), findsOneWidget);
      expect(find.text('已选 1 个账号'), findsOneWidget);
      await tap(t, 'Muse · 1/2');
      expect(find.text('已选 2 个账号'), findsOneWidget);
      await tap(t, '保存');
      expect(
        store.scripts.single.accounts,
        ws.accounts.map((a) => a.id).toSet(),
      );
      expect(find.text('已启用'), findsOneWidget);
      expect(find.text('已授权 2 个账号'), findsOneWidget);
    },
  );

  testWidgets(
    'edits keep the script ID and require re-enabling a replacement',
    (t) async {
      final old = Script.parse(sample).configure({ws.active!.id}, true);
      store.scripts.add(old);
      await open(t);
      await t.tap(find.byTooltip('管理脚本'));
      await t.pumpAndSettle();
      await tap(t, '编辑脚本');
      await t.enterText(find.byType(TextField), '$sample\n// v2');
      await tap(t, '预览权限');
      expect(find.textContaining('请重新确认权限'), findsOneWidget);
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      await tap(t, '保存');
      expect(store.scripts.single.id, old.id);
      expect(store.scripts.single.enabled, isFalse);
      expect(store.scripts.single.accounts, old.accounts);
    },
  );

  testWidgets(
    'a failed page updates the matching script only until navigation',
    (t) async {
      final a = ws.active!;
      final script = Script.parse(sample).configure({a.id}, true);
      final second = Script.parse('$sample\n// second').configure({a.id}, true);
      store.scripts.addAll([script, second]);
      await open(t);
      final session = ScriptSession(
        a,
        store,
        (code) async => code.contains('// second'),
        () {},
      );
      await session.document(a.site.url.toString());
      await t.pumpAndSettle();
      expect(find.text('加载失败'), findsOneWidget);
      expect(find.text('已启用'), findsOneWidget);
      expect(store.failed(a.id, script.id), isTrue);
      session.clear();
      await t.pumpAndSettle();
      expect(find.text('加载失败'), findsNothing);
      expect(find.text('已启用'), findsNWidgets(2));
    },
  );
}
