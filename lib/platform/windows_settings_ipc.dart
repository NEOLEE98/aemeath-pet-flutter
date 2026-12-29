import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

const String kWindowsSettingsFlag = '--settings';
const String kWindowsIpcPortPrefix = '--ipc-port=';
const String kWindowsIpcTokenPrefix = '--ipc-token=';
const String _kTokenHeader = 'x-aemeath-token';

class WindowsIpcLaunchConfig {
  const WindowsIpcLaunchConfig({
    required this.port,
    required this.token,
  });

  final int port;
  final String token;

  static WindowsIpcLaunchConfig? fromArgs(List<String> args) {
    int? port;
    String? token;
    for (final arg in args) {
      if (arg.startsWith(kWindowsIpcPortPrefix)) {
        port = int.tryParse(arg.substring(kWindowsIpcPortPrefix.length));
      } else if (arg.startsWith(kWindowsIpcTokenPrefix)) {
        token = arg.substring(kWindowsIpcTokenPrefix.length);
      }
    }
    if (port == null || port <= 0 || token == null || token.isEmpty) {
      return null;
    }
    return WindowsIpcLaunchConfig(port: port, token: token);
  }

  List<String> toSettingsArgs() => <String>[
        kWindowsSettingsFlag,
        '$kWindowsIpcPortPrefix$port',
        '$kWindowsIpcTokenPrefix$token',
      ];
}

typedef WindowsSettingsMapHandler = FutureOr<void> Function(
    Map<dynamic, dynamic> settingsMap);

class WindowsMainSettingsHost {
  HttpServer? _server;
  String? _token;
  Process? _settingsProcess;
  int? _settingsPort;
  Completer<int?>? _settingsReadyCompleter;
  WindowsSettingsMapHandler? _onApplySettings;
  FutureOr<void> Function()? _onReloadSettings;

  int? get port => _server?.port;
  String? get token => _token;

  Future<WindowsIpcLaunchConfig> ensureStarted({
    WindowsSettingsMapHandler? onApplySettings,
    FutureOr<void> Function()? onReloadSettings,
  }) async {
    if (onApplySettings != null) {
      _onApplySettings = onApplySettings;
    }
    if (onReloadSettings != null) {
      _onReloadSettings = onReloadSettings;
    }
    if (_server != null && _token != null) {
      return WindowsIpcLaunchConfig(port: _server!.port, token: _token!);
    }

    _token = _generateToken();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    unawaited(_serve(server));
    return WindowsIpcLaunchConfig(port: server.port, token: _token!);
  }

  Future<void> openOrFocusSettings({
    String? executablePath,
    Future<Process> Function(String executable, List<String> arguments)?
        processStarter,
  }) async {
    final config = await ensureStarted();

    final existingPort = await _resolveExistingSettingsPort();
    if (_settingsProcess != null && existingPort != null) {
      final focused = await _postJson(
        port: existingPort,
        token: config.token,
        path: '/focus',
      );
      if (focused) {
        return;
      }
    }

    await _cleanupDeadSettingsProcess();

    final starter = processStarter ??
        (String executable, List<String> arguments) => Process.start(
              executable,
              arguments,
              mode: ProcessStartMode.normal,
            );
    final readyCompleter = Completer<int?>();
    _settingsReadyCompleter = readyCompleter;
    final process = await starter(
      executablePath ?? Platform.resolvedExecutable,
      config.toSettingsArgs(),
    );
    _settingsProcess = process;
    _settingsPort = null;

    // Always drain stdout/stderr so the child process cannot block on full pipes.
    unawaited(process.stdout.drain<void>().catchError((_) {}));
    unawaited(process.stderr.drain<void>().catchError((_) {}));
    unawaited(process.exitCode.then((_) {
      if (identical(_settingsProcess, process)) {
        _settingsProcess = null;
        _settingsPort = null;
      }
      if (!readyCompleter.isCompleted) {
        readyCompleter.complete(null);
      }
    }).catchError((_) {
      if (!readyCompleter.isCompleted) {
        readyCompleter.complete(null);
      }
    }));
  }

  Future<int?> _resolveExistingSettingsPort() async {
    if (_settingsPort != null) {
      return _settingsPort;
    }
    final pending = _settingsReadyCompleter;
    if (_settingsProcess != null && pending != null && !pending.isCompleted) {
      try {
        return await pending.future.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        return _settingsPort;
      }
    }
    return null;
  }

  Future<bool> notifySettingsWindow(Map<String, dynamic> settingsMap) async {
    final targetPort = _settingsPort;
    final token = _token;
    if (targetPort == null || token == null) {
      return false;
    }
    return _postJson(
      port: targetPort,
      token: token,
      path: '/applySettings',
      body: settingsMap,
    );
  }

