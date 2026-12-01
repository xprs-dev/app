// GeneratedAvatar — the picture anything wears until it announces its own:
// drawn from the callsign, the same on every install, nothing stored or sent.
//
// The kind of callsign decides what is drawn (XPRS.md 3: X1 person, X2 bot,
// X3 station, X4 automated device, X5 group, X6 collection) and an open group
// ("#name") is a balloon with a hash. The callsign decides the details: for a
// person four in ten are a woman, four in ten a man, one in ten an animal and
// one in ten an off-grid symbol, so somebody choosing a callsign in the vanity
// generator can keep looking until the picture is one they like.
//
// Pixel art with a one-pixel dark outline and no background, so it reads on a
// light and on a dark screen; stations (antennas) and collections (a floppy
// disk with its name on the label) are drawn smooth. One generator for the
// whole app: every list, profile and picker calls [GeneratedAvatar] or
// [generatedAvatarSvg].

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// What a seed is, by its callsign's kind.
enum AvatarKind { person, bot, station, device, group, collection, openGroup }

final _callsignRe = RegExp(r'^X[1-6][A-Z0-9]{2,5}$');

/// The callsign [seed] stands for: uppercase, without an SSID-like suffix, and
/// without the '#' a group's room id carries.
({AvatarKind kind, String key}) _classify(String seed) {
  final s = seed.trim();
  if (s.startsWith('#')) {
    final rest = s.substring(1).split(' ').first;
    final up = rest.toUpperCase();
    if (_callsignRe.hasMatch(up) && up[1] == '5') {
      return (kind: AvatarKind.group, key: up);
    }
    return (kind: AvatarKind.openGroup, key: '#${rest.toLowerCase()}');
  }
  final base = s.toUpperCase().split('-').first;
  if (_callsignRe.hasMatch(base)) {
    const kinds = {
      '1': AvatarKind.person,
      '2': AvatarKind.bot,
      '3': AvatarKind.station,
      '4': AvatarKind.device,
      '5': AvatarKind.group,
      '6': AvatarKind.collection,
    };
    return (kind: kinds[base[1]]!, key: base);
  }
  // A name, not a callsign: somebody's face, steady for that name.
  return (kind: AvatarKind.person, key: s);
}

/// The kind of picture [seed] gets.
AvatarKind avatarKind(String seed) => _classify(seed).kind;

/// For an X1 callsign: 'her', 'him', 'animal' or 'symbol'.
String personLook(String callsign) {
  final n = _hash(_classify(callsign).key) % 10;
  return n < 4 ? 'her' : n < 8 ? 'him' : n < 9 ? 'symbol' : 'animal';
}

// ---- numbers from the callsign ----------------------------------------------

/// FNV-1a, 32 bits: the same on every platform (String.hashCode is not).
int _hash(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

/// A stream of numbers in [0, 1) from [seed] (xorshift32).
class _Rng {
  _Rng(String seed) : _x = _hash(seed) == 0 ? 1 : _hash(seed);
  int _x;
  double next() {
    var x = _x;
    x = (x ^ (x << 13)) & 0xffffffff;
    x ^= x >> 17;
    x = (x ^ (x << 5)) & 0xffffffff;
    _x = x;
    return x / 4294967296.0;
  }

  T pick<T>(List<T> a) => a[(next() * a.length).floor()];
  T weighted<T>(List<(T, double)> a) {
    var t = 0.0;
    for (final e in a) {
      t += e.$2;
    }
    var v = next() * t;
    for (final e in a) {
      v -= e.$2;
      if (v < 0) return e.$1;
    }
    return a.first.$1;
  }
}

// ---- a pixel grid -----------------------------------------------------------

class _Grid {
  _Grid(this.w, this.h) : c = List.generate(h, (_) => List.filled(w, '.'));
  final int w, h;
  final List<List<String>> c;
  void put(int x, int y, String k) {
    if (y >= 0 && y < h && x >= 0 && x < w) c[y][x] = k;
  }

  void fill(int x0, int x1, int y, String k) {
    for (var x = x0; x <= x1; x++) {
      put(x, y, k);
    }
  }

  void rect(int x0, int y0, int x1, int y1, String k) {
    for (var y = y0; y <= y1; y++) {
      fill(x0, x1, y, k);
    }
  }

  /// [rows] drawn from (x0, y0); '.' leaves the cell as it is.
  void sprite(List<String> rows, int x0, int y0, [Map<String, String>? as]) {
    for (var y = 0; y < rows.length; y++) {
      for (var x = 0; x < rows[y].length; x++) {
        final ch = rows[y][x];
        if (ch != '.') put(x0 + x, y0 + y, as?[ch] ?? ch);
      }
    }
  }

  /// A one-pixel dark outline ('O') around everything drawn.
  void outline() {
    final o = <(int, int)>[];
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (c[y][x] != '.') continue;
        for (final d in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
          final xx = x + d.$1, yy = y + d.$2;
          if (yy < 0 || yy >= h || xx < 0 || xx >= w) continue;
          final k = c[yy][xx];
          if (k != '.' && k != 'O') {
            o.add((x, y));
            break;
          }
        }
      }
    }
    for (final p in o) {
      c[p.$2][p.$1] = 'O';
    }
  }

  /// The grid as an SVG: one rect per run of equal cells in a row. A colour
  /// is '#rrggbb' or '#rrggbb/opacity'; [under] paints a cell's base first
  /// (a highlight laid over its balloon's colour).
  String svg(Map<String, String> colours, {Map<String, String> under = const {}}) {
    final b = StringBuffer(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" shape-rendering="crispEdges">');
    void runs(Map<String, String> m) {
      for (var y = 0; y < h; y++) {
        var x = 0;
        while (x < w) {
          final k = c[y][x];
          var e = x + 1;
          while (e < w && c[y][e] == k) {
            e++;
          }
          final col = m[k];
          if (col != null) {
            final parts = col.split('/');
            b.write('<rect x="$x" y="$y" width="${e - x}.04" height="1.04" fill="${parts[0]}"'
                '${parts.length > 1 ? ' fill-opacity="${parts[1]}"' : ''}/>');
          }
          x = e;
        }
      }
    }

    if (under.isNotEmpty) runs(under);
    runs(colours);
    b.write('</svg>');
    return b.toString();
  }
}

