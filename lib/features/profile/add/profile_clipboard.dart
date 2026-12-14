import 'package:flutter/services.dart';

const _harmonyHost = MethodChannel('com.hiddify.app/platform');

/// Null means the HarmonyOS paste dialog was dismissed. Empty means the user
/// attempted to paste, but the clipboard did not contain importable text.
Future<String?> readProfileClipboard({required bool harmony}) async {
  final text = harmony
      ? await _harmonyHost.invokeMethod<String>('paste_profile')
      : (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
  if (text == null) return null;
  return text.trim().isEmpty ? '' : text;
}
