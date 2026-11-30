/*
 * A bot's figures (BotUsage, lib/wapp/bot_runner.dart): what each card on
 * the bot's page opens is counted here, kept across restarts, and handed to
 * the Bots wapp small however many people wrote.
 *
 *   flutter test test/bot_usage_test.dart
 */
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/bot_runner.dart';

void main() {
  test('messages, answers, writers, runs and errors are each counted', () {
    final u = BotUsage()
      ..heard('X1ANA0', 'hello')
      ..heard('X1ANA0', '/status')
      ..heard('X1BEA0', 'hi')
      ..said('X1ANA0', 'Hello Ana')
      ..ran(3)
      ..ran(60)
      ..ran(1500)
      ..failed('Runtime error in on_message: out of bounds memory access');
    final v = u.view();
    expect(v['inToday'], 3);
    expect(v['outToday'], 1);
    expect((v['answers'] as List).single, containsPair('to', 'X1ANA0'));
    expect((v['answers'] as List).single, containsPair('text', 'Hello Ana'));
    expect(v['peopleN'], 2);
    expect(v['peopleTodayN'], 2);
    final who = (v['who'] as List).cast<Map<String, dynamic>>();
    expect(who.map((w) => w['c']), ['X1BEA0', 'X1ANA0'], reason: 'the most recent writer first');
    expect(who.last['n'], 2);
    expect(v['runs'], [1, 0, 1, 0, 1]);
    expect(v['worstMs'], 1500);
    expect(v['worstAt'], greaterThan(0));
    expect(v['errors'], 1);
    expect(v['errorsToday'], 1);
    expect((v['errorLog'] as List).single['text'], contains('out of bounds'));
  });

  test('a writer heard again moves to the front; the oldest go past the limit', () {
    final u = BotUsage();
    for (var i = 0; i < BotUsage.whoMax + 5; i++) {
      u.heard('X1${i.toString().padLeft(4, '0')}', 'x');
    }
    u.heard('X10005', 'again');
    expect(u.who.length, BotUsage.whoMax);
    expect(u.who.containsKey('X10000'), isFalse);
    expect(u.who.keys.last, 'X10005');
    final v = u.view(n: 3);
    expect((v['who'] as List).first['c'], 'X10005');
    expect((v['who'] as List).length, 3);
    expect(v['people'], isEmpty, reason: 'only the count travels');
    expect(v['peopleN'], BotUsage.whoMax + 5);
  });

  test('kept across a restart', () {
    final u = BotUsage()
      ..heard('X1ANA0', 'hello')
      ..said('X1ANA0', 'hi')
      ..ran(20)
      ..failed('boom')
      ..stops = 1
      ..startedAt = 100
      ..builtAt = 90;
    final back = BotUsage.fromJson(
        jsonDecode(jsonEncode(u.toJson())) as Map<String, dynamic>);
    expect(back.toJson(), u.toJson());
  });

  test('figures from before the panels still load', () {
    final old = BotUsage.fromJson({
      'in': 4,
      'out': 2,
      'week': [1, 2, 3],
      'recent': [
        {'ts': 1, 'from': 'X1ANA0', 'text': 'hi'}
      ],
    });
    expect(old.packetsIn, 4);
    expect(old.week, [1, 2, 3, 0, 0, 0, 0]);
    expect(old.weekOut, List.filled(7, 0));
    expect(old.runs, List.filled(5, 0));
    expect(old.who, isEmpty);
  });

  test('writers from before are listed, never as new', () {
    final u = BotUsage.fromJson({
      'people': ['X1OLD0', 'X1ANA0'],
      'who': {
        'X1ANA0': [2, 100, 200]
      },
    });
    expect(u.who['X1OLD0'], [0, 0, 0]);
    expect(u.who['X1ANA0'], [2, 100, 200]);
    expect(u.who.keys.last, 'X1ANA0', reason: 'the ones with no date are the oldest');
    u.heard('X1OLD0', 'back again');
    expect(u.who['X1OLD0']![0], 1);
    expect(u.who['X1OLD0']![1], 0, reason: 'first seen unknown, not today');
    u.heard('X1NEW0', 'hi');
    expect(u.who['X1NEW0']![1], greaterThan(0));
  });
}
