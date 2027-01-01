import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:multinest/main.dart';
import 'package:multinest/site.dart';
import 'package:multinest/workspace.dart';

void main() {
  late SharedPreferences prefs;
  late Workspace workspace;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    workspace = Workspace(prefs);
  });

  Future<void> chooseAppearance(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'system changes are live and explicit appearance survives relaunch',
    (tester) async {
      final device = tester.platformDispatcher;
      addTearDown(device.clearPlatformBrightnessTestValue);
      Brightness brightness() =>
          Theme.of(tester.element(find.byType(Scaffold).first)).brightness;
      device.platformBrightnessTestValue = Brightness.light;
      await tester.pumpWidget(MultiNestApp(workspace: workspace));
      expect(workspace.mode, ThemeMode.system);
      expect(brightness(), Brightness.light);
      device.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.dark);
      await chooseAppearance(tester, '浅色');
      expect(brightness(), Brightness.light);
      expect(Workspace(prefs).mode, ThemeMode.light);
      await chooseAppearance(tester, '深色');
      device.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.dark);
      expect(Workspace(prefs).mode, ThemeMode.dark);
      await chooseAppearance(tester, '跟随系统');
      expect(brightness(), Brightness.light);
      expect(Workspace(prefs).mode, ThemeMode.system);
    },
  );

  testWidgets('mobile menu and account creation work on narrow screens', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('muse/browser'),
      (call) async =>
          throw PlatformException(code: 'unsupported', message: '请升级 WebView'),
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiNestApp(workspace: workspace));
    await tester.tap(find.byTooltip('账号菜单'));
    await tester.pumpAndSettle();
    await chooseAppearance(tester, '深色');
    expect(workspace.mode, ThemeMode.dark);
    await tester.tap(find.byTooltip('新建账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开 Muse'));
    await tester.pumpAndSettle();
    expect(find.text('请输入账号备注'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '我的工作账号');
    await tester.tap(find.text('打开 Muse'));
    await tester.pumpAndSettle();
    expect(workspace.active!.name, '我的工作账号');
    expect(find.text('muse.ai'), findsOneWidget);
    // Unsupported devices must not open a shared WebView.
    expect(find.text('请升级 WebView'), findsOneWidget);
    await tester.tap(find.byTooltip('账号菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('管理账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(workspace.accounts, isEmpty);
    expect(Workspace(prefs).accounts, isEmpty);
  });

  test(
    'profiles retain distinct IDs and only removed profiles are retried',
    () async {
      await workspace.add('工作');
      final a = workspace.active!;
      await workspace.add('个人');
      final b = workspace.active!;
      expect(a.id, isNot(b.id));
      expect(Account.validId(a.id), isTrue);
      expect(Account.validId('../'), isFalse);
      await workspace.select(a);
      await workspace.rename(a, '公司');
      final restored = Workspace(prefs);
      expect(restored.active!.id, a.id);
      expect(restored.active!.name, '公司');
      await restored.remove(restored.active!);
      expect(restored.active!.id, b.id);
      await restored.cleanUp((id) async => throw Exception('busy'));
      final next = Workspace(prefs);
      expect(next.pendingRemoval, {a.id});
      final deleted = <String>[];
      await next.cleanUp((id) async => deleted.add(id));
      expect(deleted, [a.id]);
      expect(Workspace(prefs).pendingRemoval, isEmpty);
      await next.add('公司');
      expect(next.active!.id, isNot(a.id));
    },
  );

  testWidgets('add a template, search across sites and validate custom URLs', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('muse/browser'),
      (_) async =>
          throw PlatformException(code: 'unsupported', message: '测试浏览器'),
    );
    workspace = Workspace(prefs, templates: await Site.templates());
    await workspace.add('原账号');
    await tester.pumpWidget(MultiNestApp(workspace: workspace));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加平台'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'x.com'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'x.com'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加第一个账号'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '新账号');
    await tester.tap(find.text('打开 X'));
    await tester.pumpAndSettle();
    expect(workspace.active!.site.id, 'x');
    await tester.tap(find.byTooltip('全部账号'));
    await tester.pumpAndSettle();
    expect(find.text('原账号'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'x.com');
    await tester.pumpAndSettle();
    expect(find.text('原账号'), findsNothing);
    expect(find.text('新账号'), findsNWidgets(2));
    await tester.tap(find.byTooltip('添加平台'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义网站'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '示例');
    await tester.enterText(
      find.byType(TextFormField).last,
      'http://example.org',
    );
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.text('请填写有效的 HTTPS 网址'), findsOneWidget);
    await tester.enterText(
      find.byType(TextFormField).last,
      'https://example.org',
    );
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(Workspace(prefs).sites.last.url.host, 'example.org');
    expect(find.text('添加第一个账号'), findsOneWidget);
  });
}
