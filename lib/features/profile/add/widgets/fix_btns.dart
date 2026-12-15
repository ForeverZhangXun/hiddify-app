import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/features/profile/add/profile_clipboard.dart';
import 'package:hiddify/features/profile/add/widgets/widgets.dart';
import 'package:hiddify/features/profile/notifier/profile_notifier.dart';
import 'package:hiddify/features/screen_qr/notifier/screen_qr_notifier.dart';
import 'package:hiddify/utils/document_picker.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// The file types a profile can be imported from.
const profileFileExtensions = ['txt', 'json', 'yaml', 'yml', 'conf', 'ovpn', 'zip'];

/// Opens the file picker for a profile file.
///
/// On Android and iOS file_picker turns each extension into a system file type (a MIME type,
/// a UTI) and drops the ones the system has none for, such as conf and ovpn, which grays out
/// WireGuard and OpenVPN files. There the picker shows all files; the import reads the
/// content, not the name.
Future<PlatformFile?> pickProfileFile({TargetPlatform? platform}) {
  final filterByExtension = switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => false,
    _ => true,
  };
  return FilePicker.pickFile(
    type: filterByExtension ? FileType.custom : FileType.any,
    allowedExtensions: filterByExtension ? profileFileExtensions : null,
  );
}

class FixBtns extends ConsumerWidget {
  const FixBtns({super.key, required this.height, this.canScan = true});
  final double height;

  /// False on a device with no camera to scan a QR code with, such as a TV.
  final bool canScan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;

    final isDesktop = PlatformUtils.isDesktop;
    // the buttons grow together when one needs more than its square
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Gap(AddProfileModalConst.fixBtnsGap),
          FixBtn(
            key: const ValueKey('add_from_clipboard_button'),
            height: height,
            title: t.common.clipboard,
            icon: Icons.content_paste,
            onTap: () async {
              String? text;
              try {
                text = await readProfileClipboard(harmony: PlatformUtils.isHarmonyOS);
              } on PlatformException {
                if (context.mounted) {
                  ref
                      .read(inAppNotificationControllerProvider)
                      .showErrorToast(t.pages.profiles.msg.clipboardUnavailable);
                }
                return;
              } on MissingPluginException {
                if (context.mounted) {
                  ref
                      .read(inAppNotificationControllerProvider)
                      .showErrorToast(t.pages.profiles.msg.clipboardUnavailable);
                }
                return;
              }
              if (!context.mounted || text == null) return;
              if (text.isEmpty) {
                ref.read(inAppNotificationControllerProvider).showErrorToast(t.pages.profiles.msg.clipboardEmpty);
                return;
              }
              await ref.read(addProfileNotifierProvider.notifier).addClipboard(text);
            },
          ),
          const Gap(AddProfileModalConst.fixBtnsGap),
          FixBtn(
            key: const ValueKey('add_from_file_button'),
            height: height,
            title: t.common.file,
            icon: Icons.insert_drive_file,
            onTap: () async {
              try {
                final ({String name, Uint8List bytes})? document;
                if (PlatformUtils.isHarmonyOS) {
                  document = await pickDocument();
                } else {
                  final picked = await pickProfileFile();
                  if (picked == null) return;
                  document = (name: picked.name, bytes: await picked.readAsBytes());
                }
                if (!context.mounted || document == null) return;
                final notifier = ref.read(addProfileNotifierProvider.notifier);
                final zip = RegExp(r'\.zip$', caseSensitive: false);
                if (zip.hasMatch(document.name)) {
                  notifier.addArchive(document.bytes, name: document.name.replaceFirst(zip, ''));
                } else {
                  notifier.addClipboard(decodeTextBytes(document.bytes));
                }
              } catch (_) {
                if (context.mounted) {
                  ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.import.failure);
                }
              }
            },
          ),
          if (canScan) ...[
            const Gap(AddProfileModalConst.fixBtnsGap),
            FixBtn(
              key: const ValueKey('add_by_qr_code_button'),
              height: height,
              // a desktop reads the codes on its screen, a phone with its camera
              title: isDesktop ? t.pages.profiles.fromScreen.button : t.common.qrCode,
              icon: Icons.qr_code_scanner,
              onTap: () async {
                final add = ref.read(addProfileNotifierProvider.notifier);
                if (isDesktop) {
                  for (final code in await ref.read(screenQrNotifierProvider.notifier).scan()) {
                    await add.addClipboard(code);
                  }
                  return;
                }
                final cr = await ref.read(dialogNotifierProvider.notifier).showQrScanner();
                if (!context.mounted || cr == null) return;
                await add.addClipboard(cr);
              },
            ),
          ],
          const Gap(AddProfileModalConst.fixBtnsGap),
          FixBtn(
            key: const ValueKey('add_manually_button'),
            height: height,
            title: t.common.manually,
            icon: Icons.add,
            onTap: () {
              ref.read(addProfilePageNotifierProvider.notifier).goManual();
            },
          ),
          const Gap(AddProfileModalConst.fixBtnsGap),
        ],
      ),
    );
  }
}
