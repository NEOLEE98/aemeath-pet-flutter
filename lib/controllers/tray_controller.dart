import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart' show VoidCallback, WidgetsBinding;
import 'package:multi_window_manager/multi_window_manager.dart';
import 'package:tray_manager/tray_manager.dart';

import '../l10n/app_localizations.dart';
import '../l10n/locale_utils.dart';
import '../models/app_settings.dart';
import '../platform/desktop_window_service.dart';

class TrayController {
  TrayController({
    required this.controller,
    required this.onOpenSettings,
  });

  final SettingsController controller;
  final VoidCallback onOpenSettings;
  TrayIcon? _trayIcon;
  Image? _icon;
  Menu? _menu;
  List<MenuItem> _menuItems = const [];
  ListenerId? _trayListenerId;
  bool? _windowShownOverride;
  bool _disposed = false;

  Future<void> init() async {
    final trayIcon = TrayIcon.create();
    if (trayIcon == null) return;
    _trayIcon = trayIcon;
    trayIcon.setContextMenuTrigger(ContextMenuTrigger.clicked);
    _trayListenerId = trayIcon.addListener(_onTrayIconEvent);

    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      _windowShownOverride = true;
    }
    _setIcon(trayIcon);
    await refresh();
    trayIcon.setVisible(true);
    Future.delayed(const Duration(milliseconds: 300), refresh);
  }

  void dispose() {
    _disposed = true;
    final listenerId = _trayListenerId;
    if (listenerId != null) {
      _trayIcon?.removeListener(listenerId);
      _trayListenerId = null;
    }
    _disposeMenuLater(_menu, _menuItems);
    _menu = null;
    _menuItems = const [];
    _icon?.dispose();
    _icon = null;
    _trayIcon?.dispose();
    _trayIcon = null;
  }

  Future<void> refresh() async {
    final trayIcon = _trayIcon;
    if (_disposed || trayIcon == null) return;
    try {
      final locale = effectiveAppLocale(
        languageCode: controller.value.languageCode,
        systemLocale: WidgetsBinding.instance.platformDispatcher.locale,
      );
      final strings = lookupAppLocalizations(locale);
      final settings = controller.value;
      final isShown = await _getWindowShown();
      final showDisabled = isShown == true;
      final hideDisabled = isShown == false;
      final menu = Menu.create();
      if (_disposed || menu == null) {
        menu?.dispose();
        return;
      }

      final items = <MenuItem>[];
      void addItem({
        required String label,
        bool enabled = true,
        required Future<void> Function() onPressed,
      }) {
        final item = MenuItem.createWithLabelAndType(label, MenuItemType.normal);
        if (item == null) return;
        item.isEnabled = enabled;
        item.addListener((event) {
          if (event is MenuItemClickedEvent) {
            unawaited(_handleMenuAction(onPressed));
          }
        });
        menu.addItem(item);
        items.add(item);
      }

      addItem(
        label: strings.trayShow,
        enabled: !showDisabled,
        onPressed: () async {
          await _showWindow();
          await refresh();
        },
      );
      addItem(
        label: strings.trayHide,
        enabled: !hideDisabled,
        onPressed: () async {
          await _hideWindow();
          await refresh();
        },
      );
      menu.addSeparator();
      addItem(
        label: strings.traySettings,
        onPressed: () async {
          await _openSettingsWindow();
          await refresh();
        },
      );
      menu.addSeparator();
      addItem(
        label: settings.launchAtStartup
            ? strings.trayLaunchAtStartupOn
            : strings.trayLaunchAtStartupOff,
        onPressed: () async {
          await controller
              .setLaunchAtStartup(!controller.value.launchAtStartup);
        },
      );
      menu.addSeparator();
      addItem(
        label: strings.trayQuit,
        onPressed: () async {
          await MultiWindowManager.current.close();
        },
      );

      if (_disposed) {
        _disposeMenuLater(menu, items);
        return;
      }
      final previousMenu = _menu;
      final previousItems = _menuItems;
      trayIcon.setContextMenu(menu);
      _menu = menu;
      _menuItems = items;
      _disposeMenuLater(previousMenu, previousItems);
    } catch (_) {
      // Avoid crashing if the menu is refreshed while closing.
    }
  }

  void _setIcon(TrayIcon trayIcon) {
    final iconPath =
        Platform.isWindows ? 'assets/aemeath.ico' : 'assets/tray_icon.png';
    final icon = ImageAsset.fromAsset(iconPath);
    if (icon == null) return;
    trayIcon.icon = icon;
    _icon?.dispose();
    _icon = icon;
  }

  void _onTrayIconEvent(TrayIconEvent event) {
    if (event is TrayIconRightClickedEvent) {
      _trayIcon?.openContextMenu();
    }
  }

  Future<void> _handleMenuAction(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // Prevent tray click exceptions from terminating the app.
    }
  }

  void _disposeMenuLater(Menu? menu, List<MenuItem> items) {
    if (menu == null && items.isEmpty) return;
    Timer.run(() {
      for (final item in items) {
        item.dispose();
      }
      menu?.dispose();
    });
  }

  Future<void> _openSettingsWindow() async {
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      onOpenSettings();
      return;
    }
    try {
      await openOrFocusSettingsWindow();
    } catch (_) {
      // Fall back to in-app settings if window creation fails.
      onOpenSettings();
    }
  }

  Future<void> _showWindow() async {
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) return;
    await MultiWindowManager.current.show();
    await MultiWindowManager.current.focus();
    _windowShownOverride = true;
  }

  Future<void> _hideWindow() async {
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) return;
    await MultiWindowManager.current.hide();
    _windowShownOverride = false;
  }

  Future<bool?> _getWindowShown() async {
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      return null;
    }
    if (_windowShownOverride != null) {
      return _windowShownOverride;
    }
    try {
      final visible = await MultiWindowManager.current.isVisible();
      final minimized = await MultiWindowManager.current.isMinimized();
      return visible && !minimized;
    } catch (_) {
      return null;
    }
  }
}
