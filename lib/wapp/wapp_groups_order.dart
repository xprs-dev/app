import '../services/xprs/xprs_group_act.dart' show xprsGroupNickShown;
import '../services/xprs/xprs_packet.dart';

/// The order `hal_xprs_groups` lists groups in: the groups this station
/// administers, then those it is in or invited to, then those it follows,
/// then every other group it heard of. A wapp keeps a few dozen (Chat: 160)
/// and a phone on a busy LAN hears acts of more groups than that; listed in
/// the order they were heard, the newest group -- the one just joined, or
/// the invitation waiting -- was the one cut (TANK2 knew 52, 2026-12-14).
/// Within a rank the order heard is kept.
///
/// A folder (10.2) ranks with the group it is in ([parentOf], the core's
/// tree): a member of a group is rarely on each folder's own roster, and a
/// group bridged from Telegram has one folder per topic, so its folders
/// were strangers' groups and fell off the end (Embaixada, 22 folders,
/// 2026-12-22).
List<String> wappGroupsOursFirst(
  Iterable<String> calls, {
  required bool Function(String call) admin,
  required bool Function(String call) ours,
  required bool Function(String call) followed,
  String? Function(String call)? parentOf,
}) {
  int own(String c) => admin(c)
      ? 0
      : ours(c)
          ? 1
          : followed(c)
              ? 2
              : 3;
  int rank(String c) {
    var r = own(c);
    var up = parentOf?.call(c);
    // Five levels at most (26.2), so the walk ends.
    for (var depth = 0; up != null && depth < 5 && r > 0; depth++) {
      final u = own(up);
      if (u < r) r = u;
      up = parentOf?.call(up);
    }
    return r;
  }

  final byRank = List.generate(4, (_) => <String>[]);
  for (final c in calls) {
    byRank[rank(c)].add(c);
  }
  return [for (final r in byRank) ...r];
}

/// The name `hal_xprs_groups` shows for [call]: [chainNick], the name its
/// chain of admins gave it (XprsGroups.nickOf, 10.1), when the core knows
/// the group; otherwise the newest of [identityWires] (newest first) that
/// carries a name. Never just the newest row: a group's newest identity may
/// state something else, as Embaixada's said which Telegram group it is,
/// and its room stayed "Group X5PTZG" (2026-12-22).
String wappGroupName(String call,
    {required String chainNick, required Iterable<String> identityWires}) {
  final named = xprsGroupNickShown(chainNick);
  if (named.isNotEmpty) return named;
  for (final w in identityWires) {
    final p = XprsPacket.parse(w);
    if (p == null || (p['f'] ?? '').toUpperCase() != call || !p.has('nick')) {
      continue;
    }
    return xprsGroupNickShown(p['nick'] ?? '');
  }
  return '';
}
