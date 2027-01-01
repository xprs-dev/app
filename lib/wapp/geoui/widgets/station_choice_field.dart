/*
 * StationChoiceField -- `$type:"station"`: where a wapp played on a station
 * (the `terminal` field named in `for`) is played. The main station, those the
 * person added, and a way to add one; what is chosen is used at once.
 *
 * The core keeps the choice (StationTextClient.choose). Nothing is asked of a
 * station for this list: only the chosen one says how it is, because the
 * screen that plays there knows.
 */
import 'package:flutter/material.dart';
import 'package:xprs_core/src/services/terminal/station_text_client.dart';

import '../../../services/i18n/core_i18n.dart';
import '../../station_screen.dart';

class StationChoiceField extends StatelessWidget {
  const StationChoiceField({super.key, required this.link});
  final StationScreen link;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: link,
        builder: (context, _) {
          final theme = Theme.of(context);
          final main = StationTextClient.mainStation();
          final own = [
            for (final s in StationTextClient.stationsAdded(link.wapp))
              if (s != main) s
          ];
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(tr('wapp_host.station.note'), style: theme.textTheme.bodyMedium),
            ),
            RadioGroup<String>(
              groupValue: link.station,
              onChanged: (s) => link.playOn(s ?? ''),
              child: Column(children: [
                _row(main, tr('wapp_host.station.default')),
                for (final s in own)
                  _row(s, tr('wapp_host.station.own'),
                      remove: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        tooltip: tr('wapp_host.station.remove', {'station': s}),
                        onPressed: () => link.forget(s),
                      )),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.add),
                label: Text(tr('wapp_host.station.add')),
                onPressed: () => _add(context),
              ),
            ),
          ]);
        },
      );

  Widget _row(String station, String what, {Widget? remove}) {
    final how = station == link.station ? _how() : '';
    return RadioListTile<String>(
      value: station,
      title: Text(station),
      subtitle: Text(how.isEmpty ? what : '$what\n$how'),
      secondary: remove,
    );
  }

  /// How the chosen one is, when it was asked.
  String _how() => switch (link.state) {
        'open' => tr('wapp_host.station.connected'),
        'connecting' => tr('wapp_host.terminal.connecting', {'station': link.station}),
        'offline' => tr('wapp_host.terminal.offline', {'station': link.station}),
        'refused' => link.why,
        _ => '',
      };

  Future<void> _add(BuildContext context) async {
    final box = TextEditingController();
    String? wrong;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        void save() {
          if (StationTextClient.isStation(box.text) && link.playOn(box.text)) {
            Navigator.of(ctx).pop();
          } else {
            set(() => wrong = tr('settings.main_station.invalid'));
          }
        }

        return AlertDialog(
          title: Text(tr('wapp_host.station.add')),
          content: TextField(
            controller: box,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              labelText: tr('wapp_host.station.callsign'),
              errorText: wrong,
              errorMaxLines: 3,
            ),
            onSubmitted: (_) => save(),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(), child: Text(tr('common.cancel'))),
            FilledButton(onPressed: save, child: Text(tr('common.add'))),
          ],
        );
      }),
    );
  }
}