  Future<void> closeAll() async {
    final targetPort = _settingsPort;
    final token = _token;
    if (targetPort != null && token != null) {
      await _postJson(
        port: targetPort,
        token: token,
        path: '/close',
        timeout: const Duration(milliseconds: 400),
      );
    }
    _settingsPort = null;
    final process = _settingsProcess;
    _settingsProcess = null;
    if (process != null) {
      try {
        process.kill();
      } catch (_) {}
    }
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  Future<void> _cleanupDeadSettingsProcess() async {
    final process = _settingsProcess;
    _settingsProcess = null;
    _settingsPort = null;
    if (process != null) {
      try {
        process.kill();
      } catch (_) {}
    }
  }

  Future<void> _serve(HttpServer server) async {
    await for (final request in server) {
      try {
        if (request.method != 'POST' ||
            request.headers.value(_kTokenHeader) != _token) {
          request.response.statusCode = HttpStatus.forbidden;
          await request.response.close();
          continue;
        }

        final payload = await _readJsonBody(request);
        switch (request.uri.path) {
          case '/registerSettings':
            final port = (payload is Map) ? payload['port'] : null;
            if (port is int && port > 0) {
              _settingsPort = port;
              final pending = _settingsReadyCompleter;
              if (pending != null && !pending.isCompleted) {
                pending.complete(port);
              }
            }
            request.response.statusCode = HttpStatus.ok;
          case '/applySettings':
            if (payload is Map) {
              await _onApplySettings?.call(payload);
            }
            request.response.statusCode = HttpStatus.ok;
          case '/reloadSettings':
            await _onReloadSettings?.call();
            request.response.statusCode = HttpStatus.ok;
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
      } catch (_) {
        request.response.statusCode = HttpStatus.internalServerError;
      } finally {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }
}

class WindowsSettingsChildClient {
  HttpServer? _server;
  WindowsIpcLaunchConfig? _mainConfig;
  WindowsSettingsMapHandler? _onApplySettings;
  FutureOr<void> Function()? _onFocus;
  FutureOr<void> Function()? _onClose;

  bool get isConnected => _mainConfig != null;

  Future<void> start({
    required WindowsIpcLaunchConfig mainConfig,
    required FutureOr<void> Function() onFocus,
    required FutureOr<void> Function() onClose,
    WindowsSettingsMapHandler? onApplySettings,
  }) async {
    _mainConfig = mainConfig;
    _onFocus = onFocus;
    _onClose = onClose;
    _onApplySettings = onApplySettings;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    unawaited(_serve(server));

    await _postJson(
      port: mainConfig.port,
      token: mainConfig.token,
      path: '/registerSettings',
      body: <String, dynamic>{'port': server.port},
    );
  }

  Future<bool> sendToMain(String method, [dynamic arguments]) async {
    final config = _mainConfig;
    if (config == null) {
      return false;
    }
    return _postJson(
      port: config.port,
      token: config.token,
      path: '/$method',
      body: arguments,
    );
  }

  Future<void> close() async {
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  Future<void> _serve(HttpServer server) async {
    await for (final request in server) {
      try {
        if (request.method != 'POST' ||
            request.headers.value(_kTokenHeader) != _mainConfig?.token) {
          request.response.statusCode = HttpStatus.forbidden;
          await request.response.close();
          continue;
        }

        final payload = await _readJsonBody(request);
        switch (request.uri.path) {
          case '/focus':
            await _onFocus?.call();
            request.response.statusCode = HttpStatus.ok;
          case '/applySettings':
            if (payload is Map) {
              await _onApplySettings?.call(payload);
            }
            request.response.statusCode = HttpStatus.ok;
          case '/close':
            request.response.statusCode = HttpStatus.ok;
            await request.response.close();
            await _onClose?.call();
            return;
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
      } catch (_) {
        request.response.statusCode = HttpStatus.internalServerError;
      } finally {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }
}

String _generateToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

Future<dynamic> _readJsonBody(HttpRequest request) async {
  final raw = await utf8.decoder.bind(request).join();
  if (raw.isEmpty) {
    return null;
  }
  return jsonDecode(raw);
}

Future<bool> _postJson({
  required int port,
  required String token,
  required String path,
  dynamic body,
  Duration timeout = const Duration(seconds: 2),
}) async {
  final client = HttpClient();
  client.connectionTimeout = timeout;
  try {
    final request = await client
        .postUrl(Uri.http('127.0.0.1:$port', path))
        .timeout(timeout);
    request.headers.set(_kTokenHeader, token);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close().timeout(timeout);
    await response.drain<void>().timeout(timeout);
    return response.statusCode == HttpStatus.ok;
  } catch (_) {
    return false;
  } finally {
    client.close(force: true);
  }
}
