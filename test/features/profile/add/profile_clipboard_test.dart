import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/features/profile/add/profile_clipboard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const harmonyChannel = MethodChannel('com.hiddify.app/platform');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const link = 'https://example.invalid/test-subscription';

  tearDown(() {
    messenger.setMockMethodCallHandler(harmonyChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('HarmonyOS uses the native paste action without reading the regular Flutter clipboard', () async {
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) => fail('Unexpected permission-based clipboard request: ${call.method}'),
    );
    messenger.setMockMethodCallHandler(harmonyChannel, (call) async {
      expect(call.method, 'paste_profile');
      return link;
    });
    expect(await readProfileClipboard(harmony: true), link);
  });

  test('empty text and dismiss are distinguishable', () async {
    messenger.setMockMethodCallHandler(harmonyChannel, (_) async => ' \n');
    expect(await readProfileClipboard(harmony: true), '');
    messenger.setMockMethodCallHandler(harmonyChannel, (_) async => null);
    expect(await readProfileClipboard(harmony: true), isNull);
  });

  test('paste failures are not converted into empty subscriptions', () async {
    messenger.setMockMethodCallHandler(
      harmonyChannel,
      (_) => Future<Object?>.error(PlatformException(code: 'PASTE_UNAVAILABLE')),
    );
    await expectLater(
      readProfileClipboard(harmony: true),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'PASTE_UNAVAILABLE')),
    );
  });

  test('other platforms keep the regular clipboard path', () async {
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      expect(call.method, 'Clipboard.getData');
      return <String, String>{'text': link};
    });
    expect(await readProfileClipboard(harmony: false), link);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    expect(await readProfileClipboard(harmony: false), '');
  });
}
