import 'dart:io';

import 'package:multi_window_manager/multi_window_manager.dart';

import '../models/window_args.dart';
import 'windows_settings_ipc.dart';

final WindowsMainSettingsHost windowsMainSettingsHost =
    WindowsMainSettingsHost();
final WindowsSettingsChildClient windowsSettingsChildClient =
    WindowsSettingsChildClient();

Future<MultiWindowManager?> findDesktopWindow(String type) async {
  final current = MultiWindowManager.current;
  final windowIds = await MultiWindowManager.getAllAliveEngineIds();
  for (final windowId in windowIds) {
    if (windowId == current.id) continue;
    try {
      final result = await current.invokeMethodToWindow(
        windowId,
        'getWindowType',
      );
      if (result == type) {
        return MultiWindowManager.fromWindowId(windowId);
      }
    } catch (_) {
      // The window may have closed while the registry was being inspected.
    }
  }
  return null;
}

Future<void> openOrFocusSettingsWindow() async {
  if (Platform.isWindows) {
    await windowsMainSettingsHost.openOrFocusSettings();
    return;
  }

  var window = await findDesktopWindow(WindowArgs.typeSettings);
  final created = window == null;
  window ??= await MultiWindowManager.createWindow([
    WindowArgs.settings.toJsonString(),
  ]);
  if (window == null) {
    throw StateError('Unable to create the settings window.');
  }
  if (!created) {
    await window.show();
    await window.focus();
  }
}

Future<dynamic> invokeMainWindow(
  String method, [
  dynamic arguments,
]) {
  if (Platform.isWindows && windowsSettingsChildClient.isConnected) {
    return windowsSettingsChildClient.sendToMain(method, arguments);
  }
  return MultiWindowManager.current.invokeMethodToWindow(
    0,
    method,
    arguments,
  );
}

Future<void> notifySettingsWindowIfOpen(Map<String, dynamic> settingsMap) async {
  if (!Platform.isWindows) {
    return;
  }
  await windowsMainSettingsHost.notifySettingsWindow(settingsMap);
}

Future<void> shutdownWindowsSettingsHost() async {
  if (!Platform.isWindows) {
    return;
  }
  await windowsMainSettingsHost.closeAll();
}
