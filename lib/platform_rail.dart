import 'package:flutter/material.dart';

import 'site.dart';
import 'site_icon.dart';
import 'ui.dart';

enum _Setting { system, light, dark, about }

class PlatformRail extends StatelessWidget {
  const PlatformRail({
    super.key,
    required this.sites,
    required this.selected,
    required this.mode,
    required this.onSite,
    required this.onAdd,
    required this.onScripts,
    required this.onSync,
    required this.onAbout,
    required this.onMode,
  });

  final List<Site> sites;
  final Site? selected;
  final ThemeMode mode;
  final ValueChanged<Site?> onSite;
  final VoidCallback onAdd, onScripts, onSync, onAbout;
  final ValueChanged<ThemeMode> onMode;

  bool _mobile(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.android ||
      Theme.of(context).platform == TargetPlatform.iOS;

  Widget _toolLabel(BuildContext context, IconData icon, String label) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 20,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );

  Widget _siteButton(BuildContext context, Site? site) {
    final active = site == selected;
    final colors = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : uiDuration;
    return Tooltip(
      message: site?.name ?? '全部账号',
      child: Semantics(
        selected: active,
        button: true,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            AnimatedContainer(
              height: active ? 26 : 0,
              width: 3,
              duration: duration,
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: const BorderRadius.horizontal(
                  right: Radius.circular(4),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: AnimatedContainer(
                duration: duration,
                decoration: BoxDecoration(
                  color: active ? colors.primaryContainer : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  clipBehavior: Clip.antiAlias,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    onTap: () => onSite(site),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 48),
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      alignment: Alignment.center,
                      child: site == null
                          ? Icon(
                              Icons.grid_view_rounded,
                              color: active
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SiteIcon(site, size: 30),
                                const SizedBox(height: 3),
                                Text(
                                  site.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: active
                                        ? colors.primary
                                        : colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settings(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopupMenuButton<_Setting>(
      tooltip: '设置',
      position: PopupMenuPosition.under,
      icon: _mobile(context) ? null : const Icon(Icons.settings_outlined),
      child: _mobile(context)
          ? _toolLabel(context, Icons.settings_outlined, '设置')
          : null,
      onSelected: (setting) {
        switch (setting) {
          case _Setting.system:
            onMode(ThemeMode.system);
          case _Setting.light:
            onMode(ThemeMode.light);
          case _Setting.dark:
            onMode(ThemeMode.dark);
          case _Setting.about:
            onAbout();
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem<_Setting>(
          enabled: false,
          height: 36,
          child: Text(
            '外观',
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
        ),
        for (final (value, theme, label, icon) in const [
          (
            _Setting.system,
            ThemeMode.system,
            '跟随系统',
            Icons.brightness_auto_outlined,
          ),
          (_Setting.light, ThemeMode.light, '浅色', Icons.light_mode_outlined),
          (_Setting.dark, ThemeMode.dark, '深色', Icons.dark_mode_outlined),
        ])
          PopupMenuItem<_Setting>(
            value: value,
            child: Semantics(
              selected: mode == theme,
              child: Row(
                children: [
                  Icon(icon, size: 19),
                  const SizedBox(width: 12),
                  Expanded(child: Text(label)),
                  if (mode == theme)
                    Icon(Icons.check_rounded, size: 19, color: colors.primary),
                ],
              ),
            ),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem<_Setting>(
          value: _Setting.about,
          child: Row(
            children: [
              Icon(Icons.info_outline_rounded, size: 19),
              SizedBox(width: 12),
              Flexible(child: Text('关于与更新')),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const divider = SizedBox(width: 32, child: Divider(height: 16));
    final platforms = Column(
      children: [
        const SizedBox(height: 6),
        _siteButton(context, null),
        divider,
        for (final site in sites) _siteButton(context, site),
        const SizedBox(height: 5),
        IconButton.filledTonal(
          tooltip: '添加平台',
          onPressed: onAdd,
          icon: const Icon(Icons.add_rounded),
          style: IconButton.styleFrom(
            backgroundColor: colors.primaryContainer,
            foregroundColor: colors.primary,
          ),
        ),
        const SizedBox(height: 6),
      ],
    );
    final tools = Column(
      children: [
        divider,
        if (_mobile(context)) ...[
          Tooltip(
            message: '扩展管理',
            child: InkWell(
              onTap: onScripts,
              child: _toolLabel(context, Icons.extension_outlined, '扩展'),
            ),
          ),
          Tooltip(
            message: '局域网同步',
            child: InkWell(
              onTap: onSync,
              child: _toolLabel(context, Icons.sync_rounded, '同步'),
            ),
          ),
        ] else ...[
          IconButton(
            tooltip: '扩展管理',
            icon: const Icon(Icons.extension_outlined),
            onPressed: onScripts,
          ),
          IconButton(
            tooltip: '局域网同步',
            icon: const Icon(Icons.sync_rounded),
            onPressed: onSync,
          ),
        ],
        _settings(context),
        const SizedBox(height: 8),
      ],
    );
    return SizedBox(
      width: 64,
      child: Material(
        color: colors.surfaceContainer,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxHeight < 320) {
              return SingleChildScrollView(
                primary: false,
                child: Column(children: [platforms, tools]),
              );
            }
            return Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    primary: false,
                    child: platforms,
                  ),
                ),
                tools,
              ],
            );
          },
        ),
      ),
    );
  }
}