const _outline = '#151515';

// ---- X1 people ----------------------------------------------------------------

const _skin = <((String, String), double)>[
  (('#ffe4cf', '#f2c9ab'), 3),
  (('#f8d6b8', '#e8b995'), 3),
  (('#f1c7a1', '#dcaa80'), 3),
  (('#e6b48a', '#cf986b'), 2),
  (('#d5a275', '#bb8657'), 1),
];
const _hair = <(String, double)>[
  ('#24180f', 2), ('#4a2e18', 3), ('#7a4520', 2), ('#b8692e', 2), ('#e0b665', 2),
  ('#f0e0b0', 1), ('#9aa0a6', 1), ('#c23a2b', 1), ('#6a4aa8', .5), ('#2e9a94', .5),
];
const _cloth = ['#3f6b3a', '#5b7a2f', '#8a5a2e', '#2f5a78', '#7a2f45', '#4d4d5a', '#9a7a2f', '#2d6f86', '#a13d2d'];

String _person(String key) {
  final look = personLook(key);
  if (look == 'symbol') return _symbol(key);
  if (look == 'animal') return _animal(key);
  final her = look == 'her';
  final r = _Rng('${key}face');
  final sk = r.weighted(_skin), hair = r.weighted(_hair), cl = r.pick(_cloth);
  final g = _Grid(18, 18);
  // body, neck, head, ears
  g.rect(2, 15, 15, 16, 'C');
  g.fill(4, 13, 14, 'C');
  g.fill(7, 10, 13, 'S');
  g.fill(7, 10, 14, 's');
  g.fill(6, 11, 3, 'S');
  g.rect(5, 4, 12, 11, 'S');
  g.fill(6, 11, 12, 'S');
  g.put(4, 7, 'S');
  g.put(13, 7, 'S');
  g.put(4, 8, 's');
  g.put(13, 8, 's');
  // eyes (softer beside a woman's), brows, nose, a slight smile
  g.put(7, 8, 'E');
  g.put(10, 8, 'E');
  if (her) {
    g.put(6, 8, 'e');
    g.put(11, 8, 'e');
  } else if (r.next() < .6) {
    g.fill(6, 7, 6, 'H');
    g.fill(10, 11, 6, 'H');
  }
  g.put(8, 9, 's');
  g.put(9, 10, 's');
  if (her) {
    g.fill(8, 9, 11, 'L');
    g.put(7, 10, 'l');
    g.put(10, 10, 'l');
  } else {
    g.fill(7, 10, 11, 'M');
    g.put(6, 10, 'm');
    g.put(11, 10, 'm');
  }
  if (her) {
    final style = r.pick(const ['long', 'long', 'long', 'bob', 'pony', 'bangs', 'bun']);
    g.fill(6, 11, 1, 'H');
    g.rect(5, 2, 12, 3, 'H');
    g.put(5, 4, 'H');
    g.put(12, 4, 'H');
    g.put(4, 3, 'H');
    g.put(13, 3, 'H');
    if (style == 'bangs' || style == 'bun' || r.next() < .35) g.fill(6, 11, 4, 'H');
    if (style == 'long' || style == 'bangs') {
      for (var y = 4; y <= 15; y++) {
        g.put(4, y, 'H');
        g.put(13, y, 'H');
        if (y > 7) {
          g.put(3, y, 'H');
          g.put(14, y, 'H');
        }
      }
    }
    if (style == 'bob') {
      for (var y = 4; y <= 11; y++) {
        g.put(4, y, 'H');
        g.put(13, y, 'H');
      }
      g.fill(3, 5, 12, 'H');
      g.fill(12, 14, 12, 'H');
    }
    if (style == 'pony') {
      for (var y = 4; y <= 9; y++) {
        g.put(4, y, 'H');
        g.put(13, y, 'H');
      }
      g.fill(13, 14, 3, 'H');
      for (var y = 4; y <= 12; y++) {
        g.put(15, y, 'H');
      }
      g.put(14, 12, 'H');
    }
    if (style == 'bun') {
      g.rect(7, 0, 10, 1, 'H');
      for (var y = 4; y <= 10; y++) {
        g.put(4, y, 'H');
        g.put(13, y, 'H');
      }
    }
    if (r.next() < .45) {
      g.put(4, 10, 'G');
      g.put(13, 10, 'G');
    }
  } else {
    final style = r.pick(const ['short', 'short', 'short', 'buzz', 'cap', 'beanie', 'long']);
    if (style == 'buzz') {
      g.fill(6, 11, 3, 'H');
      g.rect(5, 4, 12, 4, 'H');
    } else {
      g.fill(6, 11, 2, 'H');
      g.rect(5, 3, 12, 4, 'H');
      g.put(5, 5, 'H');
      g.put(12, 5, 'H');
      g.put(4, 4, 'H');
      g.put(13, 4, 'H');
    }
    if (style == 'long') {
      for (var y = 5; y <= 12; y++) {
        g.put(4, y, 'H');
        g.put(13, y, 'H');
      }
    }
    if (style == 'cap') {
      g.fill(6, 11, 1, 'T');
      g.rect(5, 2, 12, 3, 'T');
      g.fill(4, 10, 4, 't');
    }
    if (style == 'beanie') {
      g.fill(6, 11, 0, 'T');
      g.rect(5, 1, 12, 3, 'T');
      g.fill(5, 12, 4, 't');
    }
    final b = r.next();
    if (b < .28) {
      for (var y = 10; y <= 12; y++) {
        g.fill(y == 12 ? 6 : 5, y == 12 ? 11 : 12, y, 'H');
      }
      g.fill(7, 10, 11, 'M');
      g.put(6, 10, 'm');
      g.put(11, 10, 'm');
    } else if (b < .45) {
      g.fill(7, 10, 10, 'H');
    }
  }
  var gear = r.next();
  if (her) gear = .35 + gear * .65;
  if (gear < .18) {
    // a headset
    g.fill(6, 11, 1, 'K');
    g.put(5, 2, 'K');
    g.put(12, 2, 'K');
    for (var y = 6; y <= 9; y++) {
      g.put(3, y, 'K');
      g.put(14, y, 'K');
    }
    g.fill(12, 13, 11, 'K');
  } else if (gear < .33) {
    // shades
    g.fill(5, 12, 8, 'K');
    g.put(6, 8, 'k');
    g.put(10, 8, 'k');
  } else if (gear < .5) {
    // glasses in a coloured frame
    for (final p in const [(5, 8), (8, 8), (9, 8), (12, 8), (6, 9), (7, 9), (10, 9), (11, 9)]) {
      g.put(p.$1, p.$2, 'F');
    }
  }
  g.outline();
  return g.svg({
    'S': sk.$1, 's': sk.$2, 'E': '#2a1d18', 'e': '#5a3a30', 'H': hair,
    'M': '#9a4a40', 'm': '#9a4a40/.45', 'l': '#c83c5a/.4',
    'L': r.pick(const ['#d2405a', '#c0365a', '#e0607a', '#a03060']),
    'C': cl, 'G': '#f5c542',
    'F': r.pick(const ['#4a86c5', '#b5562a', '#7a4ab0', '#2a9a8a', '#c0392b']),
    'T': r.pick(const ['#d0402e', '#e8832a', '#2f4a66', '#1fa088', '#d8b21a', '#7a3fa0']),
    't': '#222222', 'K': '#1b1b1b', 'k': '#4a86c5', 'O': _outline,
  });
}

