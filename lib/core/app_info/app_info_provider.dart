import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hiddify/core/model/app_info_entity.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'app_info_provider.g.dart';

@Riverpod(keepAlive: true)
Environment environment(Ref ref) => throw Exception("override environmentProvider");

@Riverpod(keepAlive: true)
class AppInfo extends _$AppInfo {
  @override
  Future<AppInfoEntity> build() async {
    final packageInfo = await _readPackageInfo();
    final environment = ref.watch(environmentProvider);
    return AppInfoEntity(
      name: packageInfo.appName,
      version: packageInfo.version,
      buildNumber: packageInfo.buildNumber,
      release: Release.read(),
      operatingSystem: kIsWeb ? "web" : Platform.operatingSystem,
      operatingSystemVersion: kIsWeb ? "web" : Platform.operatingSystemVersion,
      environment: environment,
    );
  }

  Future<PackageInfo> _readPackageInfo() async {
    if (!PlatformUtils.isHarmonyOS) return PackageInfo.fromPlatform();
    final info = await const MethodChannel('com.hiddify.app/platform').invokeMapMethod<String, String>('get_app_info');
    if (info == null || info['version'] == null || info['buildNumber'] == null) {
      throw StateError('HarmonyOS returned incomplete application information.');
    }
    return PackageInfo(
      appName: info['name'] ?? 'Hiddify',
      packageName: '',
      version: info['version']!,
      buildNumber: info['buildNumber']!,
    );
  }
}
