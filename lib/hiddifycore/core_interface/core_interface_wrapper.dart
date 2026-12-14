import 'dart:io';

import 'package:hiddify/hiddifycore/core_interface/core_interface.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_desktop.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_desktop_tun.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_macos.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_mobile.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_ohos.dart';
import 'package:hiddify/utils/platform_utils.dart';

CoreInterface getCoreInterface() {
  if (PlatformUtils.isHarmonyOS) return CoreInterfaceOhos();
  if (Platform.isAndroid || Platform.isIOS) {
    return CoreInterfaceMobile();
  }
  if (Platform.isMacOS) return CoreInterfaceMacOS();
  if (Platform.isWindows || Platform.isLinux) return CoreInterfaceDesktopTun();
  return CoreInterfaceDesktop();
}
