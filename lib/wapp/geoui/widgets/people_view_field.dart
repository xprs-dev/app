/* XPRS · GeoUI people list ($type:"people")
 *
 * PeopleViewField — a social-network style people list: segmented sections
 * (e.g. Following | Followers), one row per person with an avatar, title,
 * subtitle, tag chips and a trailing action button (Follow / Following).
 * Completely data-driven: the wapp pushes the content via `ui.people.set`
 * and receives generic field-derived commands back:
 *   <field>_tap     (row tapped;            <field>_id = row id)
 *   <action>        (trailing button or menu entry tapped: the row's own
 *                    `action` string, exactly as the wapp wrote it, so a
 *                    wapp prefixes it itself if it wants: "profile_follow";
 *                    <field>_id = row id)
 * The host knows nothing about what the rows or actions mean.
 */

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../util/media_ref.dart';
import '../../../services/media/media_fetch.dart' show MediaEvent, MediaFetch, MediaState;
import '../../shared_media_fetch.dart' show resolveSharedMedia;
import '../geoui_renderer.dart' show geoUiResolveIcon;
import '../avatar_image.dart' show thingImage;
import '../local_image.dart';
import '../../../profile/station_avatar.dart';
import '../../../services/i18n/core_i18n.dart';
import 'generated_avatar.dart';
import 'media_view.dart' show sharedMediaArchive;

class PeopleViewField extends StatefulWidget {
  final String fieldName;

  /// Sections as pushed by the wapp: [{title, items:[{id, title, subtitle,
  /// detail, time, unread, tags:[..], action, actionLabel, actionStyle}]}].
  final List<Map<String, dynamic>> sections;

  /// Row tapped → host forwards `<field>_tap` with `<field>_id`.
  final void Function(String id) onTap;

  /// Trailing button tapped → host forwards `<field>_<action>` with
  /// `<field>_id`.
  final void Function(String action, String id) onAction;

  /// Message shown when the active section has no rows.
  final String? emptyText;

  /// Optional heading above [emptyText] (`empty_title`). With it, the empty
  /// state reads as a page that explains the screen rather than a caption.
  final String? emptyTitle;

  /// Optional SVG drawing above the heading (`empty_art`): a path inside the
  /// wapp, read through [loadAsset] once, never per build.
  final String? emptyArt;
  final Future<String?> Function(String path)? loadAsset;

  /// Every section on one scrolling list under its own heading, instead of
  /// one section at a time behind filter chips (`"layout": "headers"` on the
  /// field). For a list whose sections are kinds of one thing a person wants
  /// to see together -- a board on the cable and a station on the WiFi --
  /// where hiding all but one behind a chip hides the answer.
  final bool headers;

  /// `"inline": true`: the rows are part of the page around them, drawn in
  /// full under their titles, with no scroll of their own. A screen of
  /// figures and settings scrolls as one; a list capped at a fixed height
  /// inside it hid its last row (Devices' Check-in, 2026-12-10).
  final bool inline;

  /// Rows that can be picked several at a time (a mailbox clearing its
  /// spam): a long press, or a tap on a row picture, calls [onSelect]; while
  /// [selected] holds anything, a tap picks too instead of opening. Null: no
  /// picking.
  final void Function(String id)? onSelect;

  /// The rows picked now (ids), drawn with a check in place of the picture.
  final Set<String> selected;

  const PeopleViewField({
    super.key,
    required this.fieldName,
    required this.sections,
    required this.onTap,
    required this.onAction,
    this.emptyText,
    this.emptyTitle,
    this.emptyArt,
    this.loadAsset,
    this.headers = false,
    this.inline = false,
    this.onSelect,
    this.selected = const {},
  });

  @override
  State<PeopleViewField> createState() => _PeopleViewFieldState();
}

class _PeopleViewFieldState extends State<PeopleViewField> {
  int _section = 0;

  /// The user tapped this filter themselves, so leave it alone even when it
  /// is empty — "Rooms: none" is an answer somebody asked for. Cleared the
  /// moment the content changes underneath them (a new search query), because
  /// then the empty filter is no longer an answer, just a stale choice.
  bool _pinned = false;