// Off-grid symbols: one in ten people.
const _symbols = <String, List<String>>{
  'yagi': ['.D..D..D..D..D..', '.D..D..D..D..D..', 'DDDDDDDDDDDDDDDD', '.D..D..D..D..D..', '.D..D..D..D..D..', '.......GG.......', '.......GG.......', '.......GG.......', '.......GG.......', '.......GG.......', '......GGGG......'],
  'mast': ['..C..........C..', '.C.....RR.....C.', 'C..C...RR...C..C', 'C.C...GGGG...C.C', 'C..C..G..G..C..C', '.C....GGGG....C.', '..C..G.GG.G..C..', '.....GG..GG.....', '....G..GG..G....', '....GGG..GGG....', '...G...GG...G...', '..GGGG....GGGG..'],
  'walkie': ['.....D..........', '.....D..........', '.....D..........', '.....DDDDDD.....', '.....DCCCCD.....', '.....DCCCCD.....', '.....DDDDDD.....', '.....DGDGDD.....', '.....DDDDDD.....', '.....DGDGDD.....', '.....DDRDDD.....', '.....DDDDDD.....'],
  'solar': ['.............YY.', '............YYYY', 'BBBBWBBBBWBBB.YY', 'BBBBWBBBBWBBB...', 'WWWWWWWWWWWWW...', 'BBBBWBBBBWBBB...', 'BBBBWBBBBWBBB...', 'WWWWWWWWWWWWW...', 'BBBBWBBBBWBBB...', '......GG........', '......GG........', '.....GGGG.......'],
  'fire': ['.......F........', '......FF........', '......FYF.......', '.....FYYF..F....', '....FFYYFF.F....', '....FYYWYFFF....', '...FFYWWYYF.....', '...FYYWWYYF.....', '....FYYYYF......', '..NN.FFFF.NN....', '...NNNNNNNN.....', '..NN......NN....'],
  'tent': ['.......D........', '......TTT.......', '.....TTTTT......', '....TTTDTTT.....', '...TTTDDDTTT....', '..TTTTDDDTTTT...', '.TTTTDDDDDTTTT..', 'TTTTTDDDDDTTTTT.', 'LLLLLLLLLLLLLLL.'],
  'lantern': ['......GGGG......', '.....G....G.....', '.....GGGGGG.....', '......DDDD......', '.....DYYYYD.....', '.....DYWWYD.....', '.....DYWWYD.....', '.....DYYYYD.....', '......DDDD......', '.....GGGGGG.....'],
  'battery': ['................', '..DDDDDDDDDDD...', '..DLLLLLLLYLDD..', '..DLLLLLLYLLDD..', '..DLLLLLYYYLDD..', '..DLLLLLLYLLDD..', '..DLLLLLYLLLDD..', '..DDDDDDDDDDD...'],
  'dish': ['..........C.....', '....GGG..C......', '...GWWWGC.......', '..GWWWWWG.......', '..GWWWWWWG......', '...GWWWWWG......', '....GWWWG.......', '.....GGG........', '......G.........', '.....GGG........', '....GGGGG.......'],
  'turbine': ['.......W........', '.......W........', '.......W........', '.......GW.......', '....WWWGGW......', '..WWW..G..WW....', '.......G........', '.......G........', '.......G........', '.......G........', '......GGG.......'],
};

