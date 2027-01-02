/// GeoUI Flutter renderer — turns AST blocks into Material 3 widgets.

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:qr_flutter/qr_flutter.dart';

import '../i18n_context.dart';
import '../../services/i18n/core_i18n.dart';
import '../../services/i18n/format.dart';
import 'geoui_ast.dart';
import '../wapp_open.dart' show openNotificationTarget;
import '../../editor/code_editor_field.dart';
import 'widgets/media_shelf_field.dart';
import 'widgets/route_field.dart';
import 'widgets/place_map_field.dart';
import 'widgets/icon_field.dart';
import 'widgets/media_view.dart' show MediaThumbnail, GalleryMediaTile;
import '../../util/media_ref.dart' show MediaRef;
import 'widgets/letter_field.dart';
import 'widgets/log_view_field.dart';
import 'widgets/scene_field.dart';
import 'widgets/station_choice_field.dart';
import 'widgets/station_scene_field.dart';
import 'widgets/terminal_field.dart';
import '../station_screen.dart';
import 'widgets/stats_grid_field.dart';
import 'widgets/popularity_chart_field.dart';
import 'widgets/chat_view_field.dart';
import 'widgets/people_view_field.dart';
import 'widgets/details_field.dart';
import 'widgets/markdown_editor_field.dart';

/// Bindings interface for reading/writing field values.
abstract class GeoUiBindings {
  dynamic getValue(String fieldName);
  void setValue(String fieldName, dynamic value);
}

/// Action callback: fired when an action block is triggered.
typedef GeoUiActionCallback = void Function(String actionName);

/// Renders a GeoUI screen block as a Flutter widget.
class GeoUiScreenRenderer extends StatefulWidget {
  final GeoUiBlock screen;
  final GeoUiBindings bindings;
  final GeoUiActionCallback? onAction;

  /// Per-wapp translation context. Every string attribute (label,
  /// tip, hint, default, option label, action label, confirm label,
  /// the text of `label` blocks …) is piped through
  /// [I18nContext.resolve] so authors can use `@key` sentinels in
  /// their .ui.json and ship `lang/<locale>.json` sidecars. When
  /// null (legacy or test callers), an empty context is used and
  /// everything passes through as-is.
  final I18nContext? i18n;

  /// Resolves a `$type:"image"` field's value (a media token / data: URI /
  /// path) to an [ImageProvider] for display. Null → images show a placeholder.
  /// Supplied by the host (wapp_page) which owns the MediaArchive.
  final ImageProvider? Function(String value)? resolveImage;

  /// A picture of the wapp by its path (an SVG), for the pages of a scene.
  final Future<String?> Function(String path)? loadAsset;

  /// Asks the person for a picture and keeps it in the media archive; its
  /// `file:<ref>` token, or null. A `$type:"markdown"` field's Picture button.
  final Future<String?> Function()? pickImage;

  const GeoUiScreenRenderer({
    super.key,
    required this.screen,
    required this.bindings,
    this.onAction,
    this.i18n,
    this.resolveImage,
    this.loadAsset,
    this.pickImage,
  });

  @override
  State<GeoUiScreenRenderer> createState() => _GeoUiScreenRendererState();
}

class _GeoUiScreenRendererState extends State<GeoUiScreenRenderer> {
  /// Cached controllers keyed by field name. Prevents the cursor-reset
  /// bug caused by creating a new TextEditingController on every build.
  final Map<String, TextEditingController> _controllers = {};

  TextEditingController _controllerFor(String fieldName, String text) {
    final existing = _controllers[fieldName];
    if (existing != null) {
      // Only update if the text changed externally (e.g. project load),
      // not from the user typing (which already updated the controller).
      if (existing.text != text) {
        existing.text = text;
      }
      return existing;
    }
    final ctrl = TextEditingController(text: text);
    _controllers[fieldName] = ctrl;
    return ctrl;
  }

