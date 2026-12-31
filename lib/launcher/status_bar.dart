part of 'launcher.dart';

/// The fourth rectangle on the home screen: not a wapp, but the answer to
/// "is any of this actually working?".
///
/// A mesh app's most common question is who it can reach and whether the network
/// is doing anything — and until now the only honest answer was to open the
/// Reticulum wapp and read a graph. This puts the numbers where they are seen
/// without being asked: how many devices are reachable and over what, what the
/// mesh is carrying, and how much of the social feed is people you chose.
///
/// It polls, so it is gated on [LauncherVisibility]: a status line nobody is
/// looking at is a battery bill (docs/performance.md §6.5).
class _StatusBar extends StatefulWidget {
  /// Opens the wapp that can explain the numbers (the launcher owns routing).
  final VoidCallback? onTap;

  const _StatusBar({this.onTap});

  @override
  State<_StatusBar> createState() => _StatusBarState();
}

class _StatusBarState extends State<_StatusBar> {
  /// What changes without an event (nodes ageing out of reach) is re-read
  /// this often while the launcher is on screen.
  static const Duration _ageEvery = Duration(minutes: 1);

  Timer? _timer;

  /// What does say when it changes: an uplink, a relay peer, a follow, a post.
  final List<StreamSubscription<void>> _subs = [];
  void _onNostr() => _sample();
  _NetStats _stats = const _NetStats();

  @override
  void initState() {
    super.initState();
    LauncherVisibility.instance.visible.addListener(_onVisibility);
    _onVisibility();
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    RnsService.instance.removeNostrListener(_onNostr);
    LauncherVisibility.instance.visible.removeListener(_onVisibility);
    super.dispose();
  }

  void _onVisibility() {
    final rns = RnsService.instance;
    if (!LauncherVisibility.instance.visible.value) {
      _timer?.cancel();
      _timer = null;
      for (final s in _subs) {
        unawaited(s.cancel());
      }
      _subs.clear();
      rns.removeNostrListener(_onNostr);
      return;
    }
    if (_timer != null) return;
    _sample();
    _timer = Timer.periodic(_ageEvery, (_) => _sample());
    for (final s in [rns.uplinkUps, rns.relayPeerFound, rns.followChanges]) {
      _subs.add(s.listen((_) => _sample()));
    }
    rns.addNostrListener(_onNostr);
  }

