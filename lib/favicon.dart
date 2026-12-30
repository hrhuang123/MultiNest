import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html;
import 'package:path_provider_windows/path_provider_windows.dart';

import 'site.dart';

// Match by origin, including for sites saved before icons were available.
const bundledIcons = {
  'https://muse.ai': 'assets/icons/muse.ico',
  'https://x.com': 'assets/icons/x.png',
  'https://www.facebook.com': 'assets/icons/facebook.ico',
  'https://www.douyin.com': 'assets/icons/douyin.ico',
  'https://www.tiktok.com': 'assets/icons/tiktok.png',
  'https://www.xiaohongshu.com': 'assets/icons/xiaohongshu.png',
};

const _maxBytes = 512 * 1024;
const _maxHead = 96 * 1024;

typedef IconFetch = Future<Uint8List?> Function(Uri url, {required bool page});

// This client is separate from all signed-in WebViews. Do not send the
// configured home path, query, cookies, or a referring page to icon servers.
Future<Uint8List?> _fetch(Uri url, {required bool page}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  Future<Uint8List?> read() async {
    var target = url;
    for (var hop = 0; hop <= 3; hop++) {
      final request = await client.getUrl(target);
      request.followRedirects = false;
      final response = await request.close();
      if (response.isRedirect) {
        final next = response.headers.value(HttpHeaders.locationHeader);
        if (next == null) return null;
        final uri = Site.parseUrl(target.resolve(next).toString());
        if (uri == null || (page && uri.origin != url.origin)) return null;
        target = uri;
        await response.listen(null).cancel();
        continue;
      }
      if (response.statusCode != 200 ||
          (!page && response.contentLength > _maxBytes)) {
        return null;
      }
      final data = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (page && data.length + chunk.length >= _maxHead) {
          data.add(chunk.sublist(0, _maxHead - data.length));
          break;
        }
        if (data.length + chunk.length > _maxBytes) return null;
        data.add(chunk);
      }
      return data.takeBytes();
    }
    return null;
  }

  try {
    return await read().timeout(const Duration(seconds: 6));
  } finally {
    client.close(force: true);
  }
}

Iterable<Uri> iconCandidates(Uri root, String markup) {
  final preferred = <Uri>{};
  final others = <Uri>{};
  final doc = html.parse(markup);
  for (final link in doc.querySelectorAll('link[rel][href]')) {
    final rel = link.attributes['rel']!.toLowerCase().split(RegExp(r'\s+'));
    final touch =
        rel.contains('apple-touch-icon') ||
        rel.contains('apple-touch-icon-precomposed');
    if (!touch && !rel.contains('icon')) continue;
    final href = link.attributes['href']!.trim();
    if (href.isEmpty || href.length > 2048) continue;
    final ref = Uri.tryParse(href);
    if (ref == null) continue;
    final uri = Site.parseUrl(root.resolveUri(ref).toString());
    if (uri == null || uri.path.toLowerCase().endsWith('.svg')) continue;
    if (touch || uri.path.toLowerCase().endsWith('.png')) {
      preferred.add(uri);
    } else {
      others.add(uri);
    }
  }
  return {
    ...preferred.followedBy(others).take(3),
    root.resolve('/favicon.ico'),
  };
}

Future<Directory> _cacheDirectory() async {
  final base = Platform.isWindows
      ? await PathProviderWindows().getApplicationCachePath()
      : Directory.systemTemp.path;
  if (base == null) throw const FileSystemException();
  return Directory('$base/multinest-icons-v1');
}

// Validate bytes before accepting a response. Many sites return an HTML
// login page with HTTP 200 even for missing favicon files.
Future<bool> _decodable(Uint8List bytes) async {
  if (bytes.isEmpty || bytes.length > _maxBytes) return false;
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width > 2048 ||
        descriptor.height > 2048 ||
        descriptor.width < 8 ||
        descriptor.height < 8) {
      return false;
    }
    codec = await descriptor.instantiateCodec(
      targetWidth: 64,
      targetHeight: 64,
    );
    final frame = await codec.getNextFrame();
    frame.image.dispose();
    return true;
  } catch (_) {
    return false;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

class FaviconCache {
  FaviconCache({this.fetch = _fetch, this.directory = _cacheDirectory});
  static final shared = FaviconCache();
  final IconFetch fetch;
  final Future<Directory> Function() directory;
  final _requests = <String, ({DateTime until, Future<Uint8List?> bytes})>{};

  Future<Uint8List?> load(Uri home) {
    final origin = home.origin;
    final now = DateTime.now();
    final cached = _requests[origin];
    if (cached != null && cached.until.isAfter(now)) return cached.bytes;
    if (_requests.length >= 48) _requests.remove(_requests.keys.first);
    final bytes = _load(Uri.parse('$origin/'));
    _requests[origin] = (
      until: now.add(const Duration(minutes: 5)),
      bytes: bytes,
    );
    return bytes;
  }

  Future<Uint8List?> _load(Uri root) async {
    File? file;
    Uint8List? stale;
    try {
      final dir = await directory();
      final key = sha256.convert(utf8.encode(root.origin));
      file = File('${dir.path}/$key');
      if (await file.exists() && await file.length() <= _maxBytes) {
        final bytes = await file.readAsBytes();
        if (await _decodable(bytes)) {
          if (DateTime.now().difference(await file.lastModified()) <
              const Duration(days: 7)) {
            return bytes;
          }
          stale = bytes;
        }
      }
    } on Exception {
      // A cache directory is optional, e.g. on a read-only filesystem.
    }
    var candidates = <Uri>[root.resolve('/favicon.ico')];
    try {
      final head = await fetch(root, page: true);
      if (head != null) {
        candidates = iconCandidates(
          root,
          utf8.decode(head, allowMalformed: true),
        ).toList();
      }
    } on Exception {
      // Try the standard icon even when the home page is inaccessible.
    }
    for (final uri in candidates) {
      try {
        final bytes = await fetch(uri, page: false);
        if (bytes == null || !await _decodable(bytes)) continue;
        if (file != null) {
          try {
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes);
          } on FileSystemException {
            // Keep the memory copy.
          }
        }
        return bytes;
      } on Exception {
        continue;
      }
    }
    return stale;
  }
}
