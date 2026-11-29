/*
 * Plain values shared by share_app_service_io.dart and its web stub.
 */

import 'package:xprs_core/src/services/xprs/xprs_station_api.dart';

class ShareApkInfo {
  final String path;
  final int splits;
  final int size;
  final String abi;
  const ShareApkInfo(
      {required this.path,
      required this.splits,
      required this.size,
      required this.abi});
  bool get shareable => path.isNotEmpty && splits == 0;
}

class ShareAppException implements Exception {
  final String code;
  const ShareAppException(this.code);
  @override
  String toString() => 'ShareAppException($code)';
}

/// How good an interface is for a visitor next to us (lower is better),
/// or null to leave it out. Android, Linux, macOS and Windows names.
int? shareInterfaceRank(String name) {
  const rank = {'hotspot': 0, 'wifi': 1, 'cable': 2, 'usb': 3, 'other': 3};
  // A tunnel, mobile data or a virtual bridge: no rank, left out.
  return rank[xprsNetKind(name)];
}
