import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'dart:io';

import 'package:xprs/services/i18n/core_i18n.dart';
import 'package:xprs/services/i18n/i18n_context.dart';
import 'package:xprs/util/time_ago.dart';
import 'package:xprs/wapp/geoui/widgets/activity_feed.dart' show activityTimeLabel;

void main() {
  final now = DateTime(2026, 7, 12, 12, 0);

  test('the boundaries read the way a person would say them', () {
    expect(timeAgo(now.subtract(const Duration(seconds: 10)), now: now),
        'just now');
    expect(timeAgo(now.subtract(const Duration(seconds: 50)), now: now),
        'just now', reason: 'never "0 minutes ago"');
    expect(timeAgo(now.subtract(const Duration(minutes: 1)), now: now),
        '1 minute ago');
    expect(timeAgo(now.subtract(const Duration(minutes: 19)), now: now),
        '19 minutes ago');
    expect(timeAgo(now.subtract(const Duration(hours: 1)), now: now),
        '1 hour ago');
    expect(timeAgo(now.subtract(const Duration(hours: 3)), now: now),
        '3 hours ago');
    expect(timeAgo(now.subtract(const Duration(days: 1)), now: now),
        'yesterday');
    expect(timeAgo(DateTime(2026, 6, 26), now: now), 'Jun 26');
    expect(timeAgo(DateTime(2024, 6, 26), now: now), 'Jun 26 2024',
        reason: 'a different year needs the year, or it reads as this year');
  });

  test('a future timestamp (a peer with a bad clock) never says "in 3 hours"', () {
    expect(timeAgo(now.add(const Duration(hours: 3)), now: now), 'now');
  });

  test('activityTimeLabel still falls back to the wapp clock string with no epoch',
      () {
    expect(activityTimeLabel({'time': '14:03'}), '14:03');
  });

  test('activityTimeLabel uses the shared wording when it has an epoch', () {
    final t = DateTime.now().subtract(const Duration(minutes: 19));
    expect(activityTimeLabel({'t': t.millisecondsSinceEpoch, 'time': '14:03'}),
        '19 minutes ago');
  });
  // 2026-12-07: the Location page read "Obtido do GPS just now". Kept last:
  // installing tables makes them live for every test after this one.
  Map<String, String> table(String lang) {
    final j = jsonDecode(File('assets/lang/$lang/common.json').readAsStringSync())
        as Map;
    return {
      for (final e in j.entries)
        if (e.value is String) e.key as String: e.value as String
    };
  }

  test('with the tables loaded it is said in the person\'s language', () {
    String at(Duration d) => timeAgo(now.subtract(d), now: now);
    CoreI18n.instance.installForTest(
        I18nContext(locale: 'en', primary: table('en'), fallback: const {}));
    expect(at(const Duration(seconds: 10)), 'just now',
        reason: 'the English table says what the fallback says');
    expect(at(const Duration(minutes: 1)), '1 minute ago');
    expect(at(const Duration(hours: 3)), '3 hours ago');
    expect(timeAgo(DateTime(2024, 6, 26), now: now), 'Jun 26 2024');

    CoreI18n.instance.installForTest(I18nContext(
        locale: 'pt', primary: table('pt'), fallback: table('en')));
    expect(at(const Duration(seconds: 10)), 'agora mesmo');
    expect(at(const Duration(minutes: 19)), 'há 19 minutos');
    expect(at(const Duration(hours: 1)), 'há 1 hora');
    expect(at(const Duration(days: 1)), 'ontem');
    expect(timeAgo(DateTime(2026, 6, 26), now: now), '26 jun');
  });
}

