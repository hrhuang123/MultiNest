import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multinest/main.dart';
import 'package:multinest/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'switching reuses each native view and navigates only once',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final workspace = Workspace(await SharedPreferences.getInstance());
      await workspace.add('甲');
      final a = workspace.active!;
      await workspace.add('乙');
      final b = workspace.active!;
      await workspace.add('丙');
      await workspace.select(a);

      // Record the messages reaching the native view boundary, including
      // navigation commands that would reset a retained page.
      final created = <String>[];
      final disposed = <String>[];
      final navigations = <String>[];
      final homes = <String>[];
      final profiles = <int, String>{};
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('muse/browser'),
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final id = call.arguments['id'] as int;
          final data = call.arguments['params'] as Uint8List;
          final profile =
              const StandardMessageCodec().decodeMessage(
                    ByteData.sublistView(data),
                  )
                  as String;
          profiles[id] = profile;
          created.add(profile);
          messenger.setMockMethodCallHandler(
            MethodChannel('muse/browser/$id'),
            (command) async {
              if (command.method == 'home' || command.method == 'reload') {
                navigations.add(profile);
                homes.add(command.arguments as String);
              }
              return null;
            },
          );
        } else if (call.method == 'dispose') {
          disposed.add(profiles.remove(call.arguments)!);
        }
        return null;
      });

      // The simulated WebView never finishes loading, so pump frames instead
      // of waiting on its indeterminate progress indicator.
      Future<void> render() async {
        await tester.pump();
        await tester.pump();
      }

      await tester.pumpWidget(MultiNestApp(workspace: workspace));
      await render();
      expect(created, [a.id]);
      final original = tester.state(find.byType(AppKitView));
      await tester.tap(find.text('乙').last);
      await render();
      expect(
        tester.widget<AppKitView>(find.byType(AppKitView)).creationParams,
        b.id,
      );
      final second = tester.state(find.byType(AppKitView));
      await tester.tap(find.text('甲').last);
      await render();
      expect(tester.state(find.byType(AppKitView)), same(original));
      expect(disposed, isEmpty);
      expect(created, [a.id, b.id]);
      expect(navigations, [a.id, b.id]);

      final other = workspace.customSite('示例', 'https://example.org/app');
      await workspace.addSite(other);
      await render();
      await tester.tap(find.byTooltip('示例'));
      await render();
      expect(find.byType(AppKitView), findsNothing);
      expect(disposed, isEmpty);
      await tester.tap(find.byTooltip('Muse'));
      await render();
      expect(tester.state(find.byType(AppKitView)), same(original));
      expect(homes, ['https://muse.ai/', 'https://muse.ai/']);

      await workspace.rename(b, '工作');
      await workspace.select(workspace.accounts[1]);
      await render();
      await workspace.remove(a);
      await render();
      expect(disposed, [a.id]);
      expect(tester.state(find.byType(AppKitView)), same(second));
      expect(navigations, [a.id, b.id]);

      final c = workspace.accounts.last;
      await workspace.select(c);
      await render();
      tester.binding.handleMemoryPressure();
      await render();
      expect(disposed, [a.id, b.id]);
      expect(profiles.values, [c.id]);
      await workspace.select(workspace.accounts.first);
      await render();
      expect(navigations, [a.id, b.id, c.id, b.id]);
      expect(workspace.accounts, hasLength(2));
      await workspace.add('跨平台', site: other);
      await render();
      expect(homes.last, 'https://example.org/app');
      await tester.tap(find.byTooltip('Muse'));
      await render();
      expect(navigations, hasLength(5));
    },
    skip: !Platform.isMacOS,
  );

  testWidgets(
    'background media suspension, link copying and desktop shortcuts work',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final workspace = Workspace(await SharedPreferences.getInstance());
      await workspace.add('大号');
      final a = workspace.active!;
      await workspace.add('小号');
      final b = workspace.active!;
      await workspace.select(a);

      final activeStates = <String, List<bool>>{};
      final commands = <String>[];
      final channels = <String, int>{};
      String? copiedText;
      final messenger = tester.binding.defaultBinaryMessenger;

      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('muse/browser'),
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final id = call.arguments['id'] as int;
          final data = call.arguments['params'] as Uint8List;
          final profile =
              const StandardMessageCodec().decodeMessage(
                    ByteData.sublistView(data),
                  )
                  as String;
          channels[profile] = id;
          messenger.setMockMethodCallHandler(
            MethodChannel('muse/browser/$id'),
            (command) async {
              if (command.method == 'active') {
                activeStates
                    .putIfAbsent(profile, () => [])
                    .add(command.arguments as bool);
              } else if (command.method == 'reload' ||
                  command.method == 'back' ||
                  command.method == 'forward') {
                commands.add('$profile:${command.method}');
              }
              return null;
            },
          );
        }
        return null;
      });

      Future<void> render() async {
        await tester.pump();
        await tester.pump();
      }

      await tester.pumpWidget(MultiNestApp(workspace: workspace));
      await render();

      // Simulate native navigation reporting a full HTTPS page URL.
      final aViewId = channels[a.id]!;
      await messenger.handlePlatformMessage(
        'muse/browser/$aViewId',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('ready', 'https://muse.ai/videos/123?tab=comments'),
        ),
        (_) {},
      );
      await render();

      await tester.tap(find.byTooltip('复制当前链接'));
      await render();
      expect(copiedText, 'https://muse.ai/videos/123?tab=comments');

      // Cmd+2 switches to the second visible account and suspends the first.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
      await render();
      expect(workspace.active!.id, b.id);
      expect(activeStates[a.id], [false]);

      // Cmd+R reloads the active account; Cmd+[ navigates back.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
      await render();
      expect(commands, ['${b.id}:reload', '${b.id}:back']);

      // Switching back via Cmd+1 resumes media on A and suspends B.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
      await render();
      expect(workspace.active!.id, a.id);
      expect(activeStates[a.id], [false, true]);
      expect(activeStates[b.id], [false]);

      // Cmd+K expands/focuses the account search field.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
      await render();
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
    },
    skip: !Platform.isMacOS,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
