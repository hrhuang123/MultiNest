import 'package:flutter/material.dart';

/// A shared, scrollable step with the next action always in reach. When a
/// keyboard or a very short window leaves too little room, scroll as one unit.
class SyncStep extends StatelessWidget {
  const SyncStep({
    super.key,
    required this.number,
    required this.title,
    required this.description,
    required this.children,
    required this.action,
    this.summary,
    this.secondary,
    this.progress,
    this.error,
  });

  final int number;
  final String title, description;
  final List<Widget> children;
  final Widget action;
  final Widget? secondary;
  final String? summary, progress, error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final content = [
      Row(
        children: [
          for (var i = 0; i < 4; i++)
            Expanded(
              child: Container(
                height: 4,
                margin: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: i < number
                      ? colors.primary
                      : colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(child: Text(title, style: theme.textTheme.titleLarge)),
          const SizedBox(width: 8),
          Text(
            '$number / 4',
            style: theme.textTheme.labelLarge?.copyWith(color: colors.primary),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        description,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 18),
      ...children,
    ];
    final controls = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null) SyncNotice(error!, alert: true),
          if (progress != null) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text(progress!, maxLines: 2, overflow: TextOverflow.ellipsis),
            ?secondary,
          ] else ...[
            if (summary != null) ...[
              Text(
                summary!,
                style: theme.textTheme.titleSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
            ],
            if (secondary == null)
              action
            else
              Row(
                children: [
                  Expanded(child: secondary!),
                  const SizedBox(width: 8),
                  Expanded(flex: 2, child: action),
                ],
              ),
          ],
        ],
      ),
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxHeight <
                280 * MediaQuery.textScalerOf(context).scale(1);
            final list = ListView(
              padding: const EdgeInsets.all(16),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                ...content,
                if (compact) ...[const SizedBox(height: 8), controls],
              ],
            );
            return Column(
              children: [
                Expanded(child: list),
                if (!compact) ...[
                  const Divider(height: 1),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * .55,
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      child: controls,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class SyncNotice extends StatelessWidget {
  const SyncNotice(this.text, {super.key, this.alert = false});
  final String text;
  final bool alert;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = alert
        ? colors.onErrorContainer
        : colors.onPrimaryContainer;
    return Semantics(
      liveRegion: alert,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: alert ? colors.errorContainer : colors.primaryContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              alert ? Icons.warning_amber_rounded : Icons.info_outline,
              color: foreground,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(color: foreground)),
            ),
          ],
        ),
      ),
    );
  }
}

class SyncDetails extends StatelessWidget {
  const SyncDetails(
    this.title,
    this.items, {
    super.key,
    this.expanded = false,
    this.alert = false,
  });
  final String title;
  final List<String> items;
  final bool expanded, alert;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: PageStorageKey(title),
        title: Text(
          '$title · ${items.length}',
          style: alert ? TextStyle(color: colors.error) : null,
        ),
        initiallyExpanded: expanded,
        shape: const Border(),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(item),
            ),
        ],
      ),
    );
  }
}
