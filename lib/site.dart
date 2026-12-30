import 'dart:convert';
import 'package:flutter/services.dart';

class Site {
  const Site._(
    this.id,
    this.name,
    this.url,
    this.category,
    this.color, {
    this.desktopOnMobile = false,
  });
  final String id;
  final String name;
  final Uri url;
  final String category;
  final int color;
  final bool desktopOnMobile;

  static final muse = Site._(
    'muse',
    'Muse',
    Uri.parse('https://muse.ai/'),
    '视频与创作',
    0xff6254e7,
  );

  static Uri? parseUrl(String input) {
    final value = input.trim();
    if (RegExp(r'[\s\\]').hasMatch(value)) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@') ||
        uri.port < 1 ||
        uri.port > 65535) {
      return null;
    }
    final label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
    if (!uri.host.contains(':') && !uri.host.split('.').every(label.hasMatch)) {
      return null;
    }
    return uri.path.isEmpty ? uri.replace(path: '/') : uri;
  }

  factory Site.fromJson(Map row) {
    final id = row['id'] as String;
    final name = (row['name'] as String).trim();
    final url = parseUrl(row['url']);
    final color = row['color'] as String;
    if (!RegExp(r'^[a-z0-9_-]+$').hasMatch(id) ||
        name.isEmpty ||
        url == null ||
        !RegExp(r'^[a-fA-F0-9]{6}$').hasMatch(color)) {
      throw const FormatException('Invalid site');
    }
    return Site._(
      id,
      name,
      url,
      row['category'],
      int.parse('ff$color', radix: 16),
      desktopOnMobile: row['desktopOnMobile'] == true,
    );
  }

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'url': url.toString(),
    'category': category,
    'color': color.toRadixString(16).substring(2),
    if (desktopOnMobile) 'desktopOnMobile': true,
  };

  static Future<List<Site>> templates() async {
    final rows =
        jsonDecode(await rootBundle.loadString('templates/sites.json')) as List;
    final sites = rows.map((r) => Site.fromJson(r)).toList();
    if (sites.map((s) => s.id).toSet().length != sites.length ||
        sites.singleWhere((s) => s.id == 'muse').url != muse.url) {
      throw const FormatException('Invalid catalog');
    }
    return sites;
  }
}
