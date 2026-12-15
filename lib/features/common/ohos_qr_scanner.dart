import 'package:flutter/services.dart';

const _host = MethodChannel('com.hiddify.app/platform');
bool _scanning = false;

/// Scan Kit handles both camera and album input. Cancellation is silent.
Future<String?> scanHarmonyQrCode({required void Function() onFailure}) async {
  if (_scanning) return null;
  _scanning = true;
  try {
    final value = await _host.invokeMethod<String>('scan_qr');
    if (value == null || value.trim().isNotEmpty) return value;
  } on PlatformException {
    onFailure();
    return null;
  } on MissingPluginException {
    onFailure();
    return null;
  } finally {
    _scanning = false;
  }
  onFailure();
  return null;
}
