import 'package:flutter/material.dart';
import 'site.dart';
import 'site_icon.dart';
import 'workspace.dart';

Future<Site?> pickSite(BuildContext context, Workspace workspace) async {
  final choice = await showDialog<Object>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('添加平台'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final category
                in workspace.templates.map((s) => s.category).toSet()) ...[
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 6),
                child: Text(
                  category,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
              for (final site in workspace.templates.where(
                (s) => s.category == category,
              ))
                Builder(
                  builder: (context) {
                    final added =
                        workspace.hasSite(site.name, site.url) ||
                        workspace.sites.any((s) => s.id == site.id);
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: SiteIcon(site),
                      title: Text(site.name),
                      subtitle: Text(site.url.host),
                      trailing: Icon(
                        added ? Icons.check_rounded : Icons.add_circle_outline,
                      ),
                      enabled: !added,
                      onTap: () => Navigator.pop(context, site),
                    );
                  },
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(context, 'custom'),
          icon: const Icon(Icons.language),
          label: const Text('自定义网站'),
        ),
      ],
    ),
  );
  if (choice is Site) return choice;
  if (choice != 'custom' || !context.mounted) return null;
  final form = GlobalKey<FormState>();
  var name = '', url = '';
  return showDialog<Site>(
    context: context,
    builder: (context) {
      void submit() {
        if (form.currentState!.validate()) {
          Navigator.pop(context, workspace.customSite(name, url));
        }
      }

      return AlertDialog(
        title: const Text('自定义网站'),
        scrollable: true,
        content: SizedBox(
          width: 380,
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  autofocus: true,
                  decoration: const InputDecoration(labelText: '平台名称'),
                  maxLength: 24,
                  onChanged: (v) => name = v.trim(),
                  validator: (_) => name.isEmpty ? '请输入平台名称' : null,
                ),
                const SizedBox(height: 8),
                TextFormField(
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '首页地址',
                    hintText: 'https://example.com/',
                  ),
                  onChanged: (v) => url = v.trim(),
                  onFieldSubmitted: (_) => submit(),
                  validator: (_) {
                    final uri = Site.parseUrl(url);
                    if (uri == null) return '请填写有效的 HTTPS 网址';
                    if (workspace.hasSite(name, uri)) return '名称或网址已添加';
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                const Text('地址会保存在本机。请使用公开首页，避免填写带有登录凭证的链接。'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(onPressed: submit, child: const Text('添加')),
        ],
      );
    },
  );
}