  int _count(int i) => ((widget.sections[i]['items'] as List?) ?? const []).length;

  /// Fingerprint of what is on offer. Only the shape matters — which filters
  /// exist and how many rows each holds — because that is exactly what makes
  /// a previous choice stale.
  String _shape(List<Map<String, dynamic>> s) => [
        for (final x in s)
          '${x['title']}:${((x['items'] as List?) ?? const []).length}',
      ].join('|');

  /// The empty-state drawing, read once per path.
  String? _artSvg;
  String? _artPath;

  void _loadArt() {
    final path = widget.emptyArt;
    final load = widget.loadAsset;
    if (path == _artPath) return;
    _artPath = path;
    _artSvg = null;
    if (path == null || path.isEmpty || load == null) return;
    load(path).then((svg) {
      if (!mounted || _artPath != path) return;
      setState(() => _artSvg = svg);
    }, onError: (_) {});
  }

  @override
  void initState() {
    super.initState();
    _loadArt();
  }

  @override
  void didUpdateWidget(covariant PeopleViewField old) {
    super.didUpdateWidget(old);
    if (_shape(old.sections) != _shape(widget.sections)) _pinned = false;
    _loadArt();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sections = widget.sections;
    if (widget.headers || widget.inline) return _stacked(cs, sections);
    if (_section >= sections.length) _section = 0;
    // Never open on an empty filter while another one has results. Searching
    // for something that exists and being shown "nothing here" — because the
    // first filter happened to be the empty one — reads as "not found", and
    // the answer was one tap away the whole time.
    if (!_pinned && sections.isNotEmpty && _count(_section) == 0) {
      for (var i = 0; i < sections.length; i++) {
        if (_count(i) > 0) {
          _section = i;
          break;
        }
      }
    }
    final items = sections.isEmpty
        ? const <Map<String, dynamic>>[]
        : ((sections[_section]['items'] as List?) ?? const [])
              .whereType<Map>()
              .map((m) => m.cast<String, dynamic>())
              .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Filter chips, not tabs. Tabs divided the width equally and made
        // every label as wide as the widest one could be: three of them turned
        // "Channels and conversations (3)" into two wrapped lines and a strip
        // three times taller than the rows it filters. A chip is as wide as
        // its word, the strip scrolls when the words do not fit, and a filter
        // with nothing behind it is dimmed rather than shouting "(0)".
        if (sections.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: [
                for (var i = 0; i < sections.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  _sectionChip(cs, sections[i], i),
                ],
              ],
            ),
          ),
        if (sections.length > 1) const Divider(height: 1),
        Expanded(
          child: items.isEmpty
              ? _empty(cs)
              : ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    indent: 72,
                    color: cs.outlineVariant.withAlpha(50),
                  ),
                  itemBuilder: (context, i) => _row(cs, items[i]),
                ),
        ),
      ],
    );
  }

  /// Sections folded or opened here since the wapp last said, by title: the
  /// header answers the tap at once, the wapp hears `<field>_fold` and keeps
  /// the choice (it says `collapsed` again on its next push).
  final Map<String, bool> _folded = {};

  bool _isFolded(Map<String, dynamic> s, String title) {
    final said = s['collapsed'] == true;
    final here = _folded[title];
    if (here != null && here == said) _folded.remove(title);
    return here ?? said;
  }

  /// The `headers` layout: one list, each non-empty section under its title.
  /// A section that says `collapsed` (true or false) folds: its header is a
  /// row with the count and a chevron, and a tap opens or closes it.
  Widget _stacked(ColorScheme cs, List<Map<String, dynamic>> sections) {
    // How to build each row, not the rows: the list builds only those on
    // screen (performance.md 8.36), however many the wapp pushed.
    final rows = <Widget Function()>[];
    for (final s in sections) {
      final items = ((s['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((m) => m.cast<String, dynamic>())
          .toList();
      if (items.isEmpty) continue;
      final title = (s['title'] ?? '').toString();
      final foldable = title.isNotEmpty && s.containsKey('collapsed');
      final folded = foldable && _isFolded(s, title);
      final label = Theme.of(context).textTheme.labelSmall?.copyWith(
            color: cs.primary,
            letterSpacing: 1.1,
            fontWeight: FontWeight.w700,
          );
      if (foldable) {
        final n = items.where((m) => m['note'] != true).length;
        final top = rows.isEmpty ? 4.0 : 10.0;
        rows.add(() => Padding(
          padding: EdgeInsets.only(top: top),
          child: InkWell(
            onTap: () {
              setState(() => _folded[title] = !folded);
              widget.onAction('${widget.fieldName}_fold', title);
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
              child: Row(
                children: [
                  Expanded(child: Text(title.toUpperCase(), style: label)),
                  if (n > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: cs.primary.withAlpha(28),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text('$n', style: label),
                    ),
                  const SizedBox(width: 4),
                  Icon(folded ? Icons.expand_more : Icons.expand_less,
                      size: 22, color: cs.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ));
        if (folded) {
          rows.add(() => Divider(height: 1, color: cs.outlineVariant.withAlpha(50)));
          continue;
        }
      } else if (title.isNotEmpty) {
        final top = rows.isEmpty ? 12.0 : 22.0;
        rows.add(() => Padding(
          padding: EdgeInsets.fromLTRB(16, top, 16, 4),
          child: Text(title.toUpperCase(), style: label),
        ));
      }
      for (var i = 0; i < items.length; i++) {
        if (i > 0) {
          rows.add(() => Divider(
              height: 1, indent: 72, color: cs.outlineVariant.withAlpha(50)));
        }
        final item = items[i];
        rows.add(() => _row(cs, item));
      }
    }
    if (rows.isEmpty) return widget.inline ? const SizedBox.shrink() : _empty(cs);
    if (widget.inline) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (final r in rows) r()]);
    }
    return ListView.builder(
        itemCount: rows.length, itemBuilder: (_, i) => rows[i]());
  }

  Widget _sectionChip(ColorScheme cs, Map<String, dynamic> s, int idx) {
    final sel = _section == idx;
    final title = (s['title'] ?? '').toString();
    // A row the wapp marks `"note": true` (an empty state written as a row,
    // "No station in reach") keeps its section open but is not counted.
    final count = ((s['items'] as List?) ?? const [])
        .where((m) => !(m is Map && m['note'] == true))
        .length;
    final iconName = (s['icon'] ?? '').toString();
    final icon = iconName.isEmpty ? null : geoUiResolveIcon(iconName);
    // A filter with nothing behind it stays tappable — "show me the rooms" is
    // a fair question even when the answer is none — but it recedes, so the
    // eye lands on the ones that have something.
    final fg = sel
        ? cs.onPrimaryContainer
        : (count == 0 ? cs.onSurfaceVariant.withAlpha(110) : cs.onSurfaceVariant);

    final chip = Container(
      padding: EdgeInsets.symmetric(horizontal: icon != null ? 12 : 14, vertical: 7),
      decoration: BoxDecoration(
        color: sel ? cs.primaryContainer : cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: sel ? cs.primary.withAlpha(120) : cs.outlineVariant.withAlpha(70),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // A section may name an ICON instead of a word — then the icon IS
          // the label. Either way the count rides alongside it, and only when
          // there is one: "People 0" is three characters of nothing, and the
          // dimmed chip has already said it.
          if (icon != null)
            Icon(icon, size: 17, color: fg)
          else
            Text(
              title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                color: fg,
              ),
            ),
          if (count > 0) ...[
            const SizedBox(width: 6),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: sel ? cs.onPrimaryContainer : cs.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => setState(() {
        _section = idx;
        _pinned = true;
      }),
      // The word survives as the tooltip when the chip is an icon, so nothing
      // is lost for anyone who wants it.
      child: icon != null ? Tooltip(message: title, child: chip) : chip,
    );
  }

  Widget _empty(ColorScheme cs) {
    final title = widget.emptyTitle;
    if ((title?.isNotEmpty ?? false) || _artSvg != null) {
      return _emptyPage(cs, title);
    }
    return Center(
      child: Text(
        (widget.emptyText?.isNotEmpty ?? false)
            ? widget.emptyText!
            : tr('geoui.people.empty'),
        textAlign: TextAlign.center,
        style: TextStyle(color: cs.onSurfaceVariant),
      ),
    );
  }

  /// The explained empty state: a drawing, a heading and readable body text,
  /// for a screen whose first visit is also its emptiest.
  Widget _emptyPage(ColorScheme cs, String? title) {
    final text = Theme.of(context).textTheme;
    final body = widget.emptyText ?? '';
    final art = _artSvg;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: box.hasBoundedHeight && box.maxHeight > 56
                ? box.maxHeight - 56
                : 0,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (art != null)
                    Center(
                      child: SvgPicture.string(
                        art,
                        height: 170,
                        fit: BoxFit.contain,
                      ),
                    ),
                  if (art != null) const SizedBox(height: 24),
                  if (title?.isNotEmpty ?? false)
                    Text(
                      title!,
                      style: text.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                  if (body.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      body,
                      style: text.bodyLarge?.copyWith(
                        height: 1.45,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _tints = <String, Color>{
    'red': Color(0xFFE5534B),
    'orange': Color(0xFFF0883E),
    'amber': Color(0xFFD4A72C),
    'green': Color(0xFF57AB5A),
    'teal': Color(0xFF39C5CF),
    'blue': Color(0xFF539BF5),
    'purple': Color(0xFFB083F0),
    'pink': Color(0xFFE275AD),
    'grey': Color(0xFF909DAB),
  };

  Widget _row(ColorScheme cs, Map<String, dynamic> it) {
    final id = (it['id'] ?? '').toString();
    final title = (it['title'] ?? id).toString();
    final subtitle = (it['subtitle'] ?? '').toString();
    final tags = ((it['tags'] as List?) ?? const [])
        .map((t) => t.toString())
        .where((t) => t.isNotEmpty)
        .toList();
    final action = (it['action'] ?? '').toString();
    final actionLabel = (it['actionLabel'] ?? '').toString();
    final avatar = (it['avatar'] ?? '').toString();
    // `call`: the station the row is ABOUT when its id is not one (a packet,
    // a message). Without it a list of packets wore one identicon per packet
    // id, so the same sender looked like a different person on every row.
    final call = (it['call'] ?? '').toString();
    // `picture`: a photo of the THING the row is (a board, a product), drawn
    // as a wide thumbnail instead of a 44 px circle, because a person picking
    // hardware out of a list confirms it by the picture and cannot from a
    // sigil. Decoded bounded, like every network image here.
    final picture = (it['picture'] ?? '').toString();
    // "filled" reads as the suggestion (Follow), "outlined" as the current
    // state (Following) — matching the familiar social-app pattern.
    final filled = (it['actionStyle'] ?? 'outlined').toString() == 'filled';
    // Optional per-row overflow ("...") menu: [{label, value}]. Selecting an
    // entry fires onAction(value, id) — same path as the trailing button.
    final menu = ((it['menu'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .where((m) => (m['value'] ?? '').toString().isNotEmpty)
        .toList();
    // Optional row of small trailing icon buttons: [{icon, action, tip}].
    // Each fires onAction(action, id) — for compact per-row controls like an
    // edit pencil and a remove (−) button.
    final buttons = ((it['buttons'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .where((m) => (m['action'] ?? '').toString().isNotEmpty)
        .toList();

    // A row can name an ICON instead of taking a generated avatar. The avatar is
    // right when the row is a person (it makes strangers distinguishable at a
    // glance); it is nonsense when the row is a folder or a file, where a random
    // coloured sigil says nothing and the type says everything.
    final iconName = (it['icon'] ?? '').toString();
    // `dim: true` — the row is real but no longer current (e.g. a device last
    // heard an hour ago). Greyed rather than hidden: "who was here" is the
    // question a presence list answers second, right after "who is here now".
    final dim = it['dim'] == true;
    // `tint`: the icon sits in a rounded tile of that colour, as a file
    // manager draws kinds of file (a folder, a film, a picture) so a list
    // reads at a glance. `chevron`: the row opens a level (a folder).
    final tint = _tints[(it['tint'] ?? '').toString()];
    final chevron = it['chevron'] == true;
    // `switch: true|false`: the row is a setting that is on or off, drawn as the
    // switch it is; a tap anywhere on it reports the row. `chosen: true|false`:
    // the row is one of several of which exactly one holds, with the round mark
    // of such a choice. Neither shows its state by an icon or a label of its own.
    final onOff = it['switch'] is bool ? it['switch'] as bool : null;
    final chosen = it['chosen'] is bool ? it['chosen'] as bool : null;
    final setting = onOff != null || chosen != null;
    // `progress`: work in hand on the thing the row is (0 to 1), a bar under
    // its text; the subtitle says what the work is. Below 0: work whose size
    // is not known yet (a folder still being looked at), a moving bar.
    final progress = (it['progress'] as num?)?.toDouble();
    // A list of things that are read or not, as a mail inbox draws them:
    // `time` sits at the end of the title line, `detail` is a second line
    // under the subtitle (a mail's first words under its subject), and
    // `unread` (present only on such lists) makes an unread row bold with a
    // dot, a read one plain.
    final time = (it['time'] ?? '').toString();
    final detail = (it['detail'] ?? '').toString();
    final unread = it['unread'] is bool ? it['unread'] as bool : null;
    // A mail list (rows that say read or not) reads like a mail app's: the
    // sender semibold while unread and regular once read, the subject a
    // step lighter, the first words regular and grey.
    final mail = unread != null;
    final titleWeight = mail
        ? (unread ? FontWeight.w600 : FontWeight.w400)
        : FontWeight.w700;

    final pick = widget.onSelect;
    final picking = pick != null && widget.selected.isNotEmpty;
    final picked = picking && widget.selected.contains(id);
    return Opacity(
      opacity: dim ? 0.45 : 1,
      child: InkWell(
        onTap: () => picking ? pick(id) : widget.onTap(id),
        onLongPress: pick == null ? null : () => pick(id),
        child: Ink(
          color: picked ? cs.secondaryContainer.withAlpha(150) : null,
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: mail ? 12 : 10),
          child: Row(
            // A row of one line (a folder) sits in the middle of its icon.
            crossAxisAlignment:
                subtitle.isEmpty && detail.isEmpty && progress == null
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
            children: [
              if (pick != null)
                // The picture is where a row is picked, as in a mail app:
                // a tap on it picks, and a picked row shows a check there.
                GestureDetector(
                  onTap: () => pick(id),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 150),
                    child: picked
                        ? CircleAvatar(
                            key: const ValueKey('picked'),
                            radius: 22,
                            backgroundColor: cs.primary,
                            child: Icon(Icons.check, color: cs.onPrimary),
                          )
                        : KeyedSubtree(
                            key: const ValueKey('picture'),
                            child: _stationOr(call.isNotEmpty ? call : id, null),
                          ),
                  ),
                )
              else if (chosen != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Icon(
                    chosen ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 24,
                    color: chosen ? cs.primary : cs.onSurfaceVariant,
                    semanticLabel: chosen ? tr('common.on') : tr('common.off'),
                  ),
                )
              else if (onOff != null && iconName.isEmpty)
                const SizedBox.shrink()
              else if (picture.startsWith('/') && localImage(picture) != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image(
                    image: localImage(picture)!,
                    width: 104,
                    height: 78,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => SizedBox(
                      width: 104,
                      height: 78,
                      child: Icon(Icons.image_outlined, size: 36, color: cs.onSurfaceVariant),
                    ),
                  ),
                )
              else if (picture.startsWith('http'))
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image(
                    image: thingImage(picture, width: 320)!,
                    width: 104,
                    height: 78,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => SizedBox(
                      width: 104,
                      height: 78,
                      child: Icon(Icons.developer_board,
                          size: 36, color: cs.onSurfaceVariant),
                    ),
                  ),
                )
              else if (avatar.startsWith('file:'))
                // A content-addressed media token (e.g. a torrent's favicon-style
                // icon): render from the local archive, fetching if we do not hold
                // it yet. Falls back to the generated avatar until it lands.
                _TokenAvatar(token: avatar, seed: id, size: 44)
              else if (avatar.isNotEmpty)
                ClipOval(
                  child: Image.network(
                    avatar,
                    width: 44,
                    height: 44,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        GeneratedAvatar(seed: id, size: 44),
                  ),
                )
              else
                // A row that names one station shows the picture it announced
                // (XPRS.md 6.3.2); until then, or for anything else, the icon
                // or the identicon it always had.
                _stationOr(
                  call.isNotEmpty ? call : id,
                  iconName.isEmpty
                      ? null
                      : tint != null
                      ? Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: tint.withAlpha(46),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(geoUiResolveIcon(iconName),
                              size: 24, color: tint),
                        )
                      : SizedBox(
                          width: 44,
                          height: 44,
                          child: Icon(
                            geoUiResolveIcon(iconName),
                            size: 30,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                ),
              SizedBox(width: onOff != null && iconName.isEmpty ? 0 : 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (unread == true)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: cs.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: titleWeight,
                              fontSize: mail ? 15.5 : 15,
                              letterSpacing: mail ? -0.1 : null,
                              color: mail ? cs.onSurface : null,
                            ),
                          ),
                        ),
                        if (time.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Text(
                              time,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: unread == true
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                                color: unread == true
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          subtitle,
                          maxLines: setting ? 3 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: unread == null
                              ? TextStyle(
                                  color: cs.onSurfaceVariant,
                                  fontSize: 12.5,
                                )
                              : TextStyle(
                                  color: unread
                                      ? cs.onSurface
                                      : cs.onSurface.withAlpha(210),
                                  fontSize: 14,
                                  height: 1.35,
                                  fontWeight: unread
                                      ? FontWeight.w500
                                      : FontWeight.normal,
                                ),
                        ),
                      ),
                    if (detail.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: cs.onSurfaceVariant,
                            fontSize: mail ? 13.5 : 12.5,
                            height: mail ? 1.35 : null,
                          ),
                        ),
                      ),
                    if (progress != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, right: 4),
                        child: LinearProgressIndicator(
                          value: progress < 0 ? null : progress.clamp(0.0, 1.0),
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    if (tags.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Wrap(
                          spacing: 5,
                          runSpacing: 5,
                          children: [
                            for (final t in tags)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primaryContainer.withAlpha(110),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  t,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onPrimaryContainer,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (onOff != null)
                Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: Switch(value: onOff, onChanged: (_) => widget.onTap(id)),
                ),
              if (action.isNotEmpty && actionLabel.isNotEmpty) ...[
                const SizedBox(width: 8),
                filled
                    ? FilledButton(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                        ),
                        onPressed: () => widget.onAction(action, id),
                        child: Text(actionLabel),
                      )
                    : OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                        ),
                        onPressed: () => widget.onAction(action, id),
                        child: Text(actionLabel),
                      ),
              ],
              for (final b in buttons)
                IconButton(
                  icon: Icon(_rowIcon((b['icon'] ?? '').toString()), size: 20),
                  tooltip: (b['tip'] ?? '').toString(),
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      widget.onAction((b['action']).toString(), id),
                ),
              if (chevron)
                Padding(
                  padding: const EdgeInsets.only(left: 4, top: 10),
                  child: Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
                ),
              if (menu.isNotEmpty)
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert),
                  tooltip: tr('common.more'),
                  onSelected: (v) => widget.onAction(v, id),
                  itemBuilder: (_) => [
                    for (final m in menu)
                      PopupMenuItem<String>(
                        value: (m['value'] ?? '').toString(),
                        child: Text(
                          (m['label'] ?? m['value'] ?? '').toString(),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _rowIcon(String name) {
    switch (name) {
      case 'edit':
        return Icons.edit_outlined;
      case 'delete':
      case 'remove':
        return Icons.remove_circle_outline;
      case 'add':
        return Icons.add_circle_outline;
      case 'star':
      case 'default':
        return Icons.star_outline;
      case 'lock':
      case 'access':
        return Icons.lock_outline;
      case 'settings':
        return Icons.settings_outlined;
      case 'mail':
      case 'message':
        return Icons.mail_outline;
      default:
        // Any other name the screens know (check, close, ...): a row's
        // Accept and Refuse were both drawn as "..." before.
        return geoUiResolveIcon(name);
    }
  }
}

/// A circular avatar rendered from a content-addressed media token (`file:<sha>.
/// <ext>`) — a torrent's favicon-style icon. Reads the bytes from the local
/// archive, kicks off a fetch when we do not hold them yet, and shows the
/// generated avatar until they land (so the row is never blank).
/// The callsign a row id names, if it names one station: a bare callsign or
/// a wapp's `go:`/`arc:` link to one. Rooms (`#...`) and anything else, null.
final RegExp _callsignShape = RegExp(r'^[A-Z0-9]{3,15}$');
///
/// [icon] null means the identicon, seeded by the CALLSIGN for a station (as
/// every other screen seeds it: `go:X1MEZA` drew a different face from the
/// chat list's X1MEZA) and by the id for anything else.
Widget _stationOr(String id, Widget? icon) {
  // As given, not upper-cased: a callsign is upper case on the wire, and a
  // packet id ("d92aa7") upper-cased looked like one, so every packet row
  // asked the core for a stranger's picture and spent the fetch budget
  // (performance.md 8.17) on stations that do not exist.
  var c = id.trim();
  final colon = c.indexOf(':');
  if (colon > 0 && colon < 4) c = c.substring(colon + 1);
  if (!_callsignShape.hasMatch(c)) {
    return icon ?? GeneratedAvatar(seed: id, size: 44);
  }
  return StationAvatar(callsign: c, size: 44, fallback: icon);
}

class _TokenAvatar extends StatefulWidget {
  final String token;
  final String seed;
  final double size;
  const _TokenAvatar({required this.token, required this.seed, this.size = 44});

  @override
  State<_TokenAvatar> createState() => _TokenAvatarState();
}

class _TokenAvatarState extends State<_TokenAvatar> {
  Uint8List? _bytes;
  StreamSubscription<MediaEvent>? _arrival;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _TokenAvatar old) {
    super.didUpdateWidget(old);
    if (old.token != widget.token) {
      _bytes = null;
      _arrival?.cancel();
      _arrival = null;
      _load();
    }
  }

  @override
  void dispose() {
    _arrival?.cancel();
    super.dispose();
  }

  void _load() {
    final ref = MediaRef.parse(widget.token);
    if (ref == null) return;
    final a = sharedMediaArchive();
    if (a == null) return;
    final b = a.get(ref.sha256);
    if (b != null && b.isNotEmpty) {
      setState(() => _bytes = b);
      return;
    }
    // Not held yet — pull it (icons are tiny) and show it when it lands, by
    // whichever lane: every one ends in the archive, which tells MediaFetch.
    _arrival = MediaFetch.instance.events
        .where((e) => e.sha == ref.sha256 && e.state == MediaState.ready)
        .listen((_) {
      final bb = sharedMediaArchive()?.get(ref.sha256);
      if (!mounted || bb == null || bb.isEmpty) return;
      _arrival?.cancel();
      _arrival = null;
      setState(() => _bytes = bb);
    });
    // ignore: discarded_futures
    resolveSharedMedia(ref.sha256, ref.ext);
  }

  @override
  Widget build(BuildContext context) {
    if (_bytes == null) {
      return GeneratedAvatar(seed: widget.seed, size: widget.size);
    }
    return ClipOval(
      child: Image.memory(
        _bytes!,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        // An avatar is drawn at `size`; 3x covers the densest phone screen.
        cacheWidth: (widget.size * 3).toInt(),
        errorBuilder: (_, __, ___) =>
            GeneratedAvatar(seed: widget.seed, size: widget.size),
      ),
    );
  }
}