String _symbol(String key, [String? force]) {
  final r = _Rng('${key}sym');
  final k = force ?? r.pick(_symbols.keys.toList());
  final rows = _symbols[k]!;
  final g = _Grid(18, 18)..sprite(rows, 1, (18 - rows.length) ~/ 2);
  g.outline();
  return g.svg({
    'O': _outline, 'W': '#f4efe6', 'D': '#4a5560', 'R': '#ff3b30', 'N': '#8a5a32', 'F': '#ff7a1a',
    'G': r.pick(const ['#9aa3ab', '#b8c0c6', '#8f969c']),
    'C': r.pick(const ['#5ce1ff', '#7dffb0', '#ffd23f']),
    'Y': r.pick(const ['#ffd23f', '#ffb000']),
    'B': r.pick(const ['#2f6fd6', '#2a4fa8', '#3a86c8']),
    'L': r.pick(const ['#4caf50', '#7cc24a']),
    'T': r.pick(const ['#e8742a', '#3f8f4f', '#c0392b', '#d8b21a', '#2f7fc4']),
  });
}

// Animals: one in ten people.
const _animals = <String, List<String>>{
  'cat': ['.A............A.', '.AA..........AA.', '.APA........APA.', '.AAAAAAAAAAAAAA.', '.AAAAAAAAAAAAAA.', '.AAYEAAAAAAYEAA.', '.AAAAAAAAAAAAAA.', 'AAAAAAAPPAAAAAAA', '.AAWWAAAAAAWWAA.', '..AAAAWWWWAAAA..', '....AAAAAAAA....'],
  'dog': ['....AAAAAAAA....', '...AAAAAAAAAA...', '..aaAAAAAAAAaa..', '.aaaAEAAAAEAaaa.', '.aaaAAAAAAAAaaa.', '.aaaAAWWWWAAaaa.', '.aa.AWWNNWWA.aa.', '....AWWWWWWA....', '.....WWPPWW.....', '......WWWW......'],
  'wolf': ['..A..........A..', '..AA........AA..', '..AAA......AAA..', '..AAAAAAAAAAAA..', '.AAAAAAAAAAAAAA.', '.AAYEAAAAAAEYAA.', '.AAAAAWWWWAAAAA.', '..AAAWWWWWWAAA..', '...AAWWNNWWAA...', '....AWWWWWWA....', '.....AWWWWA.....', '......AAAA......'],
  'fox': ['..A..........A..', '..AA........AA..', '..AAA......AAA..', '..AAAAAAAAAAAA..', '.AAAAAAAAAAAAAA.', '.AAEEAAAAAAEEAA.', '.AAAAAAAAAAAAAA.', '..WWWAAAAAAWWW..', '...WWWWWWWWWW...', '....WWWNNWWW....', '.....WWWWWW.....', '.......WW.......'],
  'owl': ['..A..........A..', '..AA........AA..', '..AAAAAAAAAAAA..', '.AWWWWAAAAWWWWA.', '.AWYYWAAAAWYYWA.', '.AWYEWAAAAWYEWA.', '.AWWWWAGGAWWWWA.', '.AAAAAAGGAAAAAA.', '.AaAaAAAAAAaAaA.', '.AAaAaAAAAaAaAA.', '..AAAAAAAAAAAA..', '...GG......GG...'],
  'raven': ['................', '.....AAAA.......', '....AAAAAA......', '...AAWAAAAA.....', 'GGGGAAAAAAA.....', '.GGGAAAaAAAA....', '....AAAaaAAAA...', '.....AAAaaAAAA..', '......AAAaaAAAA.', '.......AAAAAAAAA', '........GG.GG...'],
  'bear': ['.AA..........AA.', 'AaAA........AAaA', 'AAAAAAAAAAAAAAAA', '.AAAAAAAAAAAAAA.', '.AAAEAAAAAAEAAA.', '.AAAAAAAAAAAAAA.', '.AAAAAWWWWAAAAA.', '..AAAWWNNWWAAA..', '...AAWWWWWWAA...', '....AAAAAAAA....'],
  'lion': ['....MMMMMMMM....', '..MMMMMMMMMMMM..', '.MMMAAAAAAAAMMM.', 'MMMAAAAAAAAAAMMM', 'MMAAEAAAAAAEAAMM', 'MMAAAAAAAAAAAAMM', 'MMMAAAAWWAAAAMMM', '.MMAAAWNNWAAAMM.', '.MMMAAWWWWAAMMM.', '..MMMAAAAAAMMM..', '....MMMMMMMM....'],
  'stag': ['G.G.G......G.G.G', '.GGG........GGG.', '..G..........G..', '..GG........GG..', '...AAAAAAAAAA...', '..aAAAAAAAAAAa..', '...AEAAAAAAEA...', '....AAAAAAAA....', '.....AAWWAA.....', '.....AWNNWA.....', '......AWWA......'],
  'eagle': ['......WWWW......', '....WWWWWWWW....', '...WWWWEWWWYY...', '...WWWWWWWWYYY..', '..WWWWWWWWWWYY..', '..WWWWWWWW..Y...', '.AAWWWWWWW......', 'AAAAAWWWW.......', 'AAAAAAAA........', 'AAAAAAAA........'],
};
const _fur = <String, List<(String, String)>>{
  'cat': [('#e8a04a', '#c47d2f'), ('#3a3a40', '#26262a'), ('#e8e2d4', '#c9c0ad'), ('#9a9aa2', '#77777f')],
  'dog': [('#c98a4a', '#7a4a26'), ('#e8d6b0', '#a07040'), ('#3a3a40', '#9a6a3a')],
  'wolf': [('#8f979e', '#6b7278'), ('#5a5f66', '#44484e')],
  'fox': [('#e8742a', '#c45a1a')],
  'owl': [('#a87a4a', '#7a5530'), ('#c9c0ad', '#9a8f7a')],
  'raven': [('#2e3350', '#5a6a9a')],
  'bear': [('#7a5030', '#5a3a20'), ('#3a2a20', '#5a4030')],
  'lion': [('#e0b060', '#c08a3a')],
  'stag': [('#b07a45', '#8a5a30')],
  'eagle': [('#6a4528', '#4a3018')],
};

