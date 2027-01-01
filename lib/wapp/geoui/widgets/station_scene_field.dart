/*
 * StationSceneField -- `$type:"terminal"` with `"scenes": true`: a wapp played
 * on the main station with pictures and buttons. It draws the page a
 * StationScreen holds (SceneField) and hands it what is tapped; the back of
 * the system goes one page back where the page says there is one.
 *
 * Nothing here waits for the network: before the first page it says what it
 * is waiting for, and after that the page shown last stays with a note on it.
 */
import 'package:flutter/material.dart';

import '../../../services/i18n/core_i18n.dart';
import '../../station_screen.dart';
import 'scene_field.dart';
import 'terminal_field.dart';

class StationSceneField extends StatefulWidget {
  const StationSceneField({super.key, required this.link, required this.iconFor, this.loadAsset});
  final StationScreen link;
  final IconData Function(String name) iconFor;
  final Future<String?> Function(String path)? loadAsset;

  @override
  State<StationSceneField> createState() => _StationSceneFieldState();
}

class _StationSceneFieldState extends State<StationSceneField> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A station that knows no pages folds its first words to this width, and
      // they are shown as they came.
      final width = context.size?.width ?? 0;
      widget.link.fit(width > 0 ? TerminalField.fitIn(width).cols : 80, 24);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.link,
        builder: (context, _) {
          final link = widget.link, page = link.scene;
          // A station from before there were pages: its text, as a terminal.
          if (page == null && link.state == 'open' && link.screen.text.trim().isNotEmpty) {
            return TerminalField(link: link);
          }
          final note = switch (link.state) {
            'open' => '',
            'connecting' || 'closed' => tr('wapp_host.terminal.connecting', {'station': link.station}),
            'ended' => tr('wapp_host.terminal.ended'),
            'refused' => link.why,
            _ => tr('wapp_host.terminal.offline', {'station': link.station}),
          };
          final busy = link.state == 'connecting' || link.state == 'closed';
          final back = '${page?['back'] ?? ''}';
          return PopScope(
            canPop: back.isEmpty || link.state != 'open' || link.waiting,
            onPopInvokedWithResult: (gone, _) {
              if (!gone) link.tap(back);
            },
            child: page == null
                ? _first(note, busy)
                : Column(children: [
                    if (note.isNotEmpty) _note(note, busy),
                    if (link.lastSaidTo.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                        child: Text(
                            tr(link.lastSaidWaits ? 'wapp_host.terminal.sent_waits' : 'wapp_host.terminal.sent',
                                {'to': link.lastSaidTo}),
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                    Expanded(
                      child: SceneField(
                        value: page,
                        // Out of reach a tap asks the station again; it is not for the page.
                        waiting: link.waiting || busy,
                        iconFor: widget.iconFor,
                        loadAsset: widget.loadAsset,
                        onTap: (id, n) => link.tap(n == null ? id : '$n'),
                        onWords: (_, words) => link.tap(words),
                      ),
                    ),
                  ]),
          );
        },
      );

  Widget _again() => FilledButton.tonal(
      onPressed: () => widget.link.type('\r'), child: Text(tr('wapp_host.terminal.again')));

  Widget _first(String note, bool busy) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (busy || note.isEmpty) const CircularProgressIndicator(),
            const SizedBox(height: 18),
            Text(note, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyLarge),
            if (!busy && note.isNotEmpty) ...[const SizedBox(height: 18), _again()],
          ]),
        ),
      );

  Widget _note(String note, bool busy) {
    final cs = Theme.of(context).colorScheme;
    return ColoredBox(
      color: cs.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          if (busy)
            const Padding(
              padding: EdgeInsets.only(right: 12),
              child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          Expanded(child: Text(note)),
          if (!busy) _again(),
        ]),
      ),
    );
  }
}
