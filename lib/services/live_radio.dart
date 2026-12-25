/*
 * live_radio -- somebody is playing with the people around, right now.
 *
 * Our Bluetooth is built for a phone in a pocket: a packet gets a turn of
 * about a second on the air, and the next one up to a minute later. That is
 * right for a message, which is carried and asked for again, and wrong for an
 * exchange people sit in front of: measured on TANK2 (2026-12-25), under half
 * of its packets were heard within five seconds.
 *
 * So a page with such an exchange on the screen holds this, and the radio
 * (BleService) does two things while it is held: a packet stays on the air
 * until it is a dozen seconds old, and the scan listens at its most
 * attentive. It costs battery, so it ends with the page: a wapp asks with
 * `{"type":"page.live","on":true}` and the page lets go when it is closed or
 * covered. Which radio, and how, is not the page's business
 * (docs/architecture.md 3).
 */
import 'dart:async';

import 'package:flutter/foundation.dart';

class LiveRadio {
  LiveRadio._();
  static final LiveRadio instance = LiveRadio._();

  /// What the radio follows.
  final ValueNotifier<bool> on = ValueNotifier(false);

  final Set<String> _holders = {};
  Timer? _off;

  /// Letting go takes a moment: a scan mode change restarts the scan, and
  /// Android counts those (about five in thirty seconds), so a page closed
  /// and opened again must not cost two.
  static const Duration linger = Duration(seconds: 10);

  void hold(String who) {
    _holders.add(who);
    _off?.cancel();
    _off = null;
    on.value = true;
  }

  void release(String who) {
    if (!_holders.remove(who) || _holders.isNotEmpty) return;
    _off?.cancel();
    _off = Timer(linger, () {
      _off = null;
      if (_holders.isEmpty) on.value = false;
    });
  }
}
