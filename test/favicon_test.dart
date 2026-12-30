import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multinest/favicon.dart';
import 'package:multinest/site.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'all built-in platforms have decodable icons, including legacy Muse',
    () async {
      final templates = await Site.templates();
      expect(
        bundledIcons.keys,
        unorderedEquals(templates.map((s) => s.url.origin)),
      );
      expect(bundledIcons[Site.muse.url.origin], isNotNull);
      for (final entry in bundledIcons.entries) {
        final data = await rootBundle.load(entry.value);
        final codec = await ui.instantiateImageCodec(
          Uint8List.sublistView(data),
        );
        final frame = await codec.getNextFrame();
        expect(frame.image.width, greaterThanOrEqualTo(32), reason: entry.key);
        frame.image.dispose();
        codec.dispose();
      }
    },
  );

  test(
    'links support relative paths and HTTPS CDNs, ignoring unsafe or unrelated links',
    () {
      final root = Uri.parse('https://example.org/');
      final list = iconCandidates(root, '''
      <link rel="stylesheet" href="style.css">
      <link rel="icon" href="http://wrong.test/thumb.png">
      <link rel="icon" href="data:,no">
      <link rel="shortcut icon" href="/site.ico">
      <link rel="apple-touch-icon" href="//cdn.example.org/a.png">
      <link href="other.png" rel="ICON">
      <link rel="icon" href="https://login:secret@wrong.test/">
    ''');
      expect(list.map((u) => u.toString()), [
        'https://cdn.example.org/a.png',
        'https://example.org/other.png',
        'https://example.org/site.ico',
        'https://example.org/favicon.ico',
      ]);
    },
  );

  test(
    'one fetch per origin, strips paths, skips bad responses, persists and reuses offline',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'multinest-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final icon = Uint8List.sublistView(
        await rootBundle.load('assets/icons/tiktok.png'),
      );
      final calls = <String>[];
      final cache = FaviconCache(
        directory: () async => directory,
        fetch: (url, {required page}) async {
          calls.add(url.toString());
          if (page) return utf8.encode('<link rel="icon" href="bad.png">');
          if (url.path == '/bad.png') return utf8.encode('<!doctype html>');
          return icon;
        },
      );
      final a = cache.load(Uri.parse('https://example.org/home?key=hidden#x'));
      final b = cache.load(Uri.parse('https://example.org/other'));
      expect(identical(a, b), isTrue);
      expect(await a, icon);
      expect(calls, [
        'https://example.org/',
        'https://example.org/bad.png',
        'https://example.org/favicon.ico',
      ]);
      var offlineCalls = 0;
      FaviconCache offline() => FaviconCache(
        directory: () async => directory,
        fetch: (_, {required page}) async {
          offlineCalls++;
          throw const SocketException('offline');
        },
      );
      final home = Uri.parse('https://example.org/');
      expect(await offline().load(home), icon);
      expect(offlineCalls, 0);
      final file = directory.listSync().whereType<File>().single;
      await file.setLastModified(
        DateTime.now().subtract(const Duration(days: 8)),
      );
      expect(await offline().load(home), icon);
      expect(offlineCalls, 2);
      expect(await offline().load(Uri.parse('https://other.example/')), isNull);
    },
  );
}
