import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'browser.dart';
import 'home.dart';
import 'session_sync.dart';
import 'workspace.dart';
import 'site.dart';
import 'scripts.dart';
import 'ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  initSessionBridge();
  late final Workspace workspace;
  try {
    workspace = Workspace(
      await SharedPreferences.getInstance(),
      templates: await Site.templates(),
    );
    await workspace.migrateIfNeeded();
  } catch (_) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('无法读取或保存账号配置。请保留应用数据，检查存储空间后重试。')),
        ),
      ),
    );
    return;
  }
  await workspace.cleanUp(deleteBrowserData);
  unawaited(
    SessionBridge.instance.prune(workspace.accounts.map((a) => a.id).toSet()),
  );
  ScriptStore? scripts;
  try {
    scripts = await ScriptStore.open();
  } catch (_) {
    // Script storage must not block access to existing browser profiles.
  }
  runApp(MultiNestApp(workspace: workspace, scripts: scripts));
}

class MultiNestApp extends StatelessWidget {
  const MultiNestApp({super.key, required this.workspace, this.scripts});
  final ScriptStore? scripts;
  final Workspace workspace;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: workspace,
    builder: (context, _) => MaterialApp(
      title: 'MultiNest',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      themeMode: workspace.mode,
      themeAnimationDuration: uiDuration,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: Home(workspace: workspace, scripts: scripts),
    ),
  );
}

ThemeData _theme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xff5044dc),
    brightness: brightness,
    primary: Color(dark ? 0xffb5afff : 0xff5145d8),
    onPrimary: Color(dark ? 0xff201956 : 0xffffffff),
    surface: Color(dark ? 0xff171820 : 0xffffffff),
    surfaceContainerLow: Color(dark ? 0xff1d1f29 : 0xfff6f7fb),
    surfaceContainer: Color(dark ? 0xff13141b : 0xffeef0f7),
    surfaceContainerHigh: Color(dark ? 0xff292b38 : 0xfff6f7fb),
    surfaceContainerHighest: Color(dark ? 0xff333545 : 0xffe8eaf3),
    primaryContainer: Color(dark ? 0xff322e56 : 0xffeae8ff),
    onSurface: Color(dark ? 0xfff2f1fa : 0xff202130),
    onSurfaceVariant: Color(dark ? 0xffb0b0c2 : 0xff616479),
    outlineVariant: Color(dark ? 0xff3a3c4b : 0xffe1e3ed),
  );
  return ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    dividerColor: colors.outlineVariant,
    dividerTheme: DividerThemeData(color: colors.outlineVariant),
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w700,
        color: colors.onSurface,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dark ? colors.surfaceContainerLow : colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: colors.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      color: colors.surfaceContainerLow,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: dark ? colors.surfaceContainerHigh : colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(iconSize: 20),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}
