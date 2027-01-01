import 'package:nocterm/nocterm.dart';

import '../core/widgets.dart' show WidgetPlace;
import 'format.dart';
import 'glow_rule.dart' show Work;
import 'line.dart';
import 'room.dart';
import 'status.dart';
import 'theme.dart';

/// The parts of the screen that have items. An item stays in its part.
enum ItemPart {
  info('Info'),
  status('Status'),

  /// The rule above the input. Only [actionItem] is there.
  rule('Above the input');

  const ItemPart(this.title);

  /// The heading in `/widgets`.
  final String title;
}

/// The id of the text in the rule above the input.
const actionItem = 'den/action';

/// One fact around the conversation: of den itself, a widget of an extension, or a status item. `/widgets` orders
/// and hides them, for the sidebar and for the line of a narrow screen.
class ScreenItem {
  const ScreenItem(
    this.id,
    this.title, {
    required this.detail,
    this.short = const [],
    this.widget,
    this.picture,
    this.share,
    this.empty = false,
    this.urgent = false,
  });

  /// `den/<name>`, the `<extension>/<id>` of a widget, or `status:<id>`.
  final String id;

  /// The name in `/widgets`, and what it says about the item.
  final String title, detail;

  /// The text for the line of a narrow screen; empty when it has no place there.
  final List<LinePart> short;

  /// The block in the sidebar, as `den.ui.widget` gives it; null shows [detail] in the style of [short].
  final Map<String, Object?>? widget;

  /// Shows in the sidebar in place of [widget], and nowhere else.
  final Component? picture;

  /// How full the bar in [short] is, its second part; null without a bar.
  final double? share;

  /// Whether it has nothing to show now. `/widgets` still lists it.
  final bool empty;

  /// Whether it tells of a problem: then it goes before the others when the line has no room for all.
  final bool urgent;

  static const _status = 'status:';

  static ItemPart partOf(String id) => id == actionItem
      ? ItemPart.rule
      : id.startsWith(_status)
      ? ItemPart.status
      : ItemPart.info;

  /// [id] as a name, for an item that is not there now.
  static String nameOf(String id) => id.startsWith(_status) ? _capital(id.substring(_status.length)) : id;
}

/// [id] as a title, as those of the widgets: `hindsight` is `Hindsight`.
String _capital(String id) => id.isEmpty ? id : id[0].toUpperCase() + id.substring(1);

/// All items, in the order of a user who never changed it. [home] shows as `~`; null shows full paths.
List<ScreenItem> screenItems({
  required Map<String, Object?> session,
  required Map<String, Object?>? meter,
  required Map<String, Map<String, Object?>> widgets,
  required StatusItems status,
  required String? home,
  required Palette palette,
  required Work work,
  required bool icons,
}) {
  // Icons of a nerd font, all in its oldest part.
  String icon(String sign, String text) => icons ? '$sign $text' : text;
  List<LinePart> short(String text, [Object? color]) => [
    (cutText(text, 40), TextStyle(color: palette.colorOf(color) ?? palette.dim)),
  ];
  final cwd = '${session['cwd']}';
  final folder = cwd.split(RegExp(r'[/\\]')).last;
  final (branch, provider, level) = (session['branch'], session['provider'], session['level']);
  final model = '${session['model'] ?? provider ?? 'no model'}';
  final levels = (session['levels'] as List?) ?? const [];
  final at = levels.indexOf(level);
  // The thinking level as signs: `▰▰▰▱▱`.
  final gauge = at < 0 ? null : '▰' * at + '▱' * (levels.length - 1 - at);
  return [
    ScreenItem(
      'den/room',
      'Room',
      detail: 'a picture, in the sidebar of a high screen',
      picture: Room(work: work),
    ),
    ScreenItem(
      'den/session',
      'Session',
      detail: 'folder, branch and name',
      short: short([icon('\uf07b', folder), if (branch != null) icon('\ue0a0', '$branch')].join(' · ')),
      widget: {
        'title': '${session['name'] ?? 'new session'}',
        'rows': [
          {'label': tilde(cwd, home), 'cut': 'start'},
          if (branch != null) {'label': 'on $branch'},
        ],
      },
    ),
    ScreenItem(
      'den/model',
      'Model',
      detail: 'model and thinking level',
      short: short(icon('\uf2db', [model, ?level].join(' • '))),
      widget: {
        'title': model,
        if (level != null) 'count': [?gauge, level].join(' '),
        'rows': [
          if (session['model'] != null) {'label': '$provider'},
        ],
      },
    ),
    _contextItem(meter, palette, icons ? '\uf0e4' : 'ctx'),
    for (final MapEntry(key: id, value: widget) in widgets.entries)
      ScreenItem(
        id,
        '${widget['title']}',
        detail: id.split('/').first,
        short: short('${widget['summary'] ?? [widget['title'], ?widget['count']].join(' ')}', widget['color']),
        widget: widget,
        empty: (widget['rows'] as List).isEmpty,
      ),
    for (final item in status.items)
      ScreenItem(
        '${ScreenItem._status}${item.id}',
        _capital(item.id.replaceFirst('den/', '')),
        detail: item.text,
        short: short(item.text, item.color),
        urgent: item.color == 'bad',
      ),
    const ScreenItem(actionItem, 'Current action', detail: 'a word and the time'),
  ];
}

