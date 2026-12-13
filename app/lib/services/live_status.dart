import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Hands the radio status to the system. iOS: the Live Activity (Lock Screen
/// and Dynamic Island) and the home screen widget, native side
/// ios_widgets/Runner/TetraLivePlugin.swift. Android: the ongoing notification
/// (Live Update) and the home screen widget, packages/tetra_live.
/// Other platforms: no-op.
class LiveStatus {
  static const _channel = MethodChannel('tetra/live');
  Map<String, Object?>? _last;
  bool _unavailable = kIsWeb || !(Platform.isIOS || Platform.isAndroid);

  /// The PTT action of the Android notification calls [onTap].
  void onTogglePtt(void Function() onTap) {
    if (_unavailable) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'togglePtt') onTap();
    });
  }

  /// Sends [status] when it changed since the last call.
  Future<void> update(Map<String, Object?> status) async {
    if (_unavailable || mapEquals(status, _last)) return;
    _last = status;
    await _call('update', status);
  }

  /// Ends the Live Activity (the widget keeps the last status).
  Future<void> end() async {
    if (_unavailable) return;
    _last = null;
    await _call('end', null);
  }

  /// Android: keeps the CPU awake while the connection is lost and wanted
  /// back, so the reconnect attempts also run with the screen locked (the
  /// plugin lets go after ten minutes). iOS: nothing to do.
  Future<void> reconnectWake(bool on) async {
    if (_unavailable || !Platform.isAndroid || on == _wake) return;
    _wake = on;
    await _call('reconnectWake', on);
  }

  bool _wake = false;

  Future<void> _call(String method, Object? args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      _unavailable = true; // built without the widget extension
    } catch (e) {
      debugPrint('live status: $e');
    }
  }
}