  @override
  void dispose() {
    // A typed value whose save was still waiting goes out now: leaving the
    // screen is not a reason to lose it.
    for (final apply in _applyDue.values) {
      widget.onAction?.call(apply);
    }
    for (final t in _applyTimers.values) {
      t.cancel();
    }
    for (final f in _focusNodes.values) {
      f.dispose();
    }
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Lazy shortcut for [I18nContext.resolve] that also preserves the
  /// "null in → null out" contract of nullable string getters. Every
  /// user-visible string in this renderer goes through here so wapps
  /// can swap `label: "Title"` for `label: "@settings.title"` with
  /// zero code changes on the author side.
  String? _t(String? raw) {
    if (raw == null) return null;
    return widget.i18n?.resolve(raw) ?? raw;
  }

  /// Non-null variant for sites that always have a value (action
  /// labels, options, ...).
  String _tRequired(String raw) => widget.i18n?.resolve(raw) ?? raw;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final children = widget.screen.children;

    // Render children in document order. Runs of adjacent `action`
    // children get collapsed into a single Wrap so many buttons flow
    // naturally (multiple rows on narrow screens, a single row on
    // wide ones) and stay grouped next to the preceding heading.
    // A screen with a `$type:"markdown"` field to write in is a writing
    // screen: the field fills the height, what comes before it sits above,
    // and the actions after it make a bar along the bottom.
    final writeAt = children.indexWhere((c) =>
        c.keyword == 'field' &&
        c.type == 'markdown' &&
        c.getBool('readonly') != true &&
        !_hidden(c.name ?? ''));
    if (writeAt >= 0) return _writingScreen(children, writeAt);
    // A screen that is a text screen and nothing else fills the page, and the
    // page's Scaffold takes the keyboard off it: the line typed on and the
    // text above it are always in sight. Narrow edges, so that a phone has
    // the 40 columns the drawings of the wapps need.
    final only = children.where((c) => !_hidden(c.name ?? '')).toList();
    if (only.length == 1 && only[0].keyword == 'field' && only[0].type == 'terminal') {
      // Pages with pictures go from side to side, and keep their own edges.
      if (only[0].getBool('scenes') == true) return _renderTerminalField(only[0].name ?? '');
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: _renderTerminalField(only[0].name ?? ''),
        ),
      );
    }
    // A page that is played fills the screen the same way (scene_field.dart).
    if (only.length == 1 && only[0].keyword == 'field' && only[0].type == 'scene') {
      return _sceneScreen(only[0].name ?? '');
    }
    final rendered = <Widget>[];
    var picAt = -1;
    var i = 0;
    while (i < children.length) {
      if (children[i].keyword == 'action') {
        final run = <GeoUiBlock>[];
        while (i < children.length && children[i].keyword == 'action') {
          // A wapp hides a button that does not apply right now by setting
          // `<name>__hidden` (ui.field.set), the way `__readonly` disables
          // a field: what a screen offers follows the state it shows.
          if (!_hidden(children[i].name ?? '')) run.add(children[i]);
          i++;
        }
        if (run.isEmpty) continue;
        rendered.add(Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.start,
            children: [for (final a in run) _renderAction(a)],
          ),
        ));
      } else {
        // Where the picture is, for the side-by-side layout below.
        final b = children[i];
        if (picAt < 0 &&
            b.keyword == 'field' &&
            b.type == 'image' &&
            (b.getString('shape') ?? '') == 'wide' &&
            !_hidden(b.name ?? '')) {
          picAt = rendered.length;
        }
        rendered.add(_renderBlock(children[i]));
        i++;
      }
    }

    final screenTip = _t(widget.screen.getString('tip'));
    final tip = (screenTip != null && screenTip.isNotEmpty)
        ? Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              screenTip,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
            ),
          )
        : null;

    return LayoutBuilder(builder: (context, box) {
      // A picture and the words about it, side by side when there is room.
      //
      // A 16:9 picture across a wide window is a band of image with a column
      // of text under it and a lot of nothing either side, so everything the
      // picture is ABOUT starts below the fold. Past this width the picture
      // takes the left and the rest of the screen sits beside it, which is
      // the same screen with the scrolling taken out. Narrow (a phone, a
      // split window) is unchanged: one column, picture first.
      final side = box.maxWidth >= 900 && picAt >= 0;
      if (!side) {
        return SingleChildScrollView(
          // Each screen scrolls by itself: a panel opened from the end of a long
          // page began at its own end, and its first half was never seen.
          key: PageStorageKey<String>('screen:${widget.screen.name}'),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (tip != null) tip,
              ...rendered,
            ],
          ),
        );
      }
      final pic = rendered[picAt];
      final rest = [
        for (var k = 0; k < rendered.length; k++)
          if (k != picAt) rendered[k]
      ];
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The picture stays put; it is the thing being looked at.
            Expanded(flex: 5, child: pic),
            const SizedBox(width: 20),
            Expanded(
              flex: 4,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (tip != null) tip,
                    ...rest,
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  /// `$type:"scene"`: what is tapped goes back as `<field>_tap` with
  /// `<field>_id`, and `<field>_n` from a number picker.
  Widget _sceneScreen(String name) {
    void tapped(String id, String n) {
      widget.bindings.setValue('${name}_id', id);
      widget.bindings.setValue('${name}_n', n);
      widget.onAction?.call('${name}_tap');
    }

    return SceneField(
      value: _jsonValue(name),
      iconFor: _iconFromName,
      loadAsset: widget.loadAsset,
      onTap: (id, n) => tapped(id, n == null ? '' : '$n'),
      onWords: tapped,
    );
  }

  /// The writing screen's text has the caret ([_writingScreen]).
  bool _writingFocused = false;

  Widget _writingScreen(List<GeoUiBlock> children, int at) {
    final cs = Theme.of(context).colorScheme;
    final before = children.sublist(0, at);
    final after = [
      for (final c in children.sublist(at + 1))
        if (!_hidden(c.name ?? '')) c
    ];
    final actions = after.where((c) => c.keyword == 'action').toList();
    final rest = after.where((c) => c.keyword != 'action').toList();
    // With the keyboard up a phone has room for the fields above or for the
    // text, not both. While the text has the caret, the fields above and the
    // notes under it step aside (kept, so nothing typed in them is lost) and
    // come back when the keyboard goes, as in a mail app. While a field above
    // has it, the page scrolls and the text keeps a height of its own instead
    // of being squeezed to nothing under its toolbar.
    // The page's Scaffold takes the keyboard off its height, so what is
    // measured is the height left: too little for the fields and the text.
    return LayoutBuilder(builder: (context, box) {
    final keyboard = box.maxHeight < 560;
    final aside = _writingFocused && keyboard;
    final scroll = keyboard && !_writingFocused && before.isNotEmpty;
    Widget hide(Widget w) =>
        Visibility(visible: !aside, maintainState: true, child: w);
    final editor = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (on) => setState(() => _writingFocused = on),
      child: _renderMarkdownField(children[at], fill: true),
    );
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final b in before)
          hide(_hidden(b.name ?? '')
              ? const SizedBox.shrink()
              : b.getBool('line') == true
              ? Container(
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: cs.outlineVariant)),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _renderBlock(b),
                )
              : Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: _renderBlock(b),
                )),
        Expanded(child: editor),
        for (final b in rest)
          hide(Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: _renderBlock(b),
          )),
        if (actions.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              border: Border(top: BorderSide(color: cs.outlineVariant)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: SafeArea(
              top: false,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 12,
                runSpacing: 8,
                children: [for (final a in actions) _renderAction(a)],
              ),
            ),
          ),
      ],
    );
    // One tree in both cases (a scroll view over a page of a set height),
    // so going from one to the other rebuilds nothing and loses no text.
    return SingleChildScrollView(
      physics: scroll ? null : const NeverScrollableScrollPhysics(),
      child: SizedBox(height: scroll ? 680 : box.maxHeight, child: column),
    );
    });
  }

  /// `$type:"markdown"`: formatted text (XPRS.md 4.11). Written in a WYSIWYG
  /// editor, or read as a page with `"readonly": true`
  /// (markdown_editor_field.dart). `title_field` names the field holding the
  /// title (a headline line above the text), `meta_field` a line under the
  /// title when reading, `limit` the wire bytes the text may take, counted
  /// down (`title_heading`: the title travels as the first `# ` line and is
  /// counted too), `apply` an action sent once typing pauses (a draft).
  Widget _renderMarkdownField(GeoUiBlock field, {bool fill = false}) {
    final name = field.name ?? '';
    final value = widget.bindings.getValue(name)?.toString() ?? '';
    final titleField = field.getString('title_field');
    String read(String? f) =>
        f == null ? '' : (widget.bindings.getValue(f)?.toString() ?? '');
    if (field.getBool('readonly') == true) {
      return MarkdownArticle(
        text: value,
        title: read(titleField),
        meta: read(field.getString('meta_field')),
      );
    }
    final apply = field.getString('apply');
    void changed() {
      if (apply != null && apply.isNotEmpty) _applyLater(name, apply);
    }
    return MarkdownEditorField(
      value: value,
      onChanged: (v) {
        widget.bindings.setValue(name, v);
        changed();
      },
      title: titleField == null ? null : read(titleField),
      onTitleChanged: titleField == null
          ? null
          : (t) {
              widget.bindings.setValue(titleField, t);
              changed();
            },
      titleHint: _t(field.getString('title_hint')),
      hint: _t(field.getString('hint')),
      limit: field.getNumber('limit')?.toInt(),
      titleHeading: field.getBool('title_heading') == true,
      pickImage: widget.pickImage,
      fill: fill,
      source: field.getBool('source') == true,
    );
  }

  Widget _renderBlock(GeoUiBlock block) {
    return switch (block.keyword) {
      'group' => _renderGroup(block),
      'field' => _renderField(block),
      'action' => _renderAction(block),
      'label' => _renderLabel(block),
      _ => const SizedBox.shrink(),
    };
  }

  // ── Group ───────────────────────────────────────────────────────────

  Widget _renderGroup(GeoUiBlock group) {
    // A group is hidden the same way a field is: `<name>__hidden`. Without
    // this a wapp folding away a section had to hide every child by hand and
    // was left with an empty bordered card and its heading -- the shape of
    // something missing rather than the absence of it.
    if (_hidden(group.name ?? '')) return const SizedBox.shrink();
    // Spec §14.1 — a `<group $type="menu">` renders as a single
    // overflow icon button that opens a popup of its action children.
    if (group.type == 'menu') return _renderMenuGroup(group);
    // Spec §14.2 — a `<group $type="header-actions">`. The canonical
    // home is the host AppBar; the app renders them inline as a compact
    // action row (keeps them visible without an AppBar round-trip).
    if (group.type == 'header-actions') {
      // Drawn in the title bar by the page (WappPage._titleBarActions).
      if (group.getBool('appbar') == true) return const SizedBox.shrink();
      return _renderHeaderActions(group);
    }

    final cs = Theme.of(context).colorScheme;
    final tip = _t(group.getString('tip'));
    // Group names aren't usually translatable (they're slugs more
    // than labels), but authors can still opt in by passing
    // `@key` — the resolver is lossless for literal strings. A `label`
    // (empty for none) is the heading when the name is only an id, such as
    // one a wapp hides with `<name>__hidden`.
    final name = _t(group.getString('label') ?? group.name);

    // `"style": "columns"`: its children side by side on a wide window (an
    // editor and what it is tried with, both in view), one under the other
    // on a phone. No heading, no card.
    if (group.getString('style') == 'columns') {
      return LayoutBuilder(builder: (context, box) {
        final kids = [for (final c in group.children) _renderBlock(c)];
        if (box.maxWidth < 900 || kids.length < 2) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: kids,
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < kids.length; i++) ...[
              if (i > 0) const SizedBox(width: 16),
              Expanded(child: kids[i]),
            ],
          ],
        );
      });
    }

    // `"style": "plain"`: a heading and the fields under it, with no card.
    // Fields carry their own outline, so a card around them drew a panel
    // inside a panel; a long settings screen reads better as sections.
    if (group.getString('style') == 'plain') {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (name != null && name.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 4, top: 4, bottom: 10),
                child: Text(
                  name,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: cs.primary,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.5,
                      ),
                ),
              ),
            if (tip != null && tip.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  tip,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
              ),
            for (final c in group.children) _renderBlock(c),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section header
          if (name != null && name.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 2),
              child: Text(
                name,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                    ),
              ),
            ),
          if (tip != null && tip.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 10),
              child: Text(
                tip,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
              ),
            ),
          // Card containing fields
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: cs.outlineVariant.withAlpha(80)),
            ),
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < group.children.length; i++) ...[
                  _renderGroupChild(group.children[i]),
                  if (i < group.children.length - 1)
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: cs.outlineVariant.withAlpha(50),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Render a child inside a group card — each field gets consistent
  /// list-tile-style padding.
  Widget _renderGroupChild(GeoUiBlock block) {
    return switch (block.keyword) {
      'field' => _renderFieldInCard(block),
      'label' => _renderLabel(block),
      _ => _renderBlock(block),
    };
  }

  // ── Menu / header-action groups (spec §14) ─────────────────────────

  IconData _iconFromName(String name) => geoUiResolveIcon(name);

  /// `<group $type="menu">` → a popup-menu icon button. Selecting an
  /// item dispatches the same {type:"action"} message inline actions do.
  Widget _renderMenuGroup(GeoUiBlock group) {
    final actions = group.children
        .where((c) => c.keyword == 'action' && (c.name ?? '').isNotEmpty)
        .toList();
    if (actions.isEmpty) return const SizedBox.shrink();

    final iconName = group.getString('icon') ?? 'menu';
    final tip = _t(group.getString('tip')) ?? 'Menu';
    final groupLabel = _t(group.name);

    final button = PopupMenuButton<String>(
      tooltip: tip,
      icon: Icon(_iconFromName(iconName)),
      onSelected: (name) => widget.onAction?.call(name),
      itemBuilder: (_) => [
        for (final a in actions)
          PopupMenuItem<String>(
            value: a.name!,
            child: Text(_t(a.getString('label')) ?? a.name!),
          ),
      ],
    );

    if (groupLabel == null || groupLabel.isEmpty) return button;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [button, const SizedBox(width: 4), Text(groupLabel)],
    );
  }

  /// `<group $type="header-actions">` → a right-aligned row of compact
  /// action buttons. Each child is either an `<action>` (icon button)
  /// or a nested `<group $type="menu">` (popup button).
  Widget _renderHeaderActions(GeoUiBlock group) {
    final items = <Widget>[];
    for (final child in group.children) {
      if (child.keyword == 'group' && child.type == 'menu') {
        items.add(_renderMenuGroup(child));
      } else if (child.keyword == 'action' && (child.name ?? '').isNotEmpty) {
        final name = child.name!;
        final iconName = child.getString('icon');
        final label = _t(child.getString('label')) ?? name;
        items.add(IconButton(
          tooltip: label,
          icon: Icon(_iconFromName(iconName ?? 'settings')),
          onPressed: () => widget.onAction?.call(name),
        ));
      }
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(mainAxisAlignment: MainAxisAlignment.end, children: items),
    );
  }

  // ── Field ───────────────────────────────────────────────────────────

  /// `<name>__hidden`, set by the wapp with ui.field.set: the field or
  /// action is left out of the screen until it is cleared.
  bool _hidden(String name) =>
      name.isNotEmpty && widget.bindings.getValue('${name}__hidden') == true;

  Widget _renderField(GeoUiBlock field) {
    if (_hidden(field.name ?? '')) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: field.getBool('line') == true ? 0 : 12),
      child: _renderFieldWidget(field),
    );
  }

  /// Field rendered inside a group card — with consistent padding.
  Widget _renderFieldInCard(GeoUiBlock field) {
    if (_hidden(field.name ?? '')) return const SizedBox.shrink();
    final type = field.type ?? 'string';
    // Sliders need special layout
    if ((type == 'float' || type == 'int') &&
        field.getNumber('min') != null &&
        field.getNumber('max') != null) {
      return _renderSliderField(field);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: _renderFieldWidget(field),
    );
  }

  Widget _renderFieldWidget(GeoUiBlock field) {
    final fieldName = field.name ?? '';
    final type = field.type ?? 'string';
    // Field labels and tips are the most translation-heavy surface
    // in GeoUI — every input has at least one. They all route
    // through _t() so `label: "@settings.title_label"` Just Works.
    final label = _t(field.getString('label')) ?? fieldName;
    final tip = _t(field.getString('tip'));

    return switch (type) {
      'bool' => _renderBoolField(fieldName, label, tip, field.getString('apply')),
      'int' => _renderNumericField(fieldName, label, tip,
          isInt: true, block: field),
      'float' => _renderNumericField(fieldName, label, tip,
          isInt: false, block: field),
      'enum' => _renderEnumField(fieldName, label, tip, field),
      'code' => _renderCodeField(fieldName, label, tip, field),
      'log' => _renderLogField(fieldName, label, tip, field),
      'terminal' => _renderTerminalField(fieldName),
      'station' => _renderStationField(field),
      'chat' => _renderChatField(fieldName, label, tip, field),
      'people' => _renderPeopleField(fieldName, label, tip, field),
      'icon' => _renderIconField(fieldName, label, tip, field),
      'qr' => _renderQrField(fieldName, label, tip, field),
      'stats' => _renderStatsField(fieldName),
      'details' => _renderDetailsField(fieldName, field),
      'popularity' => _renderPopularityField(fieldName),
      'route' => RouteField(value: _jsonValue(fieldName)),
      'place' => _renderPlaceField(fieldName, label, field),
      'media' => MediaShelfField(value: _jsonValue(fieldName)),
      'image' => _renderImageField(fieldName, label, tip, field),
      'gallery' => _renderGalleryField(fieldName, label, tip, field),
      'secret' => _renderSecretField(fieldName, label, tip, field),
      'markdown' => _renderMarkdownField(field),
      'letter' => _renderLetterField(fieldName, field),
      _ => _renderStringField(fieldName, label, tip, field),
    };
  }

  /// `$type:"place"` — one place on a small still map (place_map_field.dart);
  /// a tap opens it on the full map. Nothing when the value names no place.
  Widget _renderPlaceField(String name, String label, GeoUiBlock field) {
    final p = PlaceMapField.parse(widget.bindings.getValue(name)) ??
        PlaceMapField.parse(_jsonValue(name));
    if (p == null) return const SizedBox.shrink();
    final title = field.getString('label') == null ? '' : label;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(title, style: Theme.of(context).textTheme.titleSmall),
          ),
        PlaceMapField(
          lat: p.lat,
          lon: p.lon,
          label: p.label,
          zoom: p.zoom ?? field.getNumber('zoom')?.toInt() ?? 15,
          height: field.getNumber('height')?.toDouble() ?? 180,
        ),
      ],
    );
  }

  /// `$type:"popularity"` — a native monthly bar chart of seeders and unique
  /// leechers (popularity_chart_field.dart). The wapp sets the field value (via
  /// `ui.field.set`) to a list of `{ym, seeders, leechers}`.
  Widget _renderPopularityField(String name) {
    final raw = widget.bindings.getValue(name);
    List monthsRaw = const [];
    if (raw is List) {
      monthsRaw = raw;
    } else if (raw is Map && raw['months'] is List) {
      monthsRaw = raw['months'] as List;
    } else if (raw is String && raw.isNotEmpty) {
      try {
        final d = jsonDecode(raw);
        if (d is List) monthsRaw = d;
        else if (d is Map && d['months'] is List) monthsRaw = d['months'] as List;
      } catch (_) {}
    }
    final months = monthsRaw
        .whereType<Map>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
    return PopularityChartField(months: months);
  }

  /// `$type:"stats"` — the native dashboard grid (stats_grid_field.dart). Tiles
  /// arrive from the wapp via `ui.stats.set`; a tile with `tap:true` fires
  /// `<field>_tap` with `<field>_id`, the people-row contract.
  /// `$type:"details"` — one thing explained field by field (details_field.dart).
  /// The wapp sets the field value (ui.field.set) to
  /// `[{title, items:[{label, value, key, mono}]}]`.
  /// A field's value as a JSON object: what `ui.field.set` stored, decoded
  /// already or still text. Empty when it is neither.
  Map<String, dynamic> _jsonValue(String name) {
    final v = widget.bindings.getValue(name);
    if (v is Map) return v.cast<String, dynamic>();
    if (v is String && v.startsWith('{')) {
      try {
        final d = jsonDecode(v);
        if (d is Map) return d.cast<String, dynamic>();
      } catch (_) {}
    }
    return const {};
  }

  Widget _renderDetailsField(String name, GeoUiBlock field) {
    final stored = widget.bindings.getValue(name);
    final sections = stored is List
        ? stored
            .whereType<Map>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList()
        : const <Map<String, dynamic>>[];
    return DetailsField(
      sections: sections,
      emptyText: _t(field.getString('empty')),
      rows: field.getString('layout') == 'rows',
    );
  }

  /// `$type:"letter"`: a letter read as a page (letter_field.dart). `open`
  /// names the command a tapped file sends, with `<field>_id`.
  Widget _renderLetterField(String name, GeoUiBlock field) {
    final v = widget.bindings.getValue(name);
    if (v is! Map) return const SizedBox.shrink();
    return LetterField(
      value: v.map((k, e) => MapEntry('$k', e)),
      iconFor: _iconFromName,
      openCommand: field.getString('open') ?? '',
      onCommand: (command, id) {
        if (command.isEmpty) return;
        widget.bindings.setValue('${name}_id', id);
        widget.onAction?.call(command);
      },
    );
  }

  Widget _renderStatsField(String name) {
    final raw = widget.bindings.getValue(name);
    final tiles = raw is List
        ? raw
            .whereType<Map>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList()
        : const <Map<String, dynamic>>[];
    return StatsGridField(
      tiles: tiles,
      onTap: (id) {
        widget.bindings.setValue('${name}_id', id);
        widget.onAction?.call('${name}_tap');
      },
    );
  }

  /// `$type:"gallery"` — the artwork of a listing: a wide banner, a cover, and a
  /// row of stills/clips. Read-only; the wapp sets the value (via ui.field.set)
  /// to the JSON that `hal_folder_media` returns:
  ///
  ///   {"banner":{"token":"file:….jpg"},"cover":{…},"trailer":{…},
  ///    "gallery":[{…},…]}
  ///
  /// Every tile is a [MediaThumbnail], which already gives a poster for a video,
  /// inline playback for a .webm, a fetch-progress chip while the bytes are
  /// still coming, and a fullscreen viewer on tap. None of that is re-invented
  /// here — this is layout over the widget chat already uses.
  static String _fmtGalleryBytes(int n) => trBytes(n, gbDigits: 2);

  Widget _renderGalleryField(
      String name, String label, String? tip, GeoUiBlock field) {
    final raw = widget.bindings.getValue(name)?.toString() ?? '';
    if (raw.isEmpty) return const SizedBox.shrink();
    Map<String, dynamic> g;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const SizedBox.shrink();
      g = decoded.cast<String, dynamic>();
    } catch (_) {
      return const SizedBox.shrink();
    }

    MediaRef? refOf(Object? item) {
      if (item is! Map) return null;
      final token = (item['token'] ?? '').toString();
      return token.isEmpty ? null : MediaRef.parse(token);
    }


    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    final banner = refOf(g['banner']);
    final cover = refOf(g['cover']);
    final trailer = refOf(g['trailer']);
    final gallery = ((g['gallery'] as List?) ?? const []).toList();

    final title = (g['title'] ?? '').toString();
    final cat = (g['cat'] ?? '').toString();
    final adult = g['adult'] == true;
    final desc = (g['desc'] ?? '').toString();
    final tags = ((g['tags'] as List?) ?? const [])
        .map((t) => t.toString())
        .where((t) => t.isNotEmpty)
        .toList();

    // The compact file browser (feedback 2): a simple list under the hero, with
    // a button to open the full-screen browser.
    final files = ((g['files'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList();
    final path = (g['path'] ?? '').toString();

    // Nothing visual to show? Fall back to a one-line summary of the payload
    // (feedback 3), so an artless torrent still reads as more than a blank box.
    final hasPreview =
        banner != null || cover != null || trailer != null || gallery.isNotEmpty;
    final fileCount = (g['fileCount'] as num?)?.toInt() ?? 0;
    final totalBytes = (g['totalBytes'] as num?)?.toInt() ?? 0;
    // Hoisted so the checker sees one key per call (no tr() nested in trn()).
    final totalText = totalBytes > 0
        ? tr('geoui.torrent.total', {'size': _fmtGalleryBytes(totalBytes)})
        : '';
    // Seeders known to the Archivers (cached; -1 when the field is absent).
    final seeders = (g['seeders'] as num?)?.toInt() ?? -1;

    if (banner == null &&
        cover == null &&
        trailer == null &&
        gallery.isEmpty &&
        title.isEmpty &&
        desc.isEmpty &&
        files.isEmpty &&
        path.isEmpty) {
      return const SizedBox.shrink();
    }

    Widget chip(String text, {Color? bg, Color? fg}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: bg ?? cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(text,
              style: tt.labelSmall?.copyWith(
                  color: fg ?? cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600)),
        );

    // The identity block: category + adult, then the tags. The TITLE is NOT
    // repeated here — whoever shows this hero (the torrent's Info screen) already
    // carries the name in its app bar, so a title line would say it twice.
    final meta = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (cat.isNotEmpty || adult)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              if (cat.isNotEmpty)
                chip(cat[0].toUpperCase() + cat.substring(1),
                    bg: cs.primaryContainer, fg: cs.onPrimaryContainer),
              if (adult)
                chip('18+', bg: cs.errorContainer, fg: cs.onErrorContainer),
            ]),
          ),
        if (tags.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final t in tags) chip(t)],
            ),
          ),
      ],
    );

    // Screenshots (trailer first — it is the thing a person most wants to press)
    // scroll sideways, like every store page, so they never crowd the text.
    // A screenshot the device does not hold shows a download button, not a
    // spinner — feedback 5: pull it only when asked, with a % wheel meanwhile.
    final strip = <Widget>[
      if (trailer != null) _shot(trailer),
      for (final item in gallery)
        if (refOf(item) != null) _shot(refOf(item)!),
    ];

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (banner != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AspectRatio(
              aspectRatio: 16 / 6,
              child: GalleryMediaTile(ref: banner),
            ),
          ),
        if (banner != null) const SizedBox(height: 14),
        // Poster beside the identity block — the shape of a store listing.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (cover != null) ...[
              SizedBox(
                width: 104,
                height: 156,
                child: GalleryMediaTile(ref: cover),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(child: meta),
          ],
        ),
        if (desc.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(desc,
              style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
        ],
        if (seeders >= 0) ...[
          const SizedBox(height: 12),
          Row(children: [
            Icon(Icons.upload_rounded, size: 16, color: cs.primary),
            const SizedBox(width: 6),
            Text(trn('geoui.seeders', seeders),
                style: tt.bodyMedium?.copyWith(
                    color: cs.onSurface, fontWeight: FontWeight.w600)),
            Text(tr('geoui.seeders.others'),
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
          ]),
        ],
        if (!hasPreview && fileCount > 0) ...[
          const SizedBox(height: 14),
          Text(
            trn('geoui.torrent.no_preview', fileCount, {'total': totalText}),
            style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
        // No "Screenshots" heading — a horizontal strip of thumbnails is
        // self-evidently a gallery.
        if (strip.isNotEmpty) ...[
          const SizedBox(height: 16),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < strip.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  strip[i],
                ],
              ],
            ),
          ),
        ],
        if (files.isNotEmpty || path.isNotEmpty)
          _fileList(name, files, path, totalBytes, cs, tt),
      ],
    );

    return content;
  }

  /// The compact, tappable file list under a listing hero. Rows fire a command
  /// via the field's onAction (the selection rides a field so a 64-char sha is
  /// not truncated into the short command buffer).
  Widget _fileList(String field, List<Map<String, dynamic>> files, String path,
      int totalBytes, ColorScheme cs, TextTheme tt) {
    void fire(String action, [String? sel]) {
      if (sel != null) widget.bindings.setValue('${field}_sel', sel);
      widget.onAction?.call(action);
    }

    Widget row(IconData icon, String title, String? sub, VoidCallback onTap) =>
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(children: [
              Icon(icon, size: 22, color: cs.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodyMedium),
              ),
              if (sub != null)
                Text(sub, style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant)),
            ]),
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 18),
        // "Files (1.2 GB)" — the whole-torrent total, so the size is visible
        // without opening the browser. (Browse now lives in the ☰ menu.)
        Text(
          totalBytes > 0
              ? tr('geoui.files.size', {'size': _fmtGalleryBytes(totalBytes)})
              : tr('geoui.files'),
          style: tt.titleSmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        Divider(height: 1, color: cs.outlineVariant.withAlpha(60)),
        if (path.isNotEmpty)
          row(Icons.arrow_upward, '..', 'up', () => fire('${field}_up')),
        for (final f in files)
          () {
            final isDir = f['dir'] == true;
            final title = (f['title'] ?? '').toString();
            final sub = (f['sub'] ?? '').toString();
            final id = (f['id'] ?? '').toString();
            final iconName = (f['icon'] ?? '').toString();
            return row(
              iconName.isEmpty
                  ? (isDir ? Icons.folder : Icons.insert_drive_file)
                  : geoUiResolveIcon(iconName),
              title,
              sub.isEmpty ? null : sub,
              () => fire(isDir ? '${field}_cd' : '${field}_open', id),
            );
          }(),
      ],
    );
  }

  /// One 16:9 screenshot/clip tile for the gallery strip (download-on-tap).
  Widget _shot(MediaRef ref) => SizedBox(
        width: 168,
        height: 94,
        child: GalleryMediaTile(ref: ref, autoFetch: false),
      );


  /// `$type:"qr"` — render a QR code of the field's string value (e.g. a circle
  /// id to share). Read-only; the value is set by the wapp via ui.field.set.
  Widget _renderQrField(String name, String label, String? tip, GeoUiBlock field) {
    final cs = Theme.of(context).colorScheme;
    final data = widget.bindings.getValue(name)?.toString() ?? '';
    final size = field.getNumber('size')?.toDouble() ?? 220.0;
    // Only show a heading if the wapp set an explicit label — don't fall back to
    // the raw field name (which rendered as "share_qr").
    final heading = _t(field.getString('label'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (heading != null && heading.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(heading, style: Theme.of(context).textTheme.titleSmall),
          ),
        if (data.isEmpty)
          Text(tr('geoui.share.empty'),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: cs.onSurfaceVariant))
        else
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: QrImageView(
              data: data,
              size: size,
              backgroundColor: Colors.white,
              // ignore: deprecated_member_use
              foregroundColor: Colors.black,
            ),
          ),
        if (tip != null && tip.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(tip,
                textAlign: TextAlign.center,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: cs.onSurfaceVariant)),
          ),
      ],
    );
  }

  /// `$type:"image"` — show the picture resolved from the field value and a
  /// "Choose…" button. Picking is delegated to the host: the button fires the
  /// `<name>__pickimage` action, which the host handles (native picker → store
  /// in the content-addressed archive → set the field value to the token).
  ///
  /// Two attributes, because a picture is not always an avatar. `readonly`
  /// drops the Choose button: a camera's still is something the wapp fetched,
  /// not something the person picks, and a button that opens a file dialog
  /// over it is an offer the screen cannot honour. `shape:"wide"` draws it as
  /// a 16:9 rounded rectangle at the field's full width instead of a 120 px
  /// circle, which is what a door looks like.
  /// A dark strip along the bottom of a picture, for the time on it.
  static Widget _imageCaption(String text) {
    return Align(
      alignment: Alignment.bottomLeft,
      child: Container(
        margin: const EdgeInsets.all(8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0xCC000000),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }

  Widget _renderImageField(
      String name, String label, String? tip, GeoUiBlock field) {
    final cs = Theme.of(context).colorScheme;
    final value = widget.bindings.getValue(name)?.toString() ?? '';
    final provider =
        value.isEmpty ? null : widget.resolveImage?.call(value);
    final wide = (field.getString('shape') ?? '') == 'wide';
    final readonly = field.getBool('readonly') == true;
    // `<name>__caption`, set by the wapp with ui.field.set: a line drawn ON
    // the picture. A camera's picture and the time it was taken belong
    // together -- apart, a still nobody can date is indistinguishable from a
    // live view that has frozen.
    final capRaw = widget.bindings.getValue('${name}__caption');
    final caption = capRaw is String ? capRaw : null;
    // `"shape": "whole"`: all of it, as high and as wide as it is. For a picture that
    // is looked at and not a frame filled with one; nothing while there is none.
    if (field.getString('shape') == 'whole') {
      if (provider == null) return const SizedBox.shrink();
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 460, maxWidth: 460),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              alignment: Alignment.bottomLeft,
              children: [
                Image(image: provider, fit: BoxFit.contain, gaplessPlayback: true),
                if (caption != null && caption.isNotEmpty) Positioned.fill(child: _imageCaption(caption)),
              ],
            ),
          ),
        ),
      );
    }
    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(label, style: Theme.of(context).textTheme.titleSmall),
            ),
          // 16:9 of a phone's width is 225 px; 16:9 of a desktop window is
          // seven hundred, which pushes everything under the picture off the
          // screen. The ratio is kept and the height is capped, so the same
          // screen reads the same on both.
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Container(
                    color: cs.surfaceContainerHighest,
                    child: provider == null
                        ? Icon(Icons.photo_camera_outlined,
                            size: 40, color: cs.onSurfaceVariant)
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              // gapless: every frame of a camera is a NEW
                              // provider (a new data: URI), and without this
                              // the widget clears to the background while the
                              // next one decodes -- which at a frame a second
                              // is a flicker rather than a picture.
                              Image(
                                image: provider,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                              ),
                              if (caption != null && caption.isNotEmpty)
                                _imageCaption(caption),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
          if (!readonly)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.image_outlined, size: 18),
                label: Text(tr(value.isEmpty
                    ? 'geoui.picture.choose'
                    : 'geoui.picture.change')),
                onPressed: () => widget.onAction?.call('${name}__pickimage'),
              ),
            ),
          if (tip != null && tip.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(tip,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: cs.onSurfaceVariant)),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(label, style: Theme.of(context).textTheme.titleSmall),
          ),
        Center(
          child: Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              shape: BoxShape.circle,
              image: provider == null
                  ? null
                  : DecorationImage(image: provider, fit: BoxFit.cover),
            ),
            child: provider == null
                ? Icon(Icons.photo_camera_outlined,
                    size: 40, color: cs.onSurfaceVariant)
                : null,
          ),
        ),
        if (!readonly) const SizedBox(height: 8),
        if (!readonly)
          Center(
            child: OutlinedButton.icon(
              icon: const Icon(Icons.image_outlined, size: 18),
              label: Text(tr(value.isEmpty
                  ? 'geoui.picture.choose'
                  : 'geoui.picture.change')),
              onPressed: () => widget.onAction?.call('${name}__pickimage'),
            ),
          ),
        if (tip != null && tip.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(tip,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: cs.onSurfaceVariant)),
          ),
      ],
    );
  }

  Widget _renderChatField(
      String name, String label, String? tip, GeoUiBlock field) {
    // Messages are a List<Map> seeded empty by _seedFieldDefaults. Each
    // entry: {dir:'in'|'out', from, text, time}. On send we stash the
    // typed text in a companion `<name>_input` binding and fire the
    // `<name>_send` action so the host's _sendCommand bundles it to the
    // wapp (no new host protocol needed).
    final stored = widget.bindings.getValue(name);
    final messages = stored is List
        ? stored.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList()
        : const <Map<String, dynamic>>[];
    return ChatViewField(
      fieldName: name,
      label: label,
      tip: tip,
      hint: _t(field.getString('hint')) ?? 'Message…',
      messages: messages,
      onSend: (text, parent) {
        widget.bindings.setValue('${name}_input', text);
        widget.bindings.setValue('${name}_parent', parent);
        widget.onAction?.call('${name}_send');
      },
    );
  }

  /// `$type:"people"` — the generic callsign/people picker (the same widget the
  /// chat rooms use), now available to ANY declarative wapp screen. Sections
  /// come from a `ui.people.set` the wapp pushes into this field; a tap fires
  /// `<name>_tap` with `<name>_id`, a row action fires `<name>_<action>` with
  /// `<name>_id`, and (when `"search": true`) the search box fires
  /// `<name>_search` with `<name>_query`. Wapps build the rows with the shared
  /// ../hal/people_finder.h helper. Bounded height so it lives inside a
  /// scrolling settings screen rather than demanding the whole viewport;
  /// `"inline": true` draws every row in the page instead (a short list that
  /// belongs to the screen, such as a station's settings).
  Widget _renderPeopleField(
      String name, String label, String? tip, GeoUiBlock field) {
    final raw = widget.bindings.getValue(name);
    final sections = raw is List
        ? raw.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList()
        : const <Map<String, dynamic>>[];
    final wantSearch = field.getBool('search') ?? false;
    final inline = field.getBool('inline') ?? false;
    final hint = _t(field.getString('search-hint')) ??
        _t(field.getString('hint')) ??
        tr('geoui.search.callsign');
    final view = PeopleViewField(
      fieldName: name,
      sections: sections,
      inline: inline,
      emptyText: _t(field.getString('empty')),
      emptyTitle: _t(field.getString('empty_title')),
      onTap: (id) {
        widget.bindings.setValue('${name}_id', id);
        widget.onAction?.call('${name}_tap');
      },
      onAction: (action, id) {
        widget.bindings.setValue('${name}_id', id);
        widget.onAction?.call(action);
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tip != null && tip.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(tip, style: Theme.of(context).textTheme.bodySmall),
          ),
        if (wantSearch)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextField(
              decoration: InputDecoration(
                hintText: hint,
                prefixIcon: const Icon(Icons.search, size: 18),
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              onChanged: (q) {
                widget.bindings.setValue('${name}_query', q);
                widget.onAction?.call('${name}_search');
              },
            ),
          ),
        if (inline) view else ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 460),
          child: view,
        ),
      ],
    );
  }

  Widget _renderCodeField(
      String name, String label, String? tip, GeoUiBlock field) {
    final languageId = field.getString('language') ?? 'c';
    // Pure read — _loadWapp's _seedFieldDefaults has already written
    // the default text into bindings before the first build. Calling
    // setValue here would trigger setState() inside a build method.
    final current = widget.bindings.getValue(name)?.toString() ?? '';
    // Companion flag in the bindings map that the host can flip at
    // runtime (e.g. App Creator's _loadProject sets
    // `source__readonly = true` when the loaded wapp doesn't ship a
    // main.c). Absent / non-true means the editor stays editable.
    final readOnly = widget.bindings.getValue('${name}__readonly') == true;
    return CodeEditorField(
      fieldName: name,
      label: label,
      tip: readOnly
          ? '${tip ?? ''}\n${tr('geoui.code.readonly')}'
          : tip,
      languageId: languageId,
      initialValue: current,
      readOnly: readOnly,
      onChanged: (v) => widget.bindings.setValue(name, v),
      // `<name>__snippets`: the wapp's examples for the Insert button.
      snippets: switch (widget.bindings.getValue('${name}__snippets')) {
        final Map m => m.cast<String, dynamic>(),
        _ => null,
      },
      // `<name>__error`: {line, text}, marked on the code (Turbo Pascal's
      // red line); {} clears it.
      error: switch (widget.bindings.getValue('${name}__error')) {
        final Map m when m.isNotEmpty => m.cast<String, dynamic>(),
        _ => null,
      },
    );
  }

  Widget _renderIconField(
      String name, String label, String? tip, GeoUiBlock field) {
    // Pure read — _seedFieldDefaults has already written the default
    // into bindings before the first build.
    final current = widget.bindings.getValue(name)?.toString() ?? '';
    return IconField(
      fieldName: name,
      label: label,
      tip: tip,
      initialValue: current,
      onChanged: (v) {
        widget.bindings.setValue(name, v);
        final apply = field.getString('apply');
        if (apply != null && apply.isNotEmpty) _applyLater(name, apply);
      },
    );
  }

  /// `$type:"terminal"`: the text screen of the wapp played on the main
  /// station (terminal_field.dart). The page holds the screen; nothing is
  /// drawn before it made one.
  Widget _renderTerminalField(String name) {
    final v = widget.bindings.getValue(name);
    if (v is! StationScreen) return const SizedBox.shrink();
    return v.scenes
        ? StationSceneField(link: v, iconFor: _iconFromName, loadAsset: widget.loadAsset)
        : TerminalField(link: v);
  }

  /// Where the `terminal` field named in `for` is played.
  Widget _renderStationField(GeoUiBlock field) {
    final v = widget.bindings.getValue(field.getString('for') ?? '');
    return v is StationScreen ? StationChoiceField(link: v) : const SizedBox.shrink();
  }

  Widget _renderLogField(
      String name, String label, String? tip, GeoUiBlock field) {
    // Pure read — _loadWapp's _seedFieldDefaults seeds an empty
    // List<String> for every log field before the first build. If a
    // log field somehow slips past the seeder (e.g. dynamic screen
    // injection later) we fall back to a throwaway empty list rather
    // than mutating bindings from inside build().
    final stored = widget.bindings.getValue(name);
    final lines = stored is List<String> ? stored : const <String>[];
    return LogViewField(
      fieldName: name,
      label: label,
      tip: tip,
      lines: lines,
    );
  }

  Widget _renderBoolField(String name, String label, String? tip,
      [String? apply]) {
    final cs = Theme.of(context).colorScheme;
    final val = widget.bindings.getValue(name) as bool? ?? false;
    // A switch a wapp has disabled for now — the string field has had this
    // since it was written, and a bool needs it for the same reason: a control
    // that cannot take effect yet should say so by looking spent, rather than
    // accepting a tap and silently doing nothing. The wapp sets it with
    // `ui.field.set` on `<name>__readonly`.
    final readonly = widget.bindings.getValue('${name}__readonly') == true;

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 0),
      enabled: !readonly,
      title: Text(label, style: Theme.of(context).textTheme.bodyLarge),
      subtitle: tip != null
          ? Text(tip,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ))
          : null,
      trailing: Switch.adaptive(
        value: val,
        onChanged: readonly ? null : (v) {
          widget.bindings.setValue(name, v);
          setState(() {});
          // When the field declares an `apply` command, toggling takes effect
          // immediately (no separate Apply button needed).
          if (apply != null && apply.isNotEmpty) widget.onAction?.call(apply);
        },
      ),
    );
  }

  Widget _renderNumericField(
    String name,
    String label,
    String? tip, {
    required bool isInt,
    required GeoUiBlock block,
  }) {
    final min = block.getNumber('min');
    final max = block.getNumber('max');
    final val = widget.bindings.getValue(name);
    final numVal = (val is num
            ? val.toDouble()
            : (val is String ? double.tryParse(val.trim()) : null)) ??
        min ??
        0;

    if (min != null && max != null) {
      return _renderSliderField(block);
    }

    // No range — use text field
    return TextField(
      decoration: InputDecoration(
        labelText: label,
        helperText: tip,
        filled: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
      keyboardType: TextInputType.number,
      controller: _controllerFor('__num_$name', numVal.toString()),
      onSubmitted: (_) => _applyNow(name),
      onChanged: (v) {
        final parsed = isInt ? int.tryParse(v) : double.tryParse(v);
        if (parsed == null) return;
        widget.bindings.setValue(name, parsed);
        // `"apply"`: kept as typed, like a string field's.
        final apply = block.getString('apply');
        if (apply != null && apply.isNotEmpty) _applyLater(name, apply);
      },
    );
  }

  /// Slider field rendered inside a card — edge-to-edge slider look.
  Widget _renderSliderField(GeoUiBlock block) {
    final cs = Theme.of(context).colorScheme;
    final fieldName = block.name ?? '';
    final type = block.type ?? 'float';
    final isInt = type == 'int';
    final label = _t(block.getString('label')) ?? fieldName;
    final tip = _t(block.getString('tip'));
    final min = block.getNumber('min')!;
    final max = block.getNumber('max')!;
    final step = block.getNumber('step');
    final val = widget.bindings.getValue(fieldName);
    // A value may arrive as text (a manifest read back, a wapp's echo): a
    // failed cast here blanked the whole card in release builds.
    final parsedVal = val is num
        ? val.toDouble()
        : (val is String ? double.tryParse(val.trim()) : null);
    final numVal = (parsedVal ?? min).clamp(min, max).toDouble();
    final divisions = step != null ? ((max - min) / step).round() : null;
    final displayVal =
        isInt ? numVal.round().toString() : numVal.toStringAsFixed(1);

    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(label,
                      style: Theme.of(context).textTheme.bodyLarge),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    displayVal,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: cs.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
              ],
            ),
          ),
          if (tip != null)
            Padding(
              padding: const EdgeInsets.only(left: 16, top: 2),
              child: Text(tip,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      )),
            ),
          SliderTheme(
            data: SliderThemeData(
              trackHeight: 4,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
              activeTrackColor: cs.primary,
              inactiveTrackColor: cs.surfaceContainerHighest,
              thumbColor: cs.primary,
            ),
            child: Slider(
              value: numVal.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: (v) {
                widget.bindings.setValue(fieldName, isInt ? v.round() : v);
                setState(() {});
              },
              // `"apply"`: kept when the thumb is let go, not per pixel.
              onChangeEnd: (_) {
                final apply = block.getString('apply');
                if (apply != null && apply.isNotEmpty) {
                  widget.onAction?.call(apply);
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Whether every label fits one equal share of [width] as a segment.
  /// Measured with the text scale in force, because that is what broke it.
  bool _segmentsFit(BuildContext context, Iterable<String> labels, double width) {
    if (!width.isFinite) return true;
    final n = labels.length;
    if (n == 0) return true;
    final style = Theme.of(context).textTheme.labelLarge;
    final scaler = MediaQuery.textScalerOf(context);
    final share = width / n;
    // 12dp padding each side, the 18dp tick and its 8dp gap on the selected
    // segment, and the 1dp divider.
    const chrome = 12.0 * 2 + 18 + 8 + 1;
    for (final l in labels) {
      final tp = TextPainter(
        text: TextSpan(text: l, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = tp.width;
      tp.dispose();
      if (w + chrome > share) return false;
    }
    return true;
  }

  Widget _renderEnumField(
      String name, String label, String? tip, GeoUiBlock field) {
    final cs = Theme.of(context).colorScheme;
    final options = field.childrenOf('option');
    final current = widget.bindings.getValue(name)?.toString() ?? '';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyLarge),
          if (tip != null)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 8),
              child: Text(tip,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      )),
            ),
          if (tip == null) const SizedBox(height: 8),
          if (options.length <= 4)
            LayoutBuilder(builder: (context, box) {
              final labels = [
                for (final o in options)
                  (o.name ?? '', _t(o.getString('label')) ?? (o.name ?? '')),
              ];
              void choose(String v) {
                widget.bindings.setValue(name, v);
                setState(() {});
                // Same contract as a bool's `apply`: choosing an option can
                // take effect at once (a search filter has no Apply button).
                final apply = field.getString('apply');
                if (apply != null && apply.isNotEmpty) {
                  widget.onAction?.call(apply);
                }
              }

              // A segment split "three months" into "month / s" on a 360dp
              // phone with large text. When the widest label (plus the
              // segment's padding and the selected tick) does not fit an
              // equal share of the row, the options wrap as chips instead.
              if (!_segmentsFit(context, labels.map((l) => l.$2), box.maxWidth)) {
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (v, l) in labels)
                      ChoiceChip(
                        label: Text(l),
                        selected: v == current,
                        onSelected: (_) => choose(v),
                      ),
                  ],
                );
              }
              return SizedBox(
                width: double.infinity,
                child: SegmentedButton<String>(
                  style: SegmentedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: [
                    for (final (v, l) in labels)
                      ButtonSegment(
                        value: v,
                        label: Text(l, maxLines: 1, softWrap: false),
                      ),
                  ],
                  selected: {current},
                  onSelectionChanged: (v) => choose(v.first),
                ),
              );
            })
          else
            DropdownButtonFormField<String>(
              value: current.isEmpty ? null : current,
              // Its name and its help stand above it already.
              decoration: InputDecoration(
                filled: true,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              items: options.map((o) {
                final optName = o.name ?? '';
                final optLabel =
                    _t(o.getString('label')) ?? optName;
                return DropdownMenuItem(value: optName, child: Text(optLabel));
              }).toList(),
              onChanged: (v) {
                if (v != null) {
                  widget.bindings.setValue(name, v);
                  setState(() {});
                  final apply = field.getString('apply');
                  if (apply != null && apply.isNotEmpty) {
                    widget.onAction?.call(apply);
                  }
                }
              },
            ),
        ],
      ),
    );
  }

  Widget _renderStringField(
      String name, String label, String? tip, GeoUiBlock field) {
    final hint = _t(field.getString('hint'));
    final readOnly = field.getBool('readonly') ?? false;
    // Multi-line attribute: when true, the TextField grows to [lines]
    // visible rows and accepts the Enter key as a newline. Useful for
    // fields like the install wapp's "Repositories" list where one
    // URL/path lives per line.
    final multiline = field.getBool('multiline') ?? false;
    final lines = (field.getNumber('lines') ?? 6).toInt();
    // Optional hard length cap (shows the live counter + enforces the limit).
    final maxLen = field.getNumber('max')?.toInt();
    // Optional copy-to-clipboard affordance (handy for read-only ids/links).
    final canCopy = field.getBool('copy') ?? false;
    // `"submit": "<command>"`: a line written to be sent (a test message, a
    // query). Enter or the send icon fires the command with the value; the
    // wapp clears the field when it has taken it.
    final submit = field.getString('submit');
    final sends = submit != null && submit.isNotEmpty && !multiline;
    // `"line": true`: drawn as one line of a letter's head ("To  name@..."),
    // for the fields above the text of a writing screen.
    final line = field.getBool('line') == true && !multiline;
    final val = widget.bindings.getValue(name)?.toString() ?? '';
    // `"input": "email"` or `"url"`: an address, typed exactly. The phone
    // keyboard for it (with @, offering the phone's own addresses), and no
    // autocorrect ("maria.lopes" became "Maria. lopes"). Suggestions stay
    // on: turning them off makes Flutter mark the field a password, which
    // spoils the address type and brings the autocorrecting keyboard back.
    final input = field.getString('input');
    final exact = input == 'email' || input == 'url';
    // `"suggest_field": "<field>"`: the values the wapp put in that field (a
    // list) are offered while typing, matched against what is typed after
    // the last comma (an address book under a To line).
    final suggestField = field.getString('suggest_field');
    final suggests = suggestField != null &&
        suggestField.isNotEmpty &&
        !readOnly &&
        !multiline;
    final focus = suggests
        ? _focusNodes.putIfAbsent(name, () => FocusNode())
        : null;
    final box = TextField(
      focusNode: focus,
      decoration: line
          ? InputDecoration(
              // A line of a letter's head: its name, then what is written,
              // no box (a boxed field is twice the height).
              prefixIcon: label.isEmpty
                  ? null
                  : SizedBox(
                      // One width, so what is written starts in one column.
                      width: 72,
                      child: Text(
                        label,
                        style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ),
              prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
              hintText: hint,
              isDense: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 12),
            )
          : InputDecoration(
        // An empty label would hide the hint until the field is focused.
        labelText: label.isEmpty ? null : label,
        helperText: tip,
        helperMaxLines: 3,
        hintText: hint,
        alignLabelWithHint: multiline,
        filled: true,
        suffixIcon: sends
            ? IconButton(
                icon: const Icon(Icons.send),
                tooltip: hint,
                onPressed: () => widget.onAction?.call(submit),
              )
            : canCopy
            ? IconButton(
                icon: const Icon(Icons.copy, size: 18),
                tooltip: tr('common.copy'),
                onPressed: () {
                  final v = widget.bindings.getValue(name)?.toString() ?? '';
                  Clipboard.setData(ClipboardData(text: v));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    SnackBar(content: Text(tr('common.copied'))),
                  );
                },
              )
            : null,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
      readOnly: readOnly,
      maxLength: (maxLen != null && maxLen > 0) ? maxLen : null,
      maxLines: multiline ? lines : 1,
      minLines: multiline ? 3 : 1,
      keyboardType: multiline
          ? TextInputType.multiline
          : input == 'email'
              ? TextInputType.emailAddress
              : input == 'url'
                  ? TextInputType.url
                  : input == 'number'
                      ? const TextInputType.numberWithOptions(decimal: true)
                      : TextInputType.text,
      autocorrect: !exact,
      style: multiline
          ? const TextStyle(fontFamily: 'monospace', fontSize: 13)
          : null,
      controller: _controllerFor(name, val),
      textInputAction: sends ? TextInputAction.send : null,
      onSubmitted: (_) {
        _applyNow(name);
        if (sends) widget.onAction?.call(submit);
      },
      onChanged: (v) {
        widget.bindings.setValue(name, v);
        // `"apply": "<command>"` — the same contract as a bool's: the value
        // is saved as it is changed, never by a separate Save button. Sent
        // once the typing pauses, or at once when the field is left.
        final apply = field.getString('apply');
        if (apply != null && apply.isNotEmpty) _applyLater(name, apply);
        // `"live": true` — the wapp wants to react to every keystroke (search
        // as you type). Debounced, so a fast typist does not fire a relay
        // query per letter; the action is named "<field>_changed".
        if (field.getBool('live') == true) {
          _liveDebounce?.cancel();
          _liveDebounce = Timer(
            const Duration(milliseconds: 220),
            () => widget.onAction?.call('${name}_changed'),
          );
        }
      },
    );
    if (!suggests) return box;
    final controller = _controllerFor(name, val);
    return RawAutocomplete<({String text, String shown})>(
      textEditingController: controller,
      focusNode: focus,
      displayStringForOption: (o) => o.text,
      optionsBuilder: (v) {
        final known = widget.bindings.getValue(suggestField);
        if (known is! List) return const [];
        final text = v.text;
        final cut = text.lastIndexOf(',');
        final before = cut < 0 ? '' : '${text.substring(0, cut + 1)} ';
        final typed = text.substring(cut + 1).trim().toLowerCase();
        if (typed.isEmpty) return const [];
        return known
            .map((k) => k.toString())
            .where((k) {
              final l = k.toLowerCase();
              return l.contains(typed) && l != typed;
            })
            .take(6)
            .map((k) => (text: '$before$k', shown: k));
      },
      onSelected: (o) {
        widget.bindings.setValue(name, o.text);
        controller.selection =
            TextSelection.collapsed(offset: o.text.length);
      },
      fieldViewBuilder: (_, _, _, _) => box,
      optionsViewBuilder: (context, onSelected, options) {
        final cs = Theme.of(context).colorScheme;
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 6,
            color: cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280, maxWidth: 520),
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 4),
                shrinkWrap: true,
                children: [
                  for (final o in options)
                    ListTile(
                      dense: true,
                      leading: CircleAvatar(
                        radius: 14,
                        backgroundColor: cs.primaryContainer,
                        child: Text(
                          o.shown.isEmpty ? '?' : o.shown[0].toUpperCase(),
                          style: TextStyle(
                            fontSize: 13,
                            color: cs.onPrimaryContainer,
                          ),
                        ),
                      ),
                      title: Text(o.shown, overflow: TextOverflow.ellipsis),
                      onTap: () => onSelected(o),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Focus of the text fields that offer suggestions, by field name.
  final Map<String, FocusNode> _focusNodes = {};

  Timer? _liveDebounce;

  /// Text fields with an `apply` command whose save is still waiting for the
  /// typing to pause, by field name.
  final Map<String, Timer> _applyTimers = {};
  final Map<String, String> _applyDue = {};

  void _applyLater(String name, String apply) {
    _applyDue[name] = apply;
    _applyTimers[name]?.cancel();
    _applyTimers[name] =
        Timer(const Duration(milliseconds: 800), () => _applyNow(name));
  }

  void _applyNow(String name) {
    _applyTimers.remove(name)?.cancel();
    final apply = _applyDue.remove(name);
    if (apply != null) widget.onAction?.call(apply);
  }

  /// Secret fields the person has chosen to see, by name.
  final Set<String> _revealed = {};

  /// `$type:"secret"` — a password, a private key: typed in, handed to the
  /// wapp with the action that uses it, and kept nowhere. The host never
  /// writes it to the saved field values (wapp_page.dart `_secretFields`),
  /// the keyboard is told not to learn it, and there is no copy button,
  /// because the clipboard is shared with every other app on the phone. An
  /// eye shows it on request, since a WiFi password typed blind on a phone
  /// keyboard is a password typed wrong.
  Widget _renderSecretField(
      String name, String label, String? tip, GeoUiBlock field) {
    final hint = _t(field.getString('hint'));
    final shown = _revealed.contains(name);
    final val = widget.bindings.getValue(name)?.toString() ?? '';
    return TextField(
      decoration: InputDecoration(
        labelText: label,
        helperText: tip,
        helperMaxLines: 3,
        hintText: hint,
        filled: true,
        suffixIcon: IconButton(
          icon: Icon(shown ? Icons.visibility_off : Icons.visibility, size: 18),
          tooltip: shown ? 'Hide' : 'Show',
          onPressed: () => setState(() {
            if (!_revealed.remove(name)) _revealed.add(name);
          }),
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
      obscureText: !shown,
      enableSuggestions: false,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: TextInputType.visiblePassword,
      maxLines: 1,
      controller: _controllerFor(name, val),
      onSubmitted: (_) => _applyNow(name),
      onChanged: (v) {
        widget.bindings.setValue(name, v);
        // `"apply"`: kept as typed (handed to the wapp with the command,
        // never stored by the host), like a string field's.
        final apply = field.getString('apply');
        if (apply != null && apply.isNotEmpty) _applyLater(name, apply);
      },
    );
  }

  // ── Action ──────────────────────────────────────────────────────────

  Widget _renderAction(GeoUiBlock action) {
    final name = action.name ?? '';
    // A run of buttons on the screen skips hidden ones before it gets here;
    // a button inside a group card comes straight here, and `__hidden` has to
    // hold for it too.
    if (_hidden(name)) return const SizedBox.shrink();
    // `<name>__label`, set by the wapp with ui.field.set, the way `__hidden`
    // and `__readonly` already work. A screen definition is written once for
    // every kind of thing that will ever use it; what the button DOES is
    // known only when the thing in front of the person is known. "Tell me" is
    // what a button called it before the wapp could say "Warn when it rings".
    final bound = widget.bindings.getValue('${name}__label');
    final label = (bound is String && bound.trim().isNotEmpty)
        ? _t(bound) ?? bound
        : _t(action.getString('label')) ?? name;
    final style = action.getString('style') ?? 'secondary';
    final tip = _t(action.getString('tip'));
    final confirm = action.getBool('confirm') ?? false;
    final confirmLabel = _t(action.getString('confirm-label'));
    // The dialog had a title and nothing else, so a destructive action could
    // only ever ask "Confirm?" — which tells the person nothing about what is
    // about to happen. `confirm-text` is the sentence that says it.
    final confirmText = _t(action.getString('confirm-text'));

    // `"open": "<target>"` — a link to a page the HOST owns (`host:position`,
    // the position settings) or to another wapp by folder: the place where
    // the setting this screen depends on is changed. When the person comes
    // back, the action's own command is sent, so the wapp re-reads whatever
    // they changed there.
    final open = action.getString('open') ?? '';
    final onPressed = () {
      if (open.isNotEmpty) {
        openNotificationTarget(open, navigator: Navigator.maybeOf(context))
            .then((_) {
          if (mounted) widget.onAction?.call(name);
        });
        return;
      }
      if (confirm) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(confirmLabel ?? 'Confirm?'),
            content: confirmText == null ? null : Text(confirmText),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('common.cancel'))),
              FilledButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  widget.onAction?.call(name);
                },
                child: Text(label),
              ),
            ],
          ),
        );
      } else {
        widget.onAction?.call(name);
      }
    };

    // An `icon` from the whitelist (geoUiResolveIcon) goes on the button, as
    // it already does on a people screen's toolbar; an unknown name is left
    // off rather than shown as the hamburger it would resolve to.
    final iconName = action.getString('icon') ?? '';
    final icon = geoUiHasIcon(iconName) ? Icon(geoUiResolveIcon(iconName), size: 18) : null;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
    const pad = EdgeInsets.symmetric(horizontal: 24, vertical: 12);
    Widget button = switch (style) {
      'primary' => icon == null
          ? FilledButton(
              style: FilledButton.styleFrom(padding: pad, shape: shape),
              onPressed: onPressed,
              child: Text(label))
          : FilledButton.icon(
              style: FilledButton.styleFrom(padding: pad, shape: shape),
              onPressed: onPressed,
              icon: icon,
              label: Text(label)),
      'danger' => icon == null
          ? FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
                padding: pad,
                shape: shape,
              ),
              onPressed: onPressed,
              child: Text(label))
          : FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
                padding: pad,
                shape: shape,
              ),
              onPressed: onPressed,
              icon: icon,
              label: Text(label)),
      _ => icon == null
          ? TextButton(
              style: TextButton.styleFrom(padding: pad, shape: shape),
              onPressed: onPressed,
              child: Text(label))
          : TextButton.icon(
              style: TextButton.styleFrom(padding: pad, shape: shape),
              onPressed: onPressed,
              icon: icon,
              label: Text(label)),
    };

    if (tip != null) button = Tooltip(message: tip, child: button);
    return button;
  }

  // ── Label ───────────────────────────────────────────────────────────

  Widget _renderLabel(GeoUiBlock label) {
    final rawText = label.getString('text') ?? label.name ?? '';
    final text = _tRequired(rawText);
    final style = label.getString('style');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: style == 'meta'
            ? Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                )
            : null,
      ),
    );
  }
}

