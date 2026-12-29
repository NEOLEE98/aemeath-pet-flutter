import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:aemeath_pet/platform/windows_settings_ipc.dart';

void main() {
  group('WindowsIpcLaunchConfig', () {
    test('round-trips through CLI arguments', () {
      const config = WindowsIpcLaunchConfig(port: 43210, token: 'abc123');
      final args = config.toSettingsArgs();

      expect(args, contains(kWindowsSettingsFlag));
      final parsed = WindowsIpcLaunchConfig.fromArgs(args);
      expect(parsed, isNotNull);
      expect(parsed!.port, 43210);
      expect(parsed.token, 'abc123');
    });

    test('returns null for missing or invalid arguments', () {
      expect(WindowsIpcLaunchConfig.fromArgs(const []), isNull);
      expect(
        WindowsIpcLaunchConfig.fromArgs(const ['--settings', '--ipc-port=0']),
        isNull,
      );
      expect(
        WindowsIpcLaunchConfig.fromArgs(
          const ['--settings', '--ipc-port=1234', '--ipc-token='],
        ),
        isNull,
      );
    });
  });

  group('Windows loopback IPC', () {
    test('syncs settings and focus between host and child client', () async {
      final host = WindowsMainSettingsHost();
      final child = WindowsSettingsChildClient();
      addTearDown(() async {
        await child.close();
        await host.closeAll();
      });

      final appliedOnMain = Completer<Map<dynamic, dynamic>>();
      final reloadedOnMain = Completer<void>();
      final config = await host.ensureStarted(
        onApplySettings: (map) {
          if (!appliedOnMain.isCompleted) {
            appliedOnMain.complete(map);
          }
        },
        onReloadSettings: () {
          if (!reloadedOnMain.isCompleted) {
            reloadedOnMain.complete();
          }
        },
      );

      final appliedOnSettings = Completer<Map<dynamic, dynamic>>();
      var focusedCount = 0;
      var closedCount = 0;
      await child.start(
        mainConfig: config,
        onFocus: () => focusedCount += 1,
        onClose: () => closedCount += 1,
        onApplySettings: (map) {
          if (!appliedOnSettings.isCompleted) {
            appliedOnSettings.complete(map);
          }
        },
      );

      final sentApply = await child.sendToMain('applySettings', {
        'petScale': 1.5,
        'clickThrough': true,
      });
      expect(sentApply, isTrue);
      final mainMap = await appliedOnMain.future.timeout(
        const Duration(seconds: 2),
      );
      expect(mainMap['petScale'], 1.5);
      expect(mainMap['clickThrough'], isTrue);

      final sentReload = await child.sendToMain('reloadSettings');
      expect(sentReload, isTrue);
      await reloadedOnMain.future.timeout(const Duration(seconds: 2));

      final pushedToSettings = await host.notifySettingsWindow({
        'launchAtStartup': true,
      });
      expect(pushedToSettings, isTrue);
      final settingsMap = await appliedOnSettings.future.timeout(
        const Duration(seconds: 2),
      );
      expect(settingsMap['launchAtStartup'], isTrue);

      // Invalid token must be rejected.
      final wrongClient = WindowsSettingsChildClient();
      addTearDown(wrongClient.close);
      await wrongClient.start(
        mainConfig: WindowsIpcLaunchConfig(
          port: config.port,
          token: 'wrong-token',
        ),
        onFocus: () {},
        onClose: () {},
      );
      expect(await wrongClient.sendToMain('reloadSettings'), isFalse);

      await host.closeAll();
      expect(closedCount, 1);
      expect(focusedCount, 0);
    });
  });
}
