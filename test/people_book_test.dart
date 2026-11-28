import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/people/people_book.dart';

void main() {
  late Directory dir;
  late String path;
  var n = 0;
  var clock = 1000;

  PeopleBook book() => PeopleBook(
        pathOf: () => path,
        makeKey: () {
          n += 1;
          final c = 'X1T${n.toString().padLeft(3, '0')}';
          return (npub: 'npub1$c', nsec: 'nsec1$c', callsign: c);
        },
        nowMs: () => clock += 10,
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('people_book_');
    path = '${dir.path}/data/people_book.zx';
    n = 0;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a person met under an MT node gets an X1 of their own, and a '
      'nickname is found by either', () {
    final b = book();
    final p = b.create(knownAs: 'mt1a2b3c4d')!;
    expect(p.id, 'X1T001');
    expect(p.ids, ['MT1A2B3C4D']);
    p.nick = '  Rui - Porto repeater ';
    b.save(p);
    expect(b.nickFor('MT1A2B3C4D'), 'Rui - Porto repeater');
    expect(b.nickFor('mt1a2b3c4d'), 'Rui - Porto repeater');
    expect(b.nickFor('X1T001'), 'Rui - Porto repeater');
    expect(b.nickFor('X1NONE'), isNull);
    // Asked again for the same ID: the same person, no second record.
    expect(b.create(knownAs: 'MT1A2B3C4D')!.id, 'X1T001');
  });

  test('everything written survives a reopen', () {
    final b = book();
    final p = b.create(knownAs: 'X1NRRD')!
      ..nick = 'Nuno'
      ..note = 'radio club'
      ..place = const PersonPlace(41.5, -8.4, 3);
    p.tags.addAll(['club', 'Club', 'braga']);
    b.save(p);
    expect(p.tags, ['club', 'braga'], reason: 'one tag whatever its case');

    final again = book().of('X1NRRD')!;
    expect(again.nick, 'Nuno');
    expect(again.note, 'radio club');
    expect(again.tags, ['club', 'braga']);
    expect(again.place!.lat, 41.5);
    expect(again.place!.radiusKm, 3);
    expect(again.nsec, isNotEmpty, reason: 'the key behind our X1 is kept');
  });

  test('filtering by tag and searching', () {
    final b = book();
    final a = b.create(knownAs: 'MT00000001')!..nick = 'Ana';
    a.tags.add('family');
    b.save(a);
    final c = b.create(knownAs: 'MT00000002')!..nick = 'Carlos';
    c.tags.addAll(['club', 'family']);
    b.save(c);
    b.create(knownAs: 'X1ZZZZ');
    expect(b.people(tag: 'FAMILY').map((p) => p.nick), ['Carlos', 'Ana']);
    expect(b.people(query: 'carl').single.nick, 'Carlos');
    expect(b.people(query: '0001').single.nick, 'Ana');
    expect(b.people().length, 3);
    expect(b.tags(), ['family', 'club']);
  });

  test('an ID somebody else in the book holds merges the two', () {
    final b = book();
    final heard = b.create(knownAs: 'MT0000AAAA')!..nick = 'the farm node';
    heard.tags.add('farm');
    b.save(heard);
    final xprs = b.create(knownAs: 'X1FARM')!..note = 'now on XPRS';
    b.save(xprs);
    expect(b.attach(xprs, 'MT0000AAAA'), isTrue);
    final p = b.of('MT0000AAAA')!;
    expect(p.id, xprs.id);
    expect(p.nick, 'the farm node');
    expect(p.tags, ['farm']);
    expect(p.note, 'now on XPRS');
    // The X1 we had made for the node still names the merged person.
    expect(b.of(heard.id)!.id, xprs.id);
    expect(book().people().length, 1, reason: 'the merged record is gone');
  });

  test('forgetting removes the person from the file', () {
    final b = book();
    final p = b.create(knownAs: 'X1GONE')!..nick = 'x';
    b.save(p);
    b.remove(p);
    expect(b.of('X1GONE'), isNull);
    expect(book().of('X1GONE'), isNull);
  });

  test('no profile: nothing to read and nothing created', () {
    final b = PeopleBook(pathOf: () => null);
    expect(b.available, isFalse);
    expect(b.create(knownAs: 'X1ABCD'), isNull);
    expect(b.nickFor('X1ABCD'), isNull);
  });

  test('every change bumps the revision a screen listens to', () {
    final b = book();
    final r0 = b.revision.value;
    final p = b.create()!;
    p.nick = 'a';
    b.save(p);
    expect(b.revision.value, r0 + 2);
  });
}
