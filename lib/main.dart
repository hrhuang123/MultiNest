import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'browser.dart';
import 'home.dart';
import 'workspace.dart';
import 'site.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
  runApp(MultiNestApp(workspace: workspace));
}

class MultiNestApp extends StatelessWidget {
  const MultiNestApp({super.key, required this.workspace});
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
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: Home(workspace: workspace),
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
    surface: Color(dark ? 0xff191a21 : 0xffffffff),
    surfaceContainerLow: Color(dark ? 0xff121318 : 0xfff6f7fb),
    primaryContainer: Color(dark ? 0xff322e56 : 0xffeae8ff),
    onSurface: Color(dark ? 0xfff2f1fa : 0xff202130),
    onSurfaceVariant: Color(dark ? 0xffb0b0c2 : 0xff616479),
    outlineVariant: Color(dark ? 0xff30313e : 0xffe4e5ee),
  );
  return ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    dividerColor: colors.outlineVariant,
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: colors.onSurfaceVariant,
        iconSize: 20,
      ),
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
