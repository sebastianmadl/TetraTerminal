import 'package:flutter/services.dart';

/// Build information of the installed Android app.
class BuildInfo {
  const BuildInfo({required this.versionName, required this.versionCode, required this.abis, required this.canInstall});
  final String versionName;
  final int versionCode;
  final List<String> abis;

  /// Android 8+: the user allowed this app to install apps.
  final bool canInstall;
}

/// Android side of the self-update (channel "tetra/update").
class AppUpdatePlatform {
  static const _m = MethodChannel('tetra/update');

  static Future<BuildInfo> info() async {
    final r = await _m.invokeMapMethod<String, Object?>('info') ?? const {};
    return BuildInfo(
      versionName: r['versionName'] as String? ?? '',
      versionCode: (r['versionCode'] as num?)?.toInt() ?? 0,
      abis: [for (final a in (r['abis'] as List?) ?? const []) '$a'],
      canInstall: r['canInstall'] as bool? ?? false,
    );
  }

  /// Opens "Install unknown apps" for this app.
  static Future<void> allowInstall() => _m.invokeMethod('allowInstall');

  /// Hands the APK at [path] (inside the cache's updates/ folder) to the installer.
  static Future<void> install(String path) => _m.invokeMethod('install', {'path': path});
}
