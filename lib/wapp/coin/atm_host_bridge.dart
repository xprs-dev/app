/*
 * atm_host_bridge — host-side service backing the "atm" wapp.
 *
 * An ATM is a trusted node for a coin: it runs that coin's permissioned
 * blockchain (registering transactions) and distributes assigned coins per the
 * administrator's rules (a faucet / event participation reward). This bridge
 * uses the participation-coin library directly (package:reticulum) to let the
 * device operate as an ATM for one or more coins — each coin with its OWN
 * metadata, keyset, rules and persistent blockchain database (one file per
 * coin). The operator's npub is the coin's trusted validator.
 *
 * v1 scope: this node is the operator/issuer for the coins it creates (it holds
 * the coin master key, so it can sign issuance, and its profile key produces the
 * blocks). The trusted-ATM set is recorded for when networked multi-node
 * consensus lands (that needs the Reticulum transport, still pending). A coin a
 * user creates here can be shared as a descriptor and held in the "wallet" wapp.
 *
 * Messages (wapp -> host) -> map of UI field updates:
 *   atm.list                                              -> {atm_coins, atm_status}
 *   atm.npub                                              -> {atm_npub}
 *   atm.create  {singular,plural,code,symbol,desc,picture,exp,reward}
 *                                                         -> {atm_coins, atm_status, atm_descriptor}
 *   atm.faucet  {coinId,to,amount}                        -> {atm_coins, atm_status}
 *   atm.addatm  {coinId,npub}                             -> {atm_coins, atm_status}
 *   atm.descriptor {coinId}                               -> {atm_descriptor, atm_status}
 */
import 'package:reticulum/reticulum.dart';

import '../../profile/profile_service.dart';
import '../../profile/profile_storage.dart';
import '../../services/log_service.dart';
import 'coin_host_bridge.dart' show CoinHostBridge, CoinMeta;
import '../../services/i18n/core_i18n.dart';

/// A coin this device operates an ATM for.
class _AtmCoin {
  final String coinId;
  CoinMeta meta;
  final String masterPriv; // coin administrator key (signs issuance)
  final String seed; // mint keyset derivation seed
  final int exp; // max denomination exponent
  Map<String, dynamic> rules; // assignment/faucet rules
  final List<String> atms; // trusted ATM pubkeys (incl. this operator)
  int issued; // total distributed
  List<dynamic> blocksJson; // persisted chain blocks

  CoinMintKeys? _mint;
  AtmChain? _chain;

  _AtmCoin({
    required this.coinId,
    required this.meta,
    required this.masterPriv,
    required this.seed,
    required this.exp,
    required this.rules,
    required this.atms,
    required this.issued,
    required this.blocksJson,
  });

  CoinMintKeys get mint =>
      _mint ??= CoinMintKeys.derive(coinId, seed, maxExp: exp);
  CoinKeyset get keyset => mint.public;

  Map<String, dynamic> toReg() => {
        'coinId': coinId,
        'meta': meta.toJson(),
        'masterPriv': masterPriv,
        'seed': seed,
        'exp': exp,
        'rules': rules,
        'atms': atms,
        'issued': issued,
      };

  static _AtmCoin? fromReg(Object? o) {
    if (o is! Map) return null;
    final coinId = o['coinId'];
    final masterPriv = o['masterPriv'];
    final seed = o['seed'];
    if (coinId is! String || masterPriv is! String || seed is! String) {
      return null;
    }
    return _AtmCoin(
      coinId: coinId,
      meta: CoinMeta.fromJson(o['meta']),
      masterPriv: masterPriv,
      seed: seed,
      exp: o['exp'] is int ? o['exp'] as int : 10,
      rules: o['rules'] is Map
          ? Map<String, dynamic>.from(o['rules'] as Map)
          : <String, dynamic>{},
      atms: (o['atms'] is List)
          ? List<String>.from((o['atms'] as List).map((e) => e.toString()))
          : <String>[],
      issued: o['issued'] is int ? o['issued'] as int : 0,
      blocksJson: const [],
    );
  }
}

class AtmHostBridge {
  AtmHostBridge(this._storage, {String? operatorPriv})
      : _opPrivOverride = operatorPriv;

  final ProfileStorage _storage;
  final String? _opPrivOverride; // test injection; null => active profile
  final Map<String, _AtmCoin> _coins = {};
  bool _loaded = false;

