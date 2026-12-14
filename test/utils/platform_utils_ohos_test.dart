import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/utils/platform_utils.dart';

void main() {
  test('native HarmonyOS is distinct from Android and desktop operating systems', () {
    expect(PlatformUtils.isHarmonyOSName('ohos'), isTrue);
    for (final platform in ['android', 'ios', 'linux', 'macos', 'windows', 'fuchsia', '']) {
      expect(PlatformUtils.isHarmonyOSName(platform), isFalse, reason: platform);
    }
  });
}
