import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../l10n/locale_utils.dart';
import '../models/app_settings.dart';
import '../platform/desktop_window_service.dart';
import '../services/desktop_update_notice.dart';
import '../services/update_prompt.dart';
import 'settings_page.dart';

class SettingsWindowApp extends StatefulWidget {
  const SettingsWindowApp({
    super.key,
    required this.controller,
    this.focusTick,
  });

  final SettingsController controller;
  final ValueNotifier<int>? focusTick;

  @override
  State<SettingsWindowApp> createState() => _SettingsWindowAppState();
}

class _SettingsWindowAppState extends State<SettingsWindowApp> {
  Timer? _notifyTimer;
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  bool _isShowingUpdatePrompt = false;
  AppSettings? _lastSyncedSettings;

  @override
  void initState() {
    super.initState();
    _lastSyncedSettings = widget.controller.value;
    widget.controller.addListener(_onSettingsChanged);
    widget.focusTick?.addListener(_onWindowFocused);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _consumePendingUpdate();
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onSettingsChanged);
    widget.focusTick?.removeListener(_onWindowFocused);
    _notifyTimer?.cancel();
    super.dispose();
  }

  void _onWindowFocused() {
    _consumePendingUpdate();
  }

  Future<void> _consumePendingUpdate() async {
    if (_isShowingUpdatePrompt) {
      return;
    }
    if (!mounted) {
      return;
    }
    final result = await DesktopUpdateNoticeStore.peek();
    if (!mounted || result == null || !result.hasUpdate) {
      return;
    }
    final dialogContext = _navigatorKey.currentContext;
    if (dialogContext == null || !dialogContext.mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _consumePendingUpdate();
      });
      return;
    }
    _isShowingUpdatePrompt = true;
    try {
      await showUpdateAvailableDialog(dialogContext, result);
      await DesktopUpdateNoticeStore.clear();
    } finally {
      _isShowingUpdatePrompt = false;
    }
  }

  void _onSettingsChanged() {
    final current = widget.controller.value;
    if (current == _lastSyncedSettings) {
      return;
    }
    _notifyTimer?.cancel();
    _notifyTimer = Timer(const Duration(milliseconds: 200), () async {
      try {
        final latest = widget.controller.value;
        if (latest == _lastSyncedSettings) {
          return;
        }
        _lastSyncedSettings = latest;
        await invokeMainWindow('applySettings', latest.toMap());
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppSettings>(
      valueListenable: widget.controller,
      builder: (context, settings, _) {
        final locale = effectiveAppLocale(
          languageCode: settings.languageCode,
          systemLocale: WidgetsBinding.instance.platformDispatcher.locale,
        );
        final l10n = lookupAppLocalizations(locale);
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: l10n.appTitleSettings,
          navigatorKey: _navigatorKey,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          themeMode: ThemeMode.light,
          theme: ThemeData(
            brightness: Brightness.light,
            scaffoldBackgroundColor: const Color(0xFFF5F3EF),
            appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xFFF5F3EF),
              foregroundColor: Colors.black,
            ),
          ),
          home: SettingsPage(controller: widget.controller),
        );
      },
    );
  }
}
