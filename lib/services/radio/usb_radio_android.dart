import 'package:flutter/services.dart';
import 'package:xprs_core/src/platform/usb_radio.dart';

/// Android's USB host behind the core's [UsbRadioHost] (UsbRadio.kt).
class AndroidUsbRadioHost implements UsbRadioHost {
  AndroidUsbRadioHost() {
    _channel.setMethodCallHandler((c) async {
      if (c.method == 'changed') _changed?.call();
    });
  }
  static const MethodChannel _channel = MethodChannel('com.xprs.app/usb_radio');
  void Function()? _changed;

  @override
  Future<List<UsbRadioFound>> list(List<int> kinds) async => [
        for (final d in await _channel.invokeListMethod<Map<Object?, Object?>>('list', {'kinds': kinds}) ?? const [])
          UsbRadioFound(
              name: '${d['name']}',
              vendor: d['vendor'] as int,
              product: d['product'] as int,
              label: '${d['label'] ?? ''}',
              allowed: d['allowed'] == true),
      ];

  @override
  Future<bool> allow(String name) async => await _channel.invokeMethod<bool>('allow', {'name': name}) ?? false;

  @override
  Future<int> open(String name) async => await _channel.invokeMethod<int>('open', {'name': name}) ?? -1;

  @override
  Future<void> close(String name) => _channel.invokeMethod<void>('close', {'name': name});

  @override
  set onChanged(void Function()? f) => _changed = f;
}