String _animal(String key, [String? force]) {
  final r = _Rng('${key}ani');
  final k = force ?? r.pick(_animals.keys.toList());
  final fur = r.pick(_fur[k]!);
  final rows = _animals[k]!;
  final g = _Grid(18, 18)..sprite(rows, 1, (18 - rows.length) ~/ 2);
  g.outline();
  final yellowEyes = k == 'owl' || k == 'wolf' || k == 'eagle';
  return g.svg({
    'O': _outline, 'A': fur.$1, 'a': fur.$2, 'W': '#f4efe6', 'E': '#1a1a1a', 'N': '#2a1d18', 'P': '#e58a9a',
    'Y': yellowEyes ? '#ffc83a' : '#9be564',
    'G': k == 'stag' ? '#e8d6a8' : k == 'eagle' ? '#ffc83a' : '#d8a03a',
    'M': r.pick(const ['#8a4a1e', '#a0602a', '#6a3a1a']),
  });
}

// ---- X2 bots ------------------------------------------------------------------

String _bot(String key) {
  final r = _Rng(key);
  final body = r.pick(const ['#9aa5ad', '#c7a26a', '#7d8e95', '#b5523b', '#5a7fa0', '#8a6ab0']);
  final glow = r.pick(const ['#5ff27a', '#ffb000', '#3fe0ff', '#ff5ad9']);
  final ant = (r.next() * 3).floor(), eye = (r.next() * 3).floor(), mouth = (r.next() * 2).floor();
  final g = _Grid(18, 18);
  if (ant == 0) {
    g.put(8, 0, 'C');
    g.put(9, 0, 'C');
    g.rect(8, 1, 9, 2, 'D');
  } else if (ant == 1) {
    g.put(4, 0, 'C');
    g.put(5, 1, 'D');
    g.put(6, 2, 'D');
    g.put(13, 0, 'C');
    g.put(12, 1, 'D');
    g.put(11, 2, 'D');
  } else {
    g.fill(7, 10, 1, 'D');
    g.put(8, 2, 'D');
    g.put(9, 2, 'D');
    g.put(6, 0, 'C');
    g.put(11, 0, 'C');
  }
  g.rect(3, 3, 14, 12, 'M');
  g.rect(4, 4, 13, 11, 'K');
  if (eye == 0) {
    g.rect(5, 6, 6, 7, 'C');
    g.rect(11, 6, 12, 7, 'C');
  } else if (eye == 1) {
    g.fill(5, 12, 6, 'C');
  } else {
    g.put(5, 6, 'C');
    g.put(6, 7, 'C');
    g.put(12, 6, 'C');
    g.put(11, 7, 'C');
  }
  if (mouth == 0) {
    g.put(6, 9, 'C');
    g.put(8, 9, 'C');
    g.put(10, 9, 'C');
  } else {
    g.fill(7, 10, 9, 'C');
  }
  g.rect(2, 7, 2, 8, 'D');
  g.rect(15, 7, 15, 8, 'D');
  g.fill(7, 10, 13, 'D');
  g.rect(4, 14, 13, 16, 'M');
  g.put(6, 15, 'C');
  g.outline();
  return g.svg({'O': _outline, 'M': body, 'K': '#1c2226', 'C': glow, 'D': '#5c6268'});
}

