import 'package:flutter/material.dart';

const uiDuration = Duration(milliseconds: 180);

/// A one-line label with literal, case-insensitive search highlights.
class SearchMatch extends StatelessWidget {
  const SearchMatch(
    this.value, {
    super.key,
    this.query = '',
    this.style,
    this.textAlign = TextAlign.start,
    this.fullLabel,
  });

  final String value, query;
  final String? fullLabel;
  final TextStyle? style;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final Iterable<RegExpMatch> matches = query.isEmpty
        ? const []
        : RegExp(RegExp.escape(query), caseSensitive: false).allMatches(value);
    if (matches.isEmpty) {
      return Text(
        value,
        style: style,
        textAlign: textAlign,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        semanticsLabel: fullLabel,
      );
    }
    final colors = Theme.of(context).colorScheme;
    final highlight = TextStyle(
      color: colors.onSecondaryContainer,
      backgroundColor: colors.secondaryContainer,
      decoration: TextDecoration.underline,
    );
    final spans = <InlineSpan>[];
    var offset = 0;
    for (final match in matches) {
      spans.add(TextSpan(text: value.substring(offset, match.start)));
      spans.add(TextSpan(text: match[0], style: highlight));
      offset = match.end;
    }
    spans.add(TextSpan(text: value.substring(offset)));
    return Text.rich(
      TextSpan(children: spans),
      style: style,
      textAlign: textAlign,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      semanticsLabel: fullLabel,
    );
  }
}

/// Keeps both ends of a long remark visible, including emoji and account numbers.
class AccountLabel extends StatelessWidget {
  const AccountLabel(
    this.name, {
    super.key,
    this.style,
    this.query = '',
    this.textAlign = TextAlign.start,
  });
  final String name, query;
  final TextStyle? style;
  final TextAlign textAlign;

  String _fit(BuildContext context, double width) {
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
      locale: Localizations.maybeLocaleOf(context),
    );
    bool fits(String text) {
      painter.text = TextSpan(text: text, style: resolved);
      painter.layout();
      return painter.width <= width;
    }

    try {
      if (fits(name)) return name;
      final letters = name.characters;
      final match = query.isEmpty
          ? -1
          : RegExp(
                  RegExp.escape(query),
                  caseSensitive: false,
                ).firstMatch(name)?.start ??
                -1;
      // When filtering, keep the matched portion in the visible window.
      final start = match < 0 ? -1 : name.substring(0, match).characters.length;
      final count = letters.length;
      String shorten(int keep) {
        if (start >= 0) {
          final from =
              (start - (keep - query.characters.length).clamp(0, keep) ~/ 2)
                  .clamp(0, count - keep);
          return '${from > 0 ? '…' : ''}${letters.skip(from).take(keep)}${from + keep < count ? '…' : ''}';
        }
        final tail = (keep * .4).ceil();
        return '${letters.take(keep - tail)}…${letters.takeLast(tail)}';
      }

      var low = 0, high = count - 1;
      while (low < high) {
        final mid = (low + high + 1) ~/ 2;
        if (fits(shorten(mid))) {
          low = mid;
        } else {
          high = mid - 1;
        }
      }
      return shorten(low);
    } finally {
      painter.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final visible = _fit(context, constraints.maxWidth);
      final label = SearchMatch(
        visible,
        style: style,
        query: query,
        textAlign: textAlign,
        fullLabel: name,
      );
      if (visible == name) return label;
      return Tooltip(
        message: name,
        excludeFromSemantics: true,
        // Touch holds on account rows are reserved for reordering.
        triggerMode: TooltipTriggerMode.manual,
        child: label,
      );
    },
  );
}
