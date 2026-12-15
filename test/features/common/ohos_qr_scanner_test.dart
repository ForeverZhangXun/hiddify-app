import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/features/common/ohos_qr_scanner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const host = MethodChannel('com.hiddify.app/platform');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const link = 'https://example.invalid/profile?a=b%2Bc';
  var failures = 0;

  Future<String?> scan() => scanHarmonyQrCode(onFailure: () => failures++);

  setUp(() => failures = 0);
  tearDown(() => messenger.setMockMethodCallHandler(host, null));

  test('returns the original Scan Kit payload without decoding the URL', () async {
    messenger.setMockMethodCallHandler(host, (call) async {
      expect(call.method, 'scan_qr');
      expect(call.arguments, isNull);
      return link;
    });
    expect(await scan(), link);
    expect(failures, 0);
  });

  test('ignores repeated taps and allows another scan after cancellation', () async {
    final pending = Completer<String?>();
    var calls = 0;
    messenger.setMockMethodCallHandler(host, (_) async {
      calls++;
      return calls == 1 ? await pending.future : link;
    });
    final first = scan();
    expect(await scan(), isNull);
    pending.complete(null);
    expect(await first, isNull);
    expect(await scan(), link);
    expect(calls, 2);
    expect(failures, 0);
  });

  test('rejects blank results and reports Scan Kit errors without blocking another scan', () async {
    messenger.setMockMethodCallHandler(host, (_) async => '   ');
    expect(await scan(), isNull);
    expect(failures, 1);
    messenger.setMockMethodCallHandler(host, (_) async => throw PlatformException(code: 'QR_SCAN_FAILED'));
    expect(await scan(), isNull);
    expect(failures, 2);
    messenger.setMockMethodCallHandler(host, (_) async => link);
    expect(await scan(), link);
    expect(failures, 2);
  });

  test('reports a missing host instead of opening the unsupported Flutter scanner', () async {
    expect(await scan(), isNull);
    expect(failures, 1);
  });
}
