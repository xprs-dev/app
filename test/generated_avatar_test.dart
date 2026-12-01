// The picture a callsign draws (generated_avatar.dart): the same every time,
// one look per kind of callsign, and for people four in ten a woman, four in
// ten a man, one in ten an animal and one in ten an off-grid symbol.

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/generated_avatar.dart';

/// [n] X1 callsigns, spread the way real ones are (base32-ish letters).
List<String> calls(String prefix, int n) {
  const a = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  return [
    for (var i = 0; i < n; i++)
      prefix +
          a[i % a.length] +
          a[(i ~/ 32) % a.length] +
          a[(i * 7 + 3) % a.length] +
          a[(i * 13 + 5) % a.length]
  ];
}

void main() {
  test('the same callsign draws the same picture, a different one another', () {
    expect(generatedAvatarSvg('X1WATT'), generatedAvatarSvg('X1WATT'));
    expect(generatedAvatarSvg('x1watt'), generatedAvatarSvg('X1WATT'));
    expect(generatedAvatarSvg('X1WATT-7'), generatedAvatarSvg('X1WATT'));
    // Faces vary in a dozen ways; the animals and symbols (one in five) have
    // fewer, so a few of those repeat.
    final all = calls('X1', 200).map(generatedAvatarSvg).toSet();
    expect(all.length, greaterThan(180), reason: 'callsigns look alike');
    final faces = calls('X1', 200).where((c) => personLook(c) == 'her' || personLook(c) == 'him').toList();
    expect(faces.map(generatedAvatarSvg).toSet().length, greaterThan(faces.length * .97));
  });

  test('the kind of callsign decides what is drawn', () {
    expect(avatarKind('X1WATT'), AvatarKind.person);
    expect(avatarKind('X2NEWS'), AvatarKind.bot);
    expect(avatarKind('X3PTZM'), AvatarKind.station);
    expect(avatarKind('X4PUMP'), AvatarKind.device);
    expect(avatarKind('X5PSFY'), AvatarKind.group);
    expect(avatarKind('#X5PSFY'), AvatarKind.group);
    expect(avatarKind('X6MAPS'), AvatarKind.collection);
    expect(avatarKind('#lisboa'), AvatarKind.openGroup);
    expect(avatarKind('#DEV (global)'), AvatarKind.openGroup);
    expect(avatarKind('Ana'), AvatarKind.person);
    // A group's room and its callsign wear the same picture.
    expect(generatedAvatarSvg('#X5PSFY'), generatedAvatarSvg('X5PSFY'));
    // An open room by its name, whatever the case or the scope tag.
    expect(generatedAvatarSvg('#Lisboa (global)'), generatedAvatarSvg('#lisboa'));
  });

  test('people: four in ten her, four in ten him, one in ten each animal and symbol', () {
    final n = <String, int>{};
    for (final c in calls('X1', 4000)) {
      n.update(personLook(c), (v) => v + 1, ifAbsent: () => 1);
    }
    expect(n['her']! / 4000, closeTo(.4, .03));
    expect(n['him']! / 4000, closeTo(.4, .03));
    expect(n['animal']! / 4000, closeTo(.1, .02));
    expect(n['symbol']! / 4000, closeTo(.1, .02));
  });

  test('every picture is one SVG with no background', () {
    for (final c in [
      ...calls('X1', 40), ...calls('X2', 10), ...calls('X3', 10), ...calls('X4', 10),
      ...calls('X5', 10), ...calls('X6', 10), '#lisboa', '#mesh',
    ]) {
      final s = generatedAvatarSvg(c, name: 'Maps');
      expect(s.startsWith('<svg'), isTrue, reason: c);
      expect(s.endsWith('</svg>'), isTrue, reason: c);
      expect(s.contains('<svg', 1), isFalse, reason: c);
    }
  });

  test('a collection writes its name on the label, escaped', () {
    expect(generatedAvatarSvg('X6MAPS', name: 'Maps'), contains('>Maps</text>'));
    expect(generatedAvatarSvg('X6MAPS'), contains('>X6MAPS</text>'));
    expect(generatedAvatarSvg('X6MAPS', name: 'A<b>'), contains('A&lt;b&gt;'));
    expect(generatedAvatarSvg('X6MAPS', name: 'Maps (X6MAPS)'), contains('>Maps</text>'));
  });

  testWidgets('it draws as a widget at any size', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Row(children: [
        GeneratedAvatar(seed: 'X1WATT', size: 30),
        GeneratedAvatar(seed: '#X5PSFY', size: 48),
        GeneratedAvatar(seed: 'X3PTZM', size: 64),
        GeneratedAvatar(seed: 'X6MAPS', size: 64, name: 'Maps'),
      ]),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(SvgPicture), findsNWidgets(4));
    expect(tester.takeException(), isNull);
  });
}
