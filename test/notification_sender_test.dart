/// A notification of somebody's words names them as people know them and
/// carries their picture: a Telegram chat's number told nobody anything.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:xprs/services/announced_tags_store.dart';
import 'package:xprs/services/notification_service.dart';

void main() {
  setUp(() {
    NotificationService.instance.reset();
    AnnouncedTagsStore.instance.reset();
    AnnouncedTagsStore.instance.markLoadedForTest();
    NotificationService.senderOf = (c) => c == 'TG555666777'
        ? (name: 'TG:Bob Smith', picture: Uint8List.fromList([1, 2, 3]))
        : c == 'TG19315837G'
            ? (name: 'TG:Escola de radio', picture: null)
            : null;
  });
  tearDown(() => NotificationService.senderOf = null);

  test('a direct message is titled with the name and carries the picture',
      () {
    NotificationService.instance.show(XprsNotification(
        level: NotificationLevel.info,
        title: 'TG555666777',
        body: 'hello there',
        source: 'wapp:chat',
        tag: 'chat:TG555666777:a1',
        from: 'TG555666777'));
    final n = NotificationService.instance.history.single;
    expect(n.title, 'TG:Bob Smith');
    expect(n.body, 'hello there');
    expect(n.picture, [1, 2, 3]);
  });

  test("a room's line names its author; words naming them stay as written",
      () {
    NotificationService.instance.show(XprsNotification(
        level: NotificationLevel.info,
        title: '#LISBOA',
        body: 'TG555666777: TG555666777 is my number',
        source: 'wapp:chat',
        tag: 'chat:#LISBOA:a2',
        from: 'TG555666777'));
    final n = NotificationService.instance.history.single;
    expect(n.title, '#LISBOA');
    expect(n.body, 'TG:Bob Smith: TG555666777 is my number');
  });

  test('nobody known: shown as it came', () {
    NotificationService.instance.show(XprsNotification(
        level: NotificationLevel.info,
        title: 'X1ABCD',
        body: 'hi',
        source: 'wapp:chat',
        tag: 'chat:X1ABCD:a3',
        from: 'X1ABCD'));
    final n = NotificationService.instance.history.single;
    expect(n.title, 'X1ABCD');
    expect(n.picture, isNull);
  });
}
