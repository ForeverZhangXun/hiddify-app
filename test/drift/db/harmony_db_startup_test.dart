import 'dart:io';

import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/db/db.dart';
import 'package:hiddify/core/db/db_error_prompt.dart';
import 'package:hiddify/core/localization/translations.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const host = MethodChannel('com.hiddify.app/platform');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  test('HarmonyDB opens and reopens without using the path_provider plugin', () async {
    final root = await Directory.systemTemp.createTemp('hiddify-harmony-db-');
    final files = Directory('${root.path}/files');
    final cache = Directory('${root.path}/cache');
    final messenger = binding.defaultBinaryMessenger;
    var legacyCalls = 0;
    messenger.setMockMethodCallHandler(host, (call) async {
      expect(call.method, 'get_paths');
      return {'base': files.path, 'working': files.path, 'temp': cache.path};
    });
    messenger.setMockMethodCallHandler(pathProvider, (_) async {
      legacyCalls++;
      throw MissingPluginException('No legacy plugin on HarmonyOS');
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(host, null);
      messenger.setMockMethodCallHandler(pathProvider, null);
      await root.delete(recursive: true);
    });

    final options = Db.nativeOptions(harmonyOS: true);
    expect(await options.tempDirectoryPath!(), cache.path);
    for (var i = 0; i < 2; i++) {
      final db = Db(driftDatabase(name: 'db', native: options));
      try {
        expect(await db.customSelect('SELECT 1 AS value').getSingle().then((row) => row.read<int>('value')), 1);
      } finally {
        await db.close();
      }
    }
    expect(await File('${files.path}/db.sqlite').exists(), isTrue);
    expect(legacyCalls, 0);
    expect(Db.nativeOptions(harmonyOS: false).tempDirectoryPath, isNull);
  });

  testWidgets('platform storage error offers no data-wipe action', (tester) async {
    final t = AppLocale.en.buildSync();
    showDbStartupFailure(AppLocale.en, t, MissingPluginException('path_provider'));
    await tester.pumpAndSettle();
    expect(find.text(t.dialogs.dbStartupFailure.title), findsOneWidget);
    expect(find.text(t.dialogs.dbBroken.wipeData), findsNothing);
    expect(find.text(t.dialogs.dbBroken.copyError), findsOneWidget);
  });
}
