import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multinest/browser.dart';
import 'package:multinest/scripts.dart';
import 'package:multinest/site.dart';
import 'package:multinest/workspace.dart';

void main() {
  const id = '00000000-0000-4000-8000-000000000001';
  const channel = MethodChannel('muse/browser');

  testWidgets('toolbar adapts to its pane and keeps the account accessible', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'unsupported', message: '不可用'),
    );
    final account = Account(id, '工作账号-xxxxxxxxxxxxxxxxxxxxxxxxx-42', Site.muse);
    final scripts = ScriptStore(Directory.systemTemp);
    addTearDown(scripts.dispose);
    scripts.scripts.add(
      Script.parse(
        '// ==UserScript==\n// @name 测试脚本\n// ==/UserScript==',
        accounts: {id},
        enabled: true,
      ),
    );
    var switches = 0;
    var desktop = false;
    Future<void> showPane(double width) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: width,
              child: AccountBrowsers(
                accounts: [account],
                activeId: id,
                scripts: scripts,
                menu: IconButton(
                  onPressed: () {},
                  icon: const Icon(Icons.menu),
                ),
                onSwitchAccount: () => switches++,
                onToggleDesktopMode: (_, value) async {
                  desktop = value;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    // The simulated window is 800 wide even when its browser pane is narrow.
    await showPane(320);
    expect(find.textContaining(RegExp(r'^工.*….*42$')), findsOneWidget);
    expect(find.byTooltip(account.name), findsOneWidget);
    expect(find.text('muse.ai'), findsOneWidget);
    expect(find.byTooltip('刷新'), findsNothing);
    expect(find.byTooltip('脚本命令'), findsNothing);
    expect(find.text('返回平台首页'), findsNothing);
    await tester.longPress(find.text('muse.ai'));
    await tester.pump();
    expect(find.text('${account.name}\nmuse.ai'), findsOneWidget);
    expect(switches, 0);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.text('muse.ai'));
    expect(switches, 1);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    for (final action in ['刷新', '复制当前链接', '脚本命令', '测试脚本', '切换为桌面版']) {
      expect(find.text(action), findsOneWidget);
    }
    await tester.tap(find.text('切换为桌面版'));
    await tester.pumpAndSettle();
    expect(desktop, isTrue);

    await showPane(456);
    expect(find.byTooltip('复制当前链接'), findsOneWidget);
    expect(find.byTooltip('更多操作'), findsOneWidget);
    expect(find.byTooltip('前进'), findsNothing);
    await showPane(720);
    expect(find.byTooltip('更多操作'), findsNothing);
    expect(find.byTooltip('脚本命令'), findsOneWidget);
    expect(find.byTooltip('前进'), findsOneWidget);
  });

  testWidgets(
    'history and failed navigation use the active native page',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      late String native;
      final commands = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          native = 'muse/browser/${call.arguments['id']}';
          messenger.setMockMethodCallHandler(MethodChannel(native), (
            command,
          ) async {
            commands.add(command);
            return null;
          });
        }
        return null;
      });
      Future<void> event(String method, Object? value) async {
        await messenger.handlePlatformMessage(
          native,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, value),
          ),
          (_) {},
        );
        await tester.pump();
      }

      bool enabled(IconData icon) =>
          tester
              .widget<IconButton>(find.widgetWithIcon(IconButton, icon))
              .onPressed !=
          null;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Browser(account: Account(id, '工作', Site.muse), menu: null),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await event('ready', Site.muse.url.toString());
      expect(enabled(Icons.arrow_back_rounded), isFalse);
      expect(enabled(Icons.arrow_forward_rounded), isFalse);
      await event('history', {
        'back': true,
        'forward': false,
        'url': 'https://app.muse.ai/1',
      });
      expect(enabled(Icons.arrow_back_rounded), isTrue);
      expect(find.text('app.muse.ai'), findsOneWidget);
      await tester.tap(find.byTooltip('后退'));
      await tester.pump();
      expect(commands.last.method, 'back');
      await event('history', {'back': false, 'forward': true});
      expect(enabled(Icons.arrow_back_rounded), isFalse);
      expect(enabled(Icons.arrow_forward_rounded), isTrue);

      const target = 'https://video.muse.ai/detail/47?tab=comments';
      await event('failure', target);
      // WebKit can restore its previous URL after a failed provisional load.
      await event('history', {
        'back': false,
        'forward': true,
        'url': 'https://muse.ai/',
      });
      expect(find.text('video.muse.ai'), findsOneWidget);
      await tester.tap(find.text('重试当前页'));
      await tester.pump();
      expect(commands.last.method, 'reload');
      expect(commands.last.arguments, target);
      await event('loading', target);
      expect(find.text('重试当前页'), findsNothing);
      await event('failure', target);
      await tester.tap(find.text('返回平台首页'));
      await tester.pump();
      expect(commands.last.method, 'home');
      expect(commands.last.arguments, Site.muse.url.toString());
    },
    skip: !Platform.isMacOS,
  );
}
