import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:url_launcher/url_launcher.dart';

const appVersion = '1.2.0';
const releaseRepository = String.fromEnvironment('MULTINEST_REPOSITORY');

bool validRepository(String value) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$').hasMatch(value) &&
    !value.endsWith('/.') &&
    !value.endsWith('/..');

class Release {
  const Release(this.version, this.page);

  final Version version;
  final Uri page;

  // The response cannot select a different host or an executable.
  static Release? parse(String repo, Object? value) {
    if (!validRepository(repo) ||
        value is! Map ||
        value['draft'] != false ||
        value['prerelease'] != false) {
      return null;
    }
    final tag = value['tag_name'];
    if (tag is! String || !RegExp(r'^v\d+\.\d+\.\d+$').hasMatch(tag)) {
      return null;
    }
    final version = Version.parse(tag.substring(1));
    return Release(
      version,
      Uri.https('github.com', '/$repo/releases/tag/$tag'),
    );
  }
}

Future<Release?> latestRelease(String repo) async {
  if (!validRepository(repo)) throw const FormatException();
  final client = HttpClient()..userAgent = 'MultiNest/$appVersion';
  Future<Release?> fetch() async {
    final request = await client.getUrl(
      Uri.https('api.github.com', '/repos/$repo/releases/latest'),
    );
    request.followRedirects = false;
    request.headers.set('Accept', 'application/vnd.github+json');
    final response = await request.close();
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw const HttpException('Cannot check release');
    }
    final data = <int>[];
    await for (final chunk in response) {
      if (data.length + chunk.length > 1024 * 1024) {
        throw const FormatException();
      }
      data.addAll(chunk);
    }
    final release = Release.parse(repo, jsonDecode(utf8.decode(data)));
    if (release == null) throw const FormatException();
    return release;
  }

  try {
    return await fetch().timeout(const Duration(seconds: 12));
  } finally {
    client.close(force: true);
  }
}

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    super.key,
    this.repository = releaseRepository,
    this.check = latestRelease,
  });
  final String repository;
  final Future<Release?> Function(String) check;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool checking = false;
  String? message;
  Release? available;

  Future<void> check() async {
    setState(() {
      checking = true;
      message = null;
      available = null;
    });
    try {
      final release = await widget.check(widget.repository);
      if (!mounted) return;
      if (release == null) {
        message = '未找到公开的正式版本。';
      } else if (release.version > Version.parse(appVersion)) {
        available = release;
        message = '发现新版本 v${release.version}';
      } else {
        message = '当前已是最新版本。';
      }
    } catch (_) {
      message = '暂时无法检查更新，请稍后再试。';
    }
    if (mounted) setState(() => checking = false);
  }

  Future<void> open(Release release) async {
    try {
      if (await launchUrl(release.page, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // The system may not have a default browser.
    }
    if (mounted) setState(() => message = '无法打开浏览器，请复制发布页链接。');
  }

  @override
  Widget build(BuildContext context) {
    final enabled = validRepository(widget.repository);
    final release = available;
    return AlertDialog(
      scrollable: true,
      title: const Text('关于 MultiNest'),
      content: SizedBox(
        width: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('当前版本 v$appVersion'),
            const SizedBox(height: 12),
            if (enabled) ...[
              Text('GitHub · ${widget.repository}'),
              const SizedBox(height: 10),
              const Text('仅在点击检查时访问公开发布页接口，不会发送账号数据。'),
              if (checking)
                const Padding(
                  padding: EdgeInsets.only(top: 16),
                  child: LinearProgressIndicator(),
                ),
              if (message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    message!,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              if (release != null) SelectableText(release.page.toString()),
            ] else
              const Text('此构建未配置 GitHub 发布仓库，无法在线检查更新。'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (release != null)
          FilledButton(
            onPressed: () => open(release),
            child: const Text('打开发布页'),
          )
        else if (enabled)
          FilledButton(
            onPressed: checking ? null : check,
            child: const Text('检查更新'),
          ),
      ],
    );
  }
}
