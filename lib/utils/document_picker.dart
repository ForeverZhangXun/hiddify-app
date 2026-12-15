import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:hiddify/utils/platform_utils.dart';

const _host = MethodChannel('com.hiddify.app/platform');

Future<({String name, Uint8List bytes})?> pickDocument({bool jsonOnly = false}) async {
  if (PlatformUtils.isHarmonyOS) {
    final data = await _host.invokeMapMethod<String, Object>('select_document', {'jsonOnly': jsonOnly});
    if (data == null) return null;
    if (data case {'name': final String name, 'bytes': final Uint8List bytes}) {
      return (name: name, bytes: bytes);
    }
    throw const FormatException('Invalid document response');
  }
  final file = await FilePicker.pickFile(
    type: jsonOnly ? FileType.custom : FileType.any,
    allowedExtensions: jsonOnly ? ['json'] : null,
  );
  if (file == null) return null;
  return (name: file.name, bytes: await file.readAsBytes());
}

Future<Uri?> saveDocument({required String fileName, required Uint8List bytes}) async {
  if (PlatformUtils.isHarmonyOS) {
    final uri = await _host.invokeMethod<String>('save_document', {'name': fileName, 'bytes': bytes});
    return uri == null ? null : Uri.parse(uri);
  }
  return await FilePicker.saveFile(fileName: fileName, bytes: bytes);
}
