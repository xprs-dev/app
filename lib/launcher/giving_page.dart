/*
 * Giving files: when this device gives what it shares, and who waits for a yes
 * now. The rules and the answers are the core's (XprsGiving); this page shows
 * them, and its notification asks without opening the app.
 */
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xprs_core/src/platform/core_host.dart';
import 'package:xprs_core/src/services/files/giving.dart';
import 'package:xprs_core/src/services/notifications/notification.dart';

import '../services/i18n/core_i18n.dart';
import 'package:xprs_core/src/services/i18n/format.dart';
import '../services/notification_service.dart';

class GivingPage extends StatefulWidget {
  const GivingPage({super.key});

  /// The notification source a request is raised under; a tap opens this page.
  static const String target = 'host:giving';

  @override
  State<GivingPage> createState() => _GivingPageState();
}

/// Raises one notification for each new request, with its two answers, and
/// takes it back when the request is over. Called once at boot.
void askTheOwnerToGive() {
  final shown = <String, String>{}; // the request -> its notification
  XprsGiving.instance.changes.listen((asks) {
    for (final a in asks) {
      if (shown.containsKey(a.key)) continue;
      final tag = shown[a.key] =
          'giving:${a.key}:${DateTime.now().millisecondsSinceEpoch}';
      CoreHost.notify(XprsNotification(
        level: NotificationLevel.info,
        title: tr('giving.ask.title'),
        body: _asked(a),
        source: GivingPage.target,
        tag: tag,
        scope: NotificationScope.both,
        actions: {
          'yes': tr('giving.allow'),
          'no': tr('giving.refuse'),
        },
        onAct: (act) =>
            XprsGiving.instance.answer(a.key, yes: act == 'yes'),
      ));
    }
    final open = {for (final a in asks) a.key};
    for (final k in shown.keys.toList()) {
      if (!open.contains(k)) {
        NotificationService.instance.markSeenById(shown.remove(k)!);
      }
    }
  });
}

String _asked(GiveAsk a) => tr(
        a.bytes > 0 ? 'giving.ask.body' : 'giving.ask.body.nosize', {
      'who': NotificationService.senderOf?.call(a.who)?.name ?? a.who,
      'name': a.name,
      'size': trBytes(a.bytes),
      'when': tr('giving.on.${a.when.name}'),
    });

class _GivingPageState extends State<GivingPage> {
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = XprsGiving.instance.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationTargetView(
      source: GivingPage.target, child: _page(context));

  Widget _page(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final g = XprsGiving.instance;
    Widget header(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
          child: Text(s,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: cs.primary, fontWeight: FontWeight.w600)),
        );
    Widget card(Widget child) => Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: cs.outlineVariant.withAlpha(80)),
          ),
          color: cs.surfaceContainerLow,
          child: child,
        );
    return Scaffold(
      appBar: AppBar(title: Text(tr('giving.title'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          if (g.asks.isNotEmpty) header(tr('giving.waiting')),
          for (final a in g.asks)
            card(Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_asked(a)),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    FilledButton(
                      onPressed: () => g.answer(a.key, yes: true),
                      child: Text(tr('giving.allow')),
                    ),
                    TextButton(
                      onPressed: () => g.answer(a.key, yes: false),
                      child: Text(tr('giving.refuse')),
                    ),
                  ]),
                ],
              ),
            )),
          header(tr('giving.when')),
          card(Column(children: [
            ListTile(
              leading: const Icon(Icons.power),
              title: Text(tr('giving.on.powerWifi.title')),
              subtitle: Text(tr('giving.rule.always')),
            ),
            for (final w in GiveWhen.values)
              ListTile(
                leading: Icon(switch (w) {
                  GiveWhen.batteryWifi => Icons.wifi,
                  GiveWhen.batteryCellular => Icons.signal_cellular_alt,
                  GiveWhen.powerCellular => Icons.electrical_services,
                }),
                title: Text(tr('giving.on.${w.name}.title')),
                subtitle: DropdownButton<GiveRule>(
                  value: g.ruleOf(w),
                  isExpanded: true,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final r in GiveRule.values)
                      DropdownMenuItem(
                          value: r, child: Text(tr('giving.rule.${r.name}'))),
                  ],
                  onChanged: (r) {
                    if (r != null) setState(() => g.setRule(w, r));
                  },
                ),
              ),
            const SizedBox(height: 8),
          ])),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
            child: Text(tr('giving.why'),
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
          ),
        ],
      ),
    );
  }
}
