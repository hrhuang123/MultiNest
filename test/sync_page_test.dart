import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multinest/session_sync.dart';
import 'package:multinest/sync_import_page.dart';
import 'package:multinest/sync_page.dart';
import 'package:multinest/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<Workspace> _empty() async {
  SharedPreferences.setMockInitialValues({});
  return Workspace(await SharedPreferences.getInstance());
}

Future<void> _phone(WidgetTester tester, Widget page) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: page));
  await tester.pumpAndSettle();
}

SharedWorkspace _share(Workspace ws) {
  final account = ws.accounts.first;
  return SharedWorkspace.decode(
    SharedWorkspace.select(
      ws,
      {},
      {account.id},
      sessions: {
        account.syncId: AccountSession(
          syncId: account.syncId,
          cookies: const [
            SyncedCookie(name: 'sid', value: 'example', domain: 'muse.ai'),
          ],
        ),
      },
    ).encode(),
  );
}

void main() {
  testWidgets('selection stays visible when collapsed and survives review', (
    tester,
  ) async {
    final ws = await _empty();
    await ws.add('工作');
    await ws.add('个人');
    await _phone(
      tester,
      SyncPage(ws, readAddresses: () async => [InternetAddress('192.168.1.2')]),
    );
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton).first).onPressed,
      isNull,
    );
    await tester.tap(find.text('工作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Muse'));
    await tester.pumpAndSettle();
    expect(find.text('工作'), findsNothing);
    expect(find.text('已选 1 / 2 个账号'), findsOneWidget);
    expect(find.text('已选 1 个平台 · 1 个账号'), findsOneWidget);
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('确认同步内容'), findsOneWidget);
    expect(find.textContaining('仅配置'), findsOneWidget);
    expect(find.textContaining('个人'), findsNothing);
    await tester.tap(find.text('同步登录状态'));
    await tester.pumpAndSettle();
    expect(find.textContaining('接收方可能直接使用'), findsOneWidget);
    expect(find.text('生成配对码').hitTestable(), findsOneWidget);
    await tester.tap(find.text('上一步'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个平台 · 1 个账号'), findsOneWidget);
  });

  testWidgets(
    'a website without accounts can be sent, network detection can retry',
    (tester) async {
      var tries = 0;
      final ws = await _empty();
      await _phone(
        tester,
        SyncPage(
          ws,
          readAddresses: () async =>
              ++tries == 1 ? [] : [InternetAddress('192.168.1.2')],
        ),
      );
      await tester.tap(find.text('Muse'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 个平台 · 0 个账号'), findsOneWidget);
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();
      expect(find.text('同步登录状态'), findsNothing);
      await tester.tap(find.text('重新检测网络'));
      await tester.pumpAndSettle();
      expect(find.text('生成配对码'), findsOneWidget);
    },
  );

  testWidgets('an invalid invitation returns to the receive tab', (
    tester,
  ) async {
    final ws = await _empty();
    await _phone(tester, SyncPage(ws));
    await tester.tap(find.text('接收'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'invalid');
    await tester.pump();
    await tester.tap(find.text('连接并预览'));
    await tester.pumpAndSettle();
    expect(find.textContaining('配对码或账号配置无效'), findsOneWidget);
    expect(ws.accounts, isEmpty);
  });

  testWidgets('existing sessions require explicit overwrite and can be kept', (
    tester,
  ) async {
    final source = await _empty();
    await source.add('原备注');
    final target = await _empty();
    await target.applySync(
      target.preview(_share(source), importSessions: false),
    );
    await source.rename(source.accounts.first, '新备注');
    await tester.pumpWidget(
      MaterialApp(home: SyncImportPage(target, _share(source))),
    );
    await tester.pumpAndSettle();
    expect(find.text('没有需要导入的变化'), findsOneWidget);
    await tester.tap(find.text('覆盖本机已有账号的登录状态'));
    await tester.pumpAndSettle();
    expect(find.textContaining('将覆盖 1 个账号'), findsWidgets);
    await tester.tap(find.text('导入登录状态'));
    await tester.pumpAndSettle();
    expect(find.text('没有需要导入的变化'), findsOneWidget);
    await tester.tap(find.text('更新备注和排序'));
    await tester.pumpAndSettle();
    expect(find.text('更新备注和排序 · 1'), findsOneWidget);
    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入完成'), findsOneWidget);
    expect(target.accounts.single.name, '新备注');
  });

  testWidgets(
    'a failed session import lists the account without losing its configuration',
    (tester) async {
      final source = await _empty();
      await source.add('工作');
      final target = await _empty();
      await _phone(
        tester,
        SyncImportPage(
          target,
          _share(source),
          importSession: (_, _) async =>
              const SessionImportResult(error: '无法导入'),
        ),
      );
      expect(target.accounts, isEmpty);
      await tester.tap(find.text('确认导入'));
      await tester.pumpAndSettle();
      expect(find.text('需手动登录 · 1'), findsOneWidget);
      expect(find.text('Muse / 工作'), findsOneWidget);
      expect(target.accounts.single.name, '工作');
    },
  );

  testWidgets('countdown uses the deadline and never reports negative time', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PairingCountdown(DateTime.now().add(const Duration(minutes: 2))),
      ),
    );
    expect(find.text('配对码剩余 2:00'), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(
        home: PairingCountdown(
          DateTime.now().subtract(const Duration(seconds: 5)),
        ),
      ),
    );
    expect(find.text('配对码剩余 0:00'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
