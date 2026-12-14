/// The order `hal_xprs_groups` lists groups in: the groups this station
/// administers, then those it is in or invited to, then those it follows,
/// then every other group it heard of. A wapp keeps a few dozen (Chat: 48)
/// and a phone on a busy LAN hears acts of more groups than that; listed in
/// the order they were heard, the newest group -- the one just joined, or
/// the invitation waiting -- was the one cut (TANK2 knew 52, 2026-12-14).
/// Within a rank the order heard is kept.
List<String> wappGroupsOursFirst(
  Iterable<String> calls, {
  required bool Function(String call) admin,
  required bool Function(String call) ours,
  required bool Function(String call) followed,
}) {
  final byRank = List.generate(4, (_) => <String>[]);
  for (final c in calls) {
    byRank[admin(c)
            ? 0
            : ours(c)
                ? 1
                : followed(c)
                    ? 2
                    : 3]
        .add(c);
  }
  return [for (final r in byRank) ...r];
}