// ---- X3 stations: an antenna, drawn smooth -------------------------------------

String _arc(double cx, double cy, double rr, double a0, double a1) {
  String p(double a) =>
      '${(cx + rr * math.cos(a * math.pi / 180)).toStringAsFixed(1)} '
      '${(cy + rr * math.sin(a * math.pi / 180)).toStringAsFixed(1)}';
  return 'M${p(a0)} A$rr $rr 0 0 1 ${p(a1)}';
}

String _station(String key) {
  final r = _Rng(key);
  final kind = r.pick(const ['yagi', 'whip', 'dish', 'dipole', 'discone']);
  final metal = r.pick(const ['#d4dbe0', '#e3c46e', '#b9c9d6']);
  final wave = r.pick(const ['#5ce1ff', '#7dffb0', '#ffd23f', '#ff9ad5']);
  String line(String d, String col, double w) =>
      '<path d="$d" fill="none" stroke="$_outline" stroke-width="${w + 4}" stroke-linecap="round" stroke-linejoin="round"/>'
      '<path d="$d" fill="none" stroke="$col" stroke-width="$w" stroke-linecap="round" stroke-linejoin="round"/>';
  String dot(double x, double y, double rr, String fill) =>
      '<circle cx="$x" cy="$y" r="$rr" fill="$fill" stroke="$_outline" stroke-width="2"/>';
  String metalD, mastD;
  var waves = <String>[];
  final extra = StringBuffer();
  var dish = false;
  switch (kind) {
    case 'yagi':
      metalD = 'M8 40 H76 M14 20 V60 M28 23 V57 M42 25 V55 M56 27 V53 M70 29 V51';
      mastD = 'M42 40 V88 M30 88 H54';
      waves = [_arc(78, 40, 10, -50, 50), _arc(78, 40, 19, -45, 45)];
    case 'whip':
      metalD = 'M50 16 V62 M50 62 L24 78 M50 62 L76 78 M50 62 L37 75 M50 62 L63 75';
      mastD = 'M50 62 V90 M38 90 H62';
      waves = [_arc(50, 16, 11, 135, 225), _arc(50, 16, 20, 140, 220), _arc(50, 16, 11, -45, 45), _arc(50, 16, 20, -40, 40)];
      extra.write(dot(50, 14, 5, '#ff3b30'));
    case 'dish':
      dish = true;
      metalD = 'M42 48 L64 26';
      mastD = 'M42 52 V80 M42 80 L28 92 M42 80 L56 92';
      waves = [_arc(66, 24, 10, -95, 5), _arc(66, 24, 19, -90, 0)];
      extra.write(dot(65, 25, 5, '#ff3b30'));
    case 'dipole':
      metalD = 'M8 50 L50 34 L92 50';
      mastD = 'M50 34 V90 M38 90 H62';
      waves = [_arc(50, 30, 10, -140, -40), _arc(50, 30, 19, -135, -45)];
      extra
        ..write(dot(8, 50, 4, '#ffb000'))
        ..write(dot(92, 50, 4, '#ffb000'))
        ..write('<rect x="45" y="30" width="10" height="8" rx="2" fill="#ffb000" stroke="$_outline" stroke-width="2"/>');
    default: // a discone
      metalD = 'M30 32 H70 M50 34 L26 72 M50 34 L38 72 M50 34 L62 72 M50 34 L74 72 M50 32 V16';
      mastD = 'M50 34 V90 M38 90 H62';
      waves = [_arc(50, 16, 11, 140, 220), _arc(50, 16, 20, 145, 215), _arc(50, 16, 11, -40, 40), _arc(50, 16, 20, -35, 35)];
      extra.write(dot(50, 14, 5, '#ff3b30'));
  }
  final b = StringBuffer('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">');
  for (final w in waves) {
    b.write(line(w, wave, 4));
  }
  b.write(line(mastD, '#7a8288', 6));
  if (dish) {
    b.write('<ellipse cx="40" cy="50" rx="26" ry="11" transform="rotate(-40 40 50)" fill="$metal" stroke="$_outline" stroke-width="3"/>'
        '<ellipse cx="42" cy="48" rx="17" ry="5" transform="rotate(-40 42 48)" fill="#ffffff" fill-opacity=".35"/>');
  }
  b.write(line(metalD, metal, 4.5));
  b.write(extra);
  b.write('</svg>');
  return b.toString();
}

// ---- X4 devices -----------------------------------------------------------------