  static const String _registryFile = 'atm_coins.json';
  String _chainFile(String coinId) => 'atm_chain_$coinId.json';

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    final data = await _storage.readJson(_registryFile);
    final list = data?['coins'];
    if (list is List) {
      for (final e in list) {
        final coin = _AtmCoin.fromReg(e);
        if (coin == null) continue;
        final chainData = await _storage.readJson(_chainFile(coin.coinId));
        final blocks = chainData?['blocks'];
        if (blocks is List) coin.blocksJson = blocks;
        _coins[coin.coinId] = coin;
      }
    }
  }

  // ── identity ────────────────────────────────────────────────────────────────

  String? get _operatorPriv {
    if (_opPrivOverride != null) return _opPrivOverride;
    final nsec = ProfileService.instance.activeProfile?.nsec;
    if (nsec == null || nsec.isEmpty) return null;
    try {
      return NostrCrypto.decodeNsec(nsec);
    } catch (_) {
      return null;
    }
  }

  String? get _operatorPub {
    final p = _operatorPriv;
    return p == null ? null : NostrCrypto.derivePublicKey(p);
  }

  // ── dispatch ────────────────────────────────────────────────────────────────

  Map<String, Object?> handle(String type, Map<String, dynamic> data) {
    switch (type) {
      case 'atm.list':
        return _list();
      case 'atm.npub':
        final pub = _operatorPub;
        return {'atm_npub': pub == null ? '' : NostrCrypto.encodeNpub(pub)};
      case 'atm.create':
        return _create(data);
      case 'atm.faucet':
        return _faucet((data['coinId'] ?? '').toString(),
            (data['to'] ?? '').toString(), data['amount']);
      case 'atm.addatm':
        return _addAtm((data['coinId'] ?? '').toString(),
            (data['npub'] ?? '').toString());
      case 'atm.descriptor':
        return _descriptor((data['coinId'] ?? '').toString());
      default:
        return const {};
    }
  }

  // ── operations ──────────────────────────────────────────────────────────────

  Map<String, Object?> _create(Map<String, dynamic> data) {
    final opPub = _operatorPub;
    if (opPub == null) return _status(tr('coin.atm.no_profile'));
    final meta = CoinMeta(
      singular: (data['singular'] ?? '').toString().trim(),
      plural: (data['plural'] ?? '').toString().trim(),
      code: (data['code'] ?? '').toString().trim(),
      symbol: (data['symbol'] ?? '').toString().trim(),
      desc: (data['desc'] ?? '').toString().trim(),
      picture: (data['picture'] ?? '').toString().trim(),
    );
    if (meta.singular.isEmpty && meta.plural.isEmpty && meta.code.isEmpty) {
      return _status(tr('coin.atm.name_coin'));
    }
    final exp = _int(data['exp'], 10).clamp(0, 20);
    final master = NostrCrypto.generateKeyPair();
    final seed = NostrCrypto.generateKeyPair().privateKeyHex;
    final coin = _AtmCoin(
      coinId: master.publicKeyHex,
      meta: meta,
      masterPriv: master.privateKeyHex,
      seed: seed,
      exp: exp,
      rules: {
        'reward': _int(data['reward'], 1),
        'cap': _int(data['cap'], 0),
        'window': _int(data['window'], 86400),
      },
      atms: [opPub],
      issued: 0,
      blocksJson: const [],
    );
    _coins[coin.coinId] = coin;
    _persistRegistry();
    final out = _list();
    out['atm_status'] =
        'Created ${meta.displayName} — share its descriptor or distribute.';
    out['atm_descriptor'] = _descriptorOf(coin);
    return out;
  }

  Map<String, Object?> _faucet(String coinId, String to, Object? amountRaw) {
    final coin = _coins[
        coinId.isEmpty && _coins.length == 1 ? _coins.keys.first : coinId];
    if (coin == null) return _status(tr('coin.atm.pick_yours'));
    final opPriv = _operatorPriv;
    if (opPriv == null) return _status(tr('coin.atm.no_operator_key'));
    final amount = _int(amountRaw, 0);
    if (amount <= 0) return _status(tr('coin.amount_positive'));
    if (to.trim().isEmpty) return _status(tr('coin.recipient_npub'));
    String toHex;
    try {
      toHex =
          to.startsWith('npub') ? NostrCrypto.decodeNpub(to.trim()) : to.trim();
    } catch (_) {
      return _status(tr('coin.invalid_recipient'));
    }
    final chain = _chainFor(coin);
    if (chain == null) return _status(tr('coin.atm.ledger_closed'));
    final nonce = 'g:${chain.blocks.length}:$amount';
    final grant = buildGrantTx(coin.coinId, coin.masterPriv, toHex, amount, nonce);
    final block = chain.produceBlock(opPriv, [grant]);
    if (block == null) return _status(tr('coin.atm.rejected'));
    coin.issued += amount;
    _persistChain(coin, chain);
    _persistRegistry();
    final out = _list();
    out['atm_status'] =
        'Distributed ${coin.meta.amount(amount)} — ledger height ${chain.state.height}.';
    return out;
  }

  Map<String, Object?> _addAtm(String coinId, String npub) {
    final coin = _coins[coinId];
    if (coin == null) return _status(tr('coin.atm.pick_yours'));
    String hex;
    try {
      hex = npub.startsWith('npub')
          ? NostrCrypto.decodeNpub(npub.trim())
          : npub.trim();
    } catch (_) {
      return _status(tr('coin.atm.invalid_npub'));
    }
    if (hex.isEmpty) return _status(tr('coin.atm.enter_npub'));
    if (!coin.atms.contains(hex)) {
      coin.atms.add(hex);
      _persistRegistry();
      return _status(tr('coin.atm.trusted', {'coin': coin.meta.displayName}));
    }
    return _status(tr('coin.atm.already_trusted'));
  }

  Map<String, Object?> _descriptor(String coinId) {
    final coin = _coins[
        coinId.isEmpty && _coins.length == 1 ? _coins.keys.first : coinId];
    if (coin == null) return _status(tr('coin.atm.pick_yours'));
    return {
      'atm_descriptor': _descriptorOf(coin),
      'atm_status': tr('coin.atm.descriptor_ready')
    };
  }

  // ── view + helpers ───────────────────────────────────────────────────────────

  String _descriptorOf(_AtmCoin coin) =>
      CoinHostBridge.encodeDescriptor(coin.meta, coin.keyset);

  AtmChain? _chainFor(_AtmCoin coin) {
    if (coin._chain != null) return coin._chain;
    final op = _operatorPub;
    if (op == null) return null;
    final chain = AtmChain(coin.coinId, coin.keyset, [op]);
    for (final bj in coin.blocksJson) {
      final b = AtmBlock.fromJson(bj);
      if (b != null) chain.appendBlock(b);
    }
    coin._chain = chain;
    return chain;
  }

  Map<String, Object?> _list() => {'atm_coins': _sections()};

  Map<String, Object?> _status(String status) {
    final out = _list();
    out['atm_status'] = status;
    return out;
  }

  List<Map<String, dynamic>> _sections() {
    final items = <Map<String, dynamic>>[];
    for (final c in _coins.values) {
      final height = c.blocksJson.length;
      items.add({
        'id': c.coinId,
        'avatar': c.meta.avatar,
        'title': c.meta.displayName,
        'subtitle':
            'issued ${c.issued}  ·  ledger $height blocks  ·  ${c.atms.length} ATM(s)',
        if (c.meta.code.isNotEmpty) 'tags': [c.meta.code],
      });
    }
    return [
      {'title': tr('coin.atm.your_coins'), 'items': items}
    ];
  }

  /// Writes started and not yet finished.
  ///
  /// `writeJson` returns a Future and both persist calls threw it away, so
  /// `atm.create` answered the UI before the coin was on disk — and a reload
  /// inside that window found no coin at all. It surfaced as a test that slept
  /// 80ms and hoped, failing about one run in five on a loaded machine, but
  /// the sleep was covering for the app: kill it in that window and a minted
  /// coin is simply gone.
  final List<Future<void>> _writes = [];

  /// Completes when every write started so far has landed. A caller that is
  /// about to reload — or a test that is about to assert on what was
  /// persisted — awaits this instead of guessing a delay.
  Future<void> get flushed async {
    while (_writes.isNotEmpty) {
      final batch = List<Future<void>>.of(_writes);
      _writes.clear();
      await Future.wait(batch);
    }
  }

  void _track(Future<void> write) {
    _writes.add(write.catchError((Object e) {
      LogService.instance.add('ATM: write failed: $e');
    }));
  }

  /// The last write queued per file. Two writes of one file started
  /// together land in any order (each is an open, truncate and write of its
  /// own), so `atm.create` then `atm.faucet` sometimes left the registry
  /// with the older `issued 0` (CI, 2026-12-12). Each write of a file waits
  /// for the one before it.
  final Map<String, Future<void>> _lastWrite = {};

  void _writeJson(String path, Map<String, dynamic> data) {
    final before = _lastWrite[path] ?? Future<void>.value();
    final write = before.then((_) => _storage.writeJson(path, data));
    _lastWrite[path] = write.catchError((Object _) {});
    _track(write);
  }

  void _persistRegistry() {
    _writeJson(
        _registryFile, {'coins': [for (final c in _coins.values) c.toReg()]});
  }

  void _persistChain(_AtmCoin coin, AtmChain chain) {
    final blocks = [for (final b in chain.blocks) b.toJson()];
    coin.blocksJson = blocks;
    _writeJson(_chainFile(coin.coinId), {'blocks': blocks});
  }

  static int _int(Object? v, int fallback) {
    if (v is int) return v;
    return int.tryParse((v ?? '').toString().trim()) ?? fallback;
  }
}
