import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multinest/updates.dart';
import 'package:pub_semver/pub_semver.dart';

void main() {
  const repo = 'demo/MultiNest';
  const stable = {
    'tag_name': 'v1.10.0',
    'draft': false,
    'prerelease': false,
    'html_url': 'https://example.org/untrusted',
  };

  test('app and package versions match', () {
    final source = File('pubspec.yaml').readAsStringSync();
    expect(source, contains('version: $appVersion+'));
  });

  test('stable releases use semantic versions and fixed GitHub links', () {
    final release = Release.parse(repo, stable)!;
    expect(release.version > Version.parse('1.9.0'), isTrue);
    expect(
      release.page.toString(),
      'https://github.com/demo/MultiNest/releases/tag/v1.10.0',
    );
    for (final bad in [
      '',
      '/demo',
      'demo/..',
      'a/b/c',
      'https://example.org/a',
      'a/b?key',
    ]) {
      expect(Release.parse(bad, stable), isNull);
    }
    for (final flags in [
      {'prerelease': true},
      {'draft': true},
      {'tag_name': 'v2.0.0-beta.1'},
      {'tag_name': 'v1.0.0/../a'},
      {'tag_name': 'latest'},
    ]) {
      expect(Release.parse(repo, {...stable, ...flags}), isNull);
    }
  });

  testWidgets('unconfigured builds make no update requests', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: UpdateDialog(
          repository: '',
          check: (_) async => fail('unexpected network request'),
        ),
      ),
    );
    expect(find.textContaining('未配置'), findsOneWidget);
    expect(find.text('检查更新'), findsNothing);
  });

  testWidgets(
    'requests only on demand and handles failures, empty and newer releases',
    (tester) async {
      int count = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: UpdateDialog(
            repository: repo,
            check: (value) async {
              expect(value, repo);
              count++;
              if (count == 1) throw const SocketException('offline');
              if (count == 2) return null;
              if (count == 3) {
                return Release(
                  Version.parse(appVersion),
                  Uri.parse('https://github.com/'),
                );
              }
              return Release(
                Version.parse('99.0.0'),
                Uri.parse('https://github.com/'),
              );
            },
          ),
        ),
      );
      expect(count, 0);
      for (final message in ['暂时无法', '未找到', '已是最新', '发现新版本']) {
        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();
        expect(find.textContaining(message), findsOneWidget);
      }
      expect(count, 4);
      expect(find.text('打开发布页'), findsOneWidget);
    },
  );
}