String _device(String key) {
  final r = _Rng(key);
  final g = _Grid(18, 18);
  g.rect(14, 2, 14, 3, 'D');
  g.put(14, 1, 'R');
  g.rect(2, 4, 15, 13, 'M');
  g.rect(3, 5, 14, 10, 'K');
  var y = 6;
  for (var x = 4; x <= 13; x++) {
    y = math.max(6, math.min(9, y + (r.next() * 3).floor() - 1));
    g.put(x, y, 'C');
  }
  for (final x in const [4, 6, 8]) {
    g.put(x, 12, 'D');
  }
  g.put(13, 12, 'R');
  g.outline();
  return g.svg({
    'O': _outline, 'K': '#101410', 'D': '#3a3f44', 'R': '#ff3b30',
    'M': r.pick(const ['#c9b27a', '#8a9aa0', '#6a7a5a', '#b5823b']),
    'C': r.pick(const ['#ffb000', '#7dff9b', '#5ce1ff']),
  });
}

// ---- X5 groups and # open groups: speech balloons --------------------------------

/// A warm retro palette, orange-led: each colour with its shade and the ink
/// drawn inside it.
const _retro = <String, (String, String, String)>{
  'amber': ('#f2a531', '#b26d14', '#5c3406'),
  'orange': ('#e8752e', '#a84c16', '#4c1e06'),
  'coral': ('#e9694f', '#a8402c', '#4e1a10'),
  'mustard': ('#d8a93c', '#93701d', '#47350a'),
  'rust': ('#bf5330', '#7f3018', '#f3dfc4'),
  'sand': ('#eadbb8', '#b39f74', '#5e4a28'),
  'cream': ('#f5ecd8', '#c4b48f', '#6a5532'),
  'teal': ('#2f9c8f', '#1d675e', '#e6f4f1'),
  'slate': ('#4d6b88', '#30475e', '#e4ecf3'),
  'dusk': ('#7d5a96', '#523966', '#f1e4f6'),
};

/// Hand-picked combinations: the front balloon, the reply, the third.
const _combos = [
  ['amber', 'teal', 'cream'], ['orange', 'cream', 'slate'], ['coral', 'slate', 'amber'],
  ['mustard', 'rust', 'sand'], ['rust', 'sand', 'teal'], ['teal', 'amber', 'orange'],
  ['cream', 'orange', 'slate'], ['amber', 'dusk', 'coral'], ['orange', 'slate', 'sand'],
  ['coral', 'sand', 'teal'], ['sand', 'rust', 'amber'], ['slate', 'amber', 'cream'],
];

const _glyphs = <List<String>>[
  ['.KKK.', 'K...K', '...K.', '..K..', '.....', '..K..'], // ?
  ['..K..', '..K..', '..K..', '..K..', '.....', '..K..'], // !
  ['.K.K.', 'KKKKK', 'KKKKK', '.KKK.', '..K..', '.....'], // a heart
  ['.K.K.', 'KKKKK', '.K.K.', 'KKKKK', '.K.K.', '.....'], // #
];

/// A balloon in colour [k], its light row [k] uppercased, its shade and tail
/// [shade].
void _balloon(_Grid g, int x, int y, int w, int h, String k, String shade, bool tailLeft) {
  g.rect(x + 1, y, x + w - 2, y + h - 1, k);
  g.rect(x, y + 1, x + w - 1, y + h - 2, k);
  g.fill(x + 2, x + w - 3, y + 1, k.toUpperCase());
  g.fill(x + 1, x + w - 2, y + h - 2, shade);
  final tail = tailLeft
      ? [(x + 2, y + h), (x + 3, y + h), (x + 2, y + h + 1), (x + 1, y + h + 2)]
      : [(x + w - 3, y + h), (x + w - 4, y + h), (x + w - 3, y + h + 1), (x + w - 2, y + h + 2)];
  for (final p in tail) {
    g.put(p.$1, p.$2, shade);
  }
}

/// What a balloon says: typing dots, a few lines, or a sign.
void _inside(_Rng r, _Grid g, int x, int y, int w, int h, String ink) {
  final t = r.next();
  if (t < .34) {
    final cx = x + w ~/ 2 - 3, cy = y + h ~/ 2;
    for (final dx in const [0, 3, 6]) {
      g.put(cx + dx, cy, ink);
    }
  } else if (t < .67) {
    for (var i = 0; i < (h > 8 ? 3 : 2); i++) {
      g.fill(x + 3, x + 3 + math.max(3, ((w - 7) * (.45 + r.next() * .55)).floor()), y + 2 + i * 2, ink);
    }
  } else {
    g.sprite(r.pick(_glyphs), x + (w - 5) ~/ 2, y + (h - 6) ~/ 2, {'K': ink});
  }
}

Map<String, String> _balloonColours(Map<String, (String, String, String)> keys) {
  final m = <String, String>{'O': '#101010'};
  keys.forEach((k, c) {
    m[k] = c.$1;
    m[k.toUpperCase()] = '#ffffff/.32';
  });
  return m;
}