  /// Everything here is an in-memory read except the two post counts, which are
  /// indexed COUNTs on a store this isolate already owns. Cheap enough
  /// to run on every event that may move them; anything heavier belongs behind a tap, not on the
  /// home screen.
  void _sample() {
    final rns = RnsService.instance;
    final follows = rns.follows.asSet.toList();
    final reach = rns.reachability();
    final prefs = PreferencesService.instanceSync;

    // "New" = posted by someone you follow since the last time you opened the
    // feed. A raw total ("871 of 17.4k") is a number nobody can act on; this one
    // tells you whether it is worth opening Social right now, and it goes down
    // when you read it.
    var since = prefs?.socialLastSeenMs ?? 0;
    if (since == 0 && prefs != null) {
      // First run: start counting from now. Without this the first reading would
      // be "17.4k new posts", which is true and useless.
      since = DateTime.now().millisecondsSinceEpoch;
      prefs.socialLastSeenMs = since;
    }
    final newPosts =
        follows.isEmpty ? 0 : rns.nostrNewPostCount(follows, since);

    // The same answer the Mesh wapp's map and list show (XprsActivity):
    // heard now, and everybody active in the last 24 h that a message can
    // get to, with how many of them on each network.
    final active = XprsActivity.now();
    final next = _NetStats(
      up: rns.isUp,
      devices: active.onlineCount,
      day: active.reachCount,
      nets: _netsLine(active.byNet),
      reachable: reach.reachable,
      others: reach.others,
      hubs: reach.hubs,
      bleNeighbours: MeshService.instance.table?.neighbors.length ?? 0,
      follows: follows.length,
      newPosts: newPosts,
    );
    if (mounted && next != _stats) setState(() => _stats = next);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = _stats;
    // Blue, not green: green reads as "healthy", and this bar is a readout, not
    // a verdict — it says the same thing whether the number is 0 or 40.
    const accent = _heroBlue;
    final live = s.up && (s.devices > 0 || s.hubs > 0 || s.bleNeighbours > 0);

    return Material(
      color: Color.alphaBlend(accent.withValues(alpha: 0.10), cs.surface),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        // Tapping it opens the wapp that can actually explain the numbers.
        onTap: widget.onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: accent.withValues(alpha: live ? 0.5 : 0.22),
              width: 1.2,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: live ? 0.18 : 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Icon(
                  live ? Icons.lan : Icons.lan_outlined,
                  color: live ? accent : cs.onSurfaceVariant,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.headline,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    // Shrink rather than ellipsize: "4 hubs · 38 paths · 867/1…"
                    // tells the user less than the same line one point smaller.
                    // Phone font scales are larger than the desktop's, and this
                    // line is the one that grows with the numbers in it.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        s.detail,
                        maxLines: 1,
                        style: TextStyle(
                          color: cs.onSurfaceVariant,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

}

/// Only numbers a person can act on.
///
/// Gone from here: the Reticulum path-table size. It is four figures, it moves
/// constantly, and there is nothing anyone can DO with it — engine telemetry
/// wearing a status bar's clothes. Gone too: "871/17.4k followed", which asked
/// the reader to work out what the ratio even meant.
/// "193 XPRS · 14 Meshtastic": the networks a message can get to (the ones
/// the headline counts), and nothing when there is only one. A network
/// behind an account (Telegram, e-mail) is not named here.
String _netsLine(Map<String, int> byNet) {
  final bits = [
    for (final e in byNet.entries)
      if (xprsNetworkRules(e.key).inReach)
        '${e.value} ${xprsNetworkRules(e.key).name}',
  ];
  return bits.length < 2 ? '' : bits.join(' · ');
}

class _NetStats {
  final bool up;
  final int devices; // online now (XprsActivity) — the ones you can talk to
  final int day; // active in the last 24 h and in reach, online ones included
  final String nets; // "92 XPRS · 14 Meshtastic", empty with one network
  final int reachable; // of those, the ones addressable right now
  final int others; // other Reticulum peers (Sideband/NomadNet) — never shown
  final int hubs; // internet uplinks we hold
  final int bleNeighbours; // BLE mesh neighbours heard
  final int follows;
  final int newPosts; // from people you follow, since you last looked

  const _NetStats({
    this.up = false,
    this.devices = 0,
    this.day = 0,
    this.nets = '',
    this.reachable = 0,
    this.others = 0,
    this.hubs = 0,
    this.bleNeighbours = 0,
    this.follows = 0,
    this.newPosts = 0,
  });

  /// Who is around: "N online · M in 24 h", the same two numbers the Mesh
  /// wapp's map shows, from the same answer (XprsActivity). It once said
  /// "N XPRS devices" while Mesh counted every station it had ever read an
  /// announcement of, and the two disagreed tenfold.
  String get headline {
    if (!up) return tr('launcher.status.reticulum_off');
    final parts = <String>[];
    // The two numbers the Mesh wapp shows too, from the same answer.
    if (devices > 0 || day > 0) {
      parts.add(tr('launcher.status.online_now', {'n': devices}));
      parts.add(tr('launcher.status.active_day', {'n': day}));
    }
    if (bleNeighbours > 0) {
      parts.add(tr('launcher.status.over_bluetooth', {'n': bleNeighbours}));
    }
    if (parts.isEmpty) {
      return hubs > 0
          ? tr('launcher.status.no_devices_yet')
          : tr('launcher.status.looking');
    }
    return parts.join(' · ');
  }

  /// One line on a phone: the things worth knowing, in the order they matter.
  String get detail {
    final bits = <String>[];
    // Who the people of the headline are: the networks have names of their
    // own, and the core says them.
    if (nets.isNotEmpty) bits.add(nets);
    if (newPosts > 0) {
      bits.add(trn('launcher.status.new_posts', newPosts, {'n': _n(newPosts)}));
    }
    if (hubs > 0) bits.add(trn('launcher.status.hubs', hubs));
    // NOT "N other peers". That counted every LXMF and NomadNet destination
    // the hubs have ever replayed at us — 67 of them on a network of six —
    // and put a stranger's number on this device's front page as though it
    // were something the operator had. What belongs here is how many of THEIR
    // devices they can talk to right now.
    if (devices > 0 && reachable < devices) {
      bits.add(tr('launcher.status.reachable', {'n': reachable}));
    }
    if (bits.isEmpty) {
      return follows == 0
          ? tr('launcher.status.follow_someone')
          : tr('launcher.status.all_quiet');
    }
    return bits.join(' · ');
  }

  static String _n(int v) =>
      v >= 1000 ? '${(v / 1000).toStringAsFixed(1)}k' : '$v';

  @override
  bool operator ==(Object other) =>
      other is _NetStats &&
      other.up == up &&
      other.devices == devices &&
      other.day == day &&
      other.nets == nets &&
      other.reachable == reachable &&
      other.others == others &&
      other.hubs == hubs &&
      other.bleNeighbours == bleNeighbours &&
      other.follows == follows &&
      other.newPosts == newPosts;

  @override
  int get hashCode =>
      Object.hash(up, devices, day, nets, reachable, others, hubs, bleNeighbours,
          follows, newPosts);
}