/// How full the context is: orange from 50%, red from 70%. Empty with no limit.
ScreenItem _contextItem(Map<String, Object?>? meter, Palette palette, String name) {
  const id = 'den/context';
  const title = 'Context';
  const detail = 'how full the context is';
  final (used, limit) = (meter?['used'], meter?['limit']);
  if (used is! num || limit is! num || limit <= 0) return const ScreenItem(id, title, detail: detail, empty: true);
  final share = (used / limit).clamp(0, 1).toDouble();
  final color = share >= 0.7
      ? 'bad'
      : share >= 0.5
      ? 'warning'
      : 'info';
  final percent = '${(used / limit * 100).round()}%';
  return ScreenItem(
    id,
    title,
    detail: detail,
    share: share,
    short: [
      ('$name ', TextStyle(color: palette.dim)),
      (meterBar(share), TextStyle(color: palette.colorOf(color), backgroundColor: palette.toolBackground)),
      (' $percent', TextStyle(color: palette.colorOf(color))),
    ],
    widget: {
      'title': title,
      'count': percent,
      'color': color,
      'rows': [
        {
          'bar': share,
          'color': color,
          'values': [
            {'text': '${formatTokens(used.toInt())} of ${formatTokens(limit.toInt())}'},
          ],
        },
      ],
    },
  );
}

/// The context for a line: `█▌      `.
String meterBar(double share) {
  const cells = 8;
  final eighths = (share * cells * 8).round();
  final bar = '█' * (eighths ~/ 8) + const ['', '▏', '▎', '▍', '▌', '▋', '▊', '▉'][eighths % 8];
  return bar.padRight(cells);
}

/// A place for each of [items] and for each item in [saved], the info before the statuses. An item of den that the
/// user never placed comes first, and any other one last.
List<WidgetPlace> placesOf(List<ScreenItem> items, List<WidgetPlace> saved) {
  final known = {for (final place in saved) place.id};
  final (own, others) = (<WidgetPlace>[], <WidgetPlace>[]);
  for (final item in items) {
    if (!known.contains(item.id)) (item.id.startsWith('den/') ? own : others).add((id: item.id, visible: true));
  }
  final all = [...own, ...saved, ...others];
  return [
    for (final part in ItemPart.values)
      for (final place in all)
        if (ScreenItem.partOf(place.id) == part) place,
  ];
}

/// The items that show, in the order of [saved]. A widget that shows takes the place of the item with the same data,
/// which its `replaces` names; `meter` is the context.
List<ScreenItem> shownItems(List<ScreenItem> items, List<WidgetPlace> saved) {
  final byId = {for (final item in items) item.id: item};
  final visible = [
    for (final place in placesOf(items, saved))
      if (byId[place.id] case final item? when place.visible && !item.empty) item,
  ];
  final replaced = {
    for (final item in visible)
      if (item.widget?['replaces'] case final id?) id == 'meter' ? 'den/context' : '${ScreenItem._status}$id',
  };
  return [
    for (final item in visible)
      if (!replaced.contains(item.id)) item,
  ];
}