String _group(String key) {
  final r = _Rng(key);
  final cb = r.pick(_combos);
  final a = _retro[cb[0]]!, b = _retro[cb[1]]!, c = _retro[cb[2]]!;
  final g = _Grid(22, 22);
  final lay = (r.next() * 3).floor();
  if (lay == 0) {
    _balloon(g, 1, 2, 14, 9, 'a', '1', true);
    _inside(r, g, 1, 2, 14, 9, '4');
    _balloon(g, 7, 11, 14, 8, 'b', '2', false);
    _inside(r, g, 7, 11, 14, 8, '5');
  } else if (lay == 1) {
    _balloon(g, 1, 1, 13, 7, 'a', '1', true);
    _inside(r, g, 1, 1, 13, 7, '4');
    _balloon(g, 8, 8, 13, 7, 'b', '2', false);
    _inside(r, g, 8, 8, 13, 7, '5');
    _balloon(g, 2, 15, 9, 5, 'c', '3', true);
  } else {
    _balloon(g, 7, 1, 14, 8, 'b', '2', false);
    _balloon(g, 1, 6, 15, 10, 'a', '1', true);
    _inside(r, g, 1, 6, 15, 10, '4');
  }
  g.outline();
  final m = _balloonColours({'a': a, 'b': b, 'c': c})
    ..addAll({'1': a.$2, '2': b.$2, '3': c.$2, '4': a.$3, '5': b.$3});
  return g.svg(m, under: {'A': a.$1, 'B': b.$1, 'C': c.$1});
}

String _openGroup(String key) {
  final r = _Rng(key);
  final a = _retro[r.pick(const ['amber', 'orange', 'coral', 'mustard', 'rust', 'sand', 'teal', 'slate', 'amber', 'orange'])]!;
  final g = _Grid(22, 22);
  _balloon(g, 2, 3, 18, 13, 'a', '1', true);
  g.sprite(const ['.K..K.', 'KKKKKK', '.K..K.', '.K..K.', 'KKKKKK', '.K..K.'], 8, 6, {'K': '4'});
  g.outline();
  final m = _balloonColours({'a': a})..addAll({'1': a.$2, '4': a.$3});
  return g.svg(m, under: {'A': a.$1});
}

// ---- X6 collections: a floppy disk with its name on the label ---------------------

String _collection(String key, String name) {
  final r = _Rng(key);
  final disk = r.pick(const ['#2f4a7a', '#7a2f45', '#2f6a4a', '#3a3a40', '#6a4aa0', '#b5523b', '#1f5f6a']);
  final stripe = r.pick(const ['#f2a531', '#e9694f', '#2f9c8f', '#d8a93c', '#e8752e']);
  // A row's title is often "Maps (X6MAPS)": the label carries the name.
  final own = name.split(' (').first.trim();
  var t = own.isNotEmpty ? own : key;
  if (t.length > 9) t = t.substring(0, 9);
  t = t.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  final fs = t.length > 7 ? 9 : 11;
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
      '<path d="M14 10 H78 L90 22 V86 Q90 90 86 90 H14 Q10 90 10 86 V14 Q10 10 14 10Z" fill="$disk" stroke="$_outline" stroke-width="3" stroke-linejoin="round"/>'
      '<rect x="28" y="10" width="44" height="26" fill="#c9ced2" stroke="$_outline" stroke-width="2.5"/>'
      '<rect x="56" y="14" width="10" height="18" rx="1" fill="$disk"/>'
      '<rect x="20" y="48" width="60" height="38" rx="3" fill="#f4efe1" stroke="$_outline" stroke-width="2.5"/>'
      '<rect x="21.3" y="49.3" width="57.4" height="7" fill="$stripe"/>'
      '<text x="50" y="75" text-anchor="middle" font-family="monospace" font-weight="700" font-size="$fs" fill="#222222">$t</text>'
      '</svg>';
}

// ---- the picture --------------------------------------------------------------------

final _cache = <String, String>{};

/// The SVG for [seed] (a callsign, '#room', or a name); [name] is written on
/// a collection's label. Cached: drawing is cheap, but a list rebuilds often.
String generatedAvatarSvg(String seed, {String name = ''}) {
  final c = _classify(seed);
  final ck = '${c.key}|$name';
  final hit = _cache[ck];
  if (hit != null) return hit;
  final svg = switch (c.kind) {
    AvatarKind.person => _person(c.key),
    AvatarKind.bot => _bot(c.key),
    AvatarKind.station => _station(c.key),
    AvatarKind.device => _device(c.key),
    AvatarKind.group => _group(c.key),
    AvatarKind.collection => _collection(c.key, name),
    AvatarKind.openGroup => _openGroup(c.key),
  };
  if (_cache.length > 600) _cache.clear();
  return _cache[ck] = svg;
}

/// A colour that goes with [seed]'s picture, for accents beside it.
Color generatedAvatarColor(String seed) {
  final keys = _retro.keys.toList();
  final v = _retro[keys[_hash(_classify(seed).key) % keys.length]]!.$1;
  return Color(int.parse('ff${v.substring(1)}', radix: 16));
}

/// [seed]'s picture, [size] px square.
class GeneratedAvatar extends StatelessWidget {
  const GeneratedAvatar({required this.seed, this.size = 44, this.name = '', super.key});
  final String seed;
  final double size;

  /// Written on a collection's label.
  final String name;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: SvgPicture.string(
          generatedAvatarSvg(seed, name: name),
          width: size,
          height: size,
          fit: BoxFit.contain,
        ),
      );
}
