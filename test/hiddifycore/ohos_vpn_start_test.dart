import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/hiddifycore/core_interface/ohos_vpn_start.dart';

void main() {
  test('an authenticated extension may become ready before the system start reply', () async {
    final launch = Completer<void>();
    final result = await waitForOhosVpnStart(ready: Future.value('certificate'), launch: launch.future);
    expect(result, 'certificate');
    launch.complete();
  });

  test('system authorization alone is not VPN readiness', () async {
    final ready = Completer<String>();
    var finished = false;
    final result = waitForOhosVpnStart(ready: ready.future, launch: Future<void>.value()).then((value) {
      finished = true;
      return value;
    });
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    ready.complete('certificate');
    expect(await result, 'certificate');
  });

  test('OS refusal is returned without waiting for the extension timeout', () async {
    final ready = Completer<String>();
    final launch = Completer<void>();
    final assertion = expectLater(
      waitForOhosVpnStart(ready: ready.future, launch: launch.future),
      throwsA(isA<PlatformException>()),
    );
    launch.completeError(PlatformException(code: 'VPN_START'));
    await assertion;
    ready.completeError(TimeoutException('extension not started'));
  });
}
