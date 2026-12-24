// Web / no-dart:io stub for LocationService — no device GPS available.
class LocationService {
  LocationService._();
  static final LocationService instance = LocationService._();

  /// No-op; there is no platform location source here.
  void ensureStarted() {}

  /// Always unavailable.
  int? get latE7 => null;
  int? get lonE7 => null;

  /// No device GPS on web — always null.
  Future<({double lat, double lon})?> currentPosition() async => null;

  /// No device GPS on web: a screen starts without a position.
  Future<({double lat, double lon})?> quickPosition({
    Duration maxAge = const Duration(minutes: 30),
    Duration timeLimit = const Duration(seconds: 10),
  }) async =>
      null;

  /// No device GPS on web: never a fix for a peer.
  Future<({double lat, double lon, double acc, int ageMs})?> fixForPeer({
    Duration maxAge = const Duration(minutes: 5),
    Duration timeLimit = const Duration(seconds: 20),
    bool olderOk = false,
  }) async =>
      null;
}