/// Convenience: render a GeoUI screen as a dialog.
Future<void> showGeoUiDialog({
  required BuildContext context,
  required GeoUiBlock screen,
  required GeoUiBindings bindings,
  GeoUiActionCallback? onAction,
}) {
  final cs = Theme.of(context).colorScheme;

  return showDialog(
    context: context,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      backgroundColor: cs.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 600),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      screen.name ?? tr('common.settings'),
                      style: Theme.of(ctx).textTheme.headlineSmall,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      onAction?.call('cancel');
                      Navigator.of(ctx).pop();
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // Content
            Flexible(
              child: GeoUiScreenRenderer(
                screen: screen,
                bindings: bindings,
                onAction: (action) {
                  onAction?.call(action);
                  if (action == 'cancel' || action == 'save') {
                    Navigator.of(ctx).pop();
                  }
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Whitelist of Material icon names wapps may reference in their
/// `.ui.json` (menu trigger icons, header-action icons, …). Anything
/// outside the list falls back to `Icons.menu` so wapps can't reach
/// into arbitrary Material icons by surprise. Top-level so both the
/// renderer and any host AppBar hoisting share one mapping.
/// Whether [name] is a name geoUiResolveIcon knows, rather than one it
/// would silently render as the hamburger (wapps.md 3.4).
bool geoUiHasIcon(String name) =>
    name.isNotEmpty && (name == 'menu' || geoUiResolveIcon(name) != Icons.menu);

IconData geoUiResolveIcon(String name) {
  switch (name) {
    case 'menu':
      return Icons.menu;
    // Kinds of place (a check-in point's tag:, a list of places): any
    // wapp naming a place by its kind.
    case 'work':
      return Icons.work;
    case 'business':
      return Icons.business;
    case 'school':
      return Icons.school;
    case 'local_library':
      return Icons.local_library;
    case 'local_cafe':
      return Icons.local_cafe;
    case 'restaurant':
      return Icons.restaurant;
    case 'local_bar':
      return Icons.local_bar;
    case 'bakery_dining':
      return Icons.bakery_dining;
    case 'shopping_bag':
      return Icons.shopping_bag;
    case 'local_mall':
      return Icons.local_mall;
    case 'local_pharmacy':
      return Icons.local_pharmacy;
    case 'local_hospital':
      return Icons.local_hospital;
    case 'fitness_center':
      return Icons.fitness_center;
    case 'pool':
      return Icons.pool;
    case 'sports_soccer':
      return Icons.sports_soccer;
    case 'stadium':
      return Icons.stadium;
    case 'park':
      return Icons.park;
    case 'yard':
      return Icons.yard;
    case 'beach_access':
      return Icons.beach_access;
    case 'cabin':
      return Icons.cabin;
    case 'forest':
      return Icons.forest;
    case 'agriculture':
      return Icons.agriculture;
    case 'hotel':
      return Icons.hotel;
    case 'museum':
      return Icons.museum;
    case 'palette':
      return Icons.palette;
    case 'theater_comedy':
      return Icons.theater_comedy;
    case 'church':
      return Icons.church;
    case 'account_balance':
      return Icons.account_balance;
    case 'local_post_office':
      return Icons.local_post_office;
    case 'local_police':
      return Icons.local_police;
    case 'local_fire_department':
      return Icons.local_fire_department;
    case 'train':
      return Icons.train;
    case 'subway':
      return Icons.subway;
    case 'tram':
      return Icons.tram;
    case 'directions_bus':
      return Icons.directions_bus;
    case 'directions_car':
      return Icons.directions_car;
    case 'directions_boat':
      return Icons.directions_boat;
    case 'directions_ferry':
      return Icons.directions_ferry;
    case 'flight':
      return Icons.flight;
    case 'local_airport':
      return Icons.local_airport;
    case 'anchor':
      return Icons.anchor;
    case 'directions_bike':
      return Icons.directions_bike;
    case 'local_parking':
      return Icons.local_parking;
    case 'local_gas_station':
      return Icons.local_gas_station;
    case 'groups':
      return Icons.groups;
    case 'handyman':
      return Icons.handyman;
    case 'festival':
      return Icons.festival;
    case 'place':
      return Icons.place;
    // Stations and their setup (the Firmwares wapp), plus a few every
    // settings screen wants.
    case 'wifi':
      return Icons.wifi;
    case 'bluetooth':
      return Icons.bluetooth;
    case 'system_update':
      return Icons.system_update;
    case 'check_circle':
      return Icons.check_circle_outline;
    case 'key':
      return Icons.key;
    case 'memory':
      return Icons.memory;
    case 'usb':
      return Icons.usb;
    case 'monitor_heart':
      return Icons.monitor_heart;
    case 'developer_board':
      return Icons.developer_board;
    case 'how_to_reg':
      return Icons.how_to_reg;
    case 'power':
      return Icons.power_settings_new;
    case 'label':
      return Icons.label;
    case 'schedule':
      return Icons.schedule;
    case 'bug_report':
      return Icons.bug_report;
    case 'router':
      return Icons.router;
    case 'history':
      return Icons.history;
    case 'undo':
      return Icons.undo;
    case 'more_vert':
      return Icons.more_vert;
    case 'more_horiz':
      return Icons.more_horiz;
    case 'settings':
      return Icons.settings;
    case 'add':
      return Icons.add;
    case 'edit':
      return Icons.edit;
    case 'tune':
      return Icons.tune;
    case 'filter_list':
      return Icons.filter_list;
    case 'sort':
      return Icons.sort;
    case 'apps':
      return Icons.apps;
    case 'refresh':
      return Icons.refresh;
    case 'bell':
    case 'notifications':
      return Icons.notifications_none;
    case 'thumb_up':
      return Icons.thumb_up_outlined;
    case 'thumb_down':
      return Icons.thumb_down_outlined;
    case 'search':
      return Icons.search;
    case 'share':
      return Icons.share;
    case 'save':
      return Icons.save;
    case 'delete':
      return Icons.delete;
    case 'info':
      return Icons.info_outline;
    case 'link':
      return Icons.link;
    case 'content_copy':
    case 'copy':
      return Icons.content_copy;
    case 'help':
      return Icons.help_outline;
    case 'download':
      return Icons.download;
    case 'upload':
      return Icons.upload;
    case 'play':
      return Icons.play_arrow;
    case 'pause':
      return Icons.pause;
    // A program rather than a person or a machine (an X2 bot).
    case 'smart_toy':
      return Icons.smart_toy_outlined;
    // A script: its source, and building it.
    case 'code':
      return Icons.code;
    case 'build':
      return Icons.build_outlined;
    // Score-card glyphs (a stats tile's `icon`).
    case 'send':
      return Icons.send_rounded;
    case 'help_outline':
      return Icons.help_outline;
    case 'psychology':
      return Icons.psychology_outlined;
    case 'error':
      return Icons.error_outline;
    case 'timer':
      return Icons.timer_outlined;
    case 'bolt':
      return Icons.bolt;
    case 'restart_alt':
      return Icons.restart_alt;
    case 'forum':
      return Icons.forum_outlined;
    case 'stop':
      return Icons.stop;
    case 'open':
      return Icons.folder_open;
    case 'folder':
      return Icons.folder;
    // Mail (the Emails wapp, and any wapp that files messages).
    case 'reply':
      return Icons.reply;
    case 'forward':
      return Icons.forward;
    case 'inbox':
      return Icons.inbox_outlined;
    case 'outbox':
      return Icons.outbox_outlined;
    case 'sent':
      return Icons.send_outlined;
    case 'spam':
      return Icons.report_outlined;
    case 'move':
      return Icons.drive_file_move_outline;
    case 'attachment':
      return Icons.attach_file;
    case 'mark_read':
    case 'drafts':
      return Icons.drafts_outlined;
    case 'folder_delete':
      return Icons.folder_delete_outlined;
    case 'delete_forever':
      return Icons.delete_forever_outlined;
    case 'mark_unread':
      return Icons.mark_email_unread_outlined;
    case 'alternate_email':
      return Icons.alternate_email;
    case 'folder_shared':
      return Icons.folder_shared;
    case 'create_new_folder':
      return Icons.create_new_folder;
    case 'file':
    case 'description':
    case 'insert_drive_file':
      return Icons.insert_drive_file;
    // File types a browser needs in order to be readable at a glance.
    case 'image':
      return Icons.image_outlined;
    case 'picture_as_pdf':
      return Icons.picture_as_pdf;
    case 'archive':
      return Icons.folder_zip_outlined;
    // A packet spool is not a zip file: the Archiver's own tabs need four
    // icons that differ at a glance, and an unknown name here falls back to
    // the hamburger -- which is how three of its four tabs came to wear the
    // same one.
    case 'inventory_2':
    case 'spool':
      return Icons.inventory_2_outlined;
    case 'hub':
      return Icons.hub_outlined;
    case 'cloud_upload':
      return Icons.cloud_upload_outlined;
    case 'apk':
    case 'android':
      return Icons.android;
    case 'list':
      return Icons.list;
    case 'category':
      return Icons.category;
    case 'close':
      return Icons.close;
    case 'check':
      return Icons.check;
    case 'star':
      return Icons.star_outline;
    case 'favorite':
      return Icons.favorite_border;
    case 'person_add':
      return Icons.person_add_alt_1;
    // An open group's name (#PICNIC) in a people list: it fell through to
    // the default and wore the menu icon.
    case 'tag':
      return Icons.tag;
    case 'group_add':
      return Icons.group_add_outlined;
    case 'person_remove':
      return Icons.person_remove_alt_1;
    case 'block':
      return Icons.block;
    case 'radar':
    case 'nearby':
      return Icons.radar;
    case 'home':
      return Icons.home_outlined;
    case 'mail':
    case 'messages':
      return Icons.mail_outline;
    case 'map':
      return Icons.map_outlined;
    case 'people':
    case 'follows':
      return Icons.people_outline;
    case 'chat':
    case 'geochat':
      return Icons.forum_outlined;
    // Unmapped names fall through to Icons.menu, and these three are what a
    // chat row asks for by default — so every person, channel and world
    // channel in the Search results, the New chat picker and the room rail
    // was drawn as a hamburger.
    case 'person':
      return Icons.person_outline;
    case 'campaign':
      return Icons.campaign_outlined;
    case 'public':
    case 'globe':
      return Icons.public;
    case 'cell_tower':
      return Icons.cell_tower;
    case 'visibility':
      return Icons.visibility;
    case 'visibility_off':
      return Icons.visibility_off;
    // Ordering a list by hand (the Homepage's sections), and the page itself.
    case 'arrow_upward':
      return Icons.arrow_upward;
    case 'arrow_back':
      return Icons.arrow_back;
    case 'logout':
      return Icons.logout;
    case 'arrow_downward':
      return Icons.arrow_downward;
    case 'article':
      return Icons.article_outlined;
    case 'menu_book':
      return Icons.menu_book_outlined;
    case 'open_in_new':
      return Icons.open_in_new;
    case 'bar_chart':
      return Icons.bar_chart;
    case 'insights':
      return Icons.insights;
    case 'lock_open':
      return Icons.lock_open_outlined;
    case 'lock':
      return Icons.lock_outline;
    case 'upgrade':
    case 'update':
      return Icons.upgrade;
    case 'cloud':
      return Icons.cloud_outlined;
    case 'storefront':
    case 'store':
      return Icons.storefront_outlined;
    case 'grid_view':
    case 'grid':
      return Icons.grid_view;
    case 'view_list':
      return Icons.view_list;
    case 'library_music':
    case 'music':
    case 'queue_music':
      return Icons.library_music;
    case 'photo_library':
      return Icons.photo_library;
    case 'add_photo_alternate':
      return Icons.add_photo_alternate;
    case 'library_add':
      return Icons.library_add;
    case 'note_add':
      return Icons.note_add;
    case 'smartphone':
      return Icons.smartphone;
    case 'devices':
      return Icons.devices;
    case 'warning':
      return Icons.warning_amber;
    case 'storage':
      return Icons.storage;
    case 'dns':
      return Icons.dns;
    case 'image_search':
      return Icons.image_search;
    case 'toggle_on':
      return Icons.toggle_on;
    case 'toggle_off':
      return Icons.toggle_off;
    case 'hourglass_empty':
      return Icons.hourglass_empty;
    case 'audiotrack':
    case 'music_note':
    case 'audio':
      return Icons.music_note;
    case 'movie':
    case 'film':
    case 'video':
    case 'movie_outlined':
      return Icons.movie_outlined;
    case 'radio':
      return Icons.radio;
    case 'skip_next':
      return Icons.skip_next;
    case 'skip_previous':
      return Icons.skip_previous;
    case 'shuffle':
      return Icons.shuffle;
    case 'repeat':
      return Icons.repeat;
    default:
      return Icons.menu;
  }
}
