import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../src/rust/api.dart';

/// LIP reasons for sending (ETSI TS 100 392-18-1), as accepted by
/// `TetraClient.sendLocation`.
class LipReason {
  static const powerOn = 0;
  static const emergency = 2;
  static const ptt = 3;
  static const user = 20;
  static const periodic = 129;
}

/// Location updates that keep coming with the app in the background or the
/// screen locked, so periodic LIP reports go on.
///
/// iOS: background updates must be allowed per request (geolocator leaves
/// them off unless asked; the `location` background mode alone is not
/// enough), with the blue status bar indicator, and never paused by the
/// system. Android: location access in the background needs a foreground
/// service of type location. With [ownService] the updates run in
/// geolocator's own one, which shows a second ongoing notification; without
/// it the app's live service (tetra_live, also of type location while LIP
/// runs) covers them and there is only the one notification.
///
/// [deviceGps] (Android): read the device's own GPS (LocationManager) instead
/// of Google's fused provider. PoC radios such as the Hytera P60 have a fix
/// there while the fused provider never delivers one.
LocationSettings lipLocationSettings(TargetPlatform platform, {bool deviceGps = false, bool ownService = true}) {
  switch (platform) {
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        activityType: ActivityType.other,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      );
    case TargetPlatform.android:
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        forceLocationManager: deviceGps,
        // One update at least every 10 s, so a standing radio also gets its first fix soon.
        intervalDuration: const Duration(seconds: 10),
        foregroundNotificationConfig: !ownService
            ? null
            : const ForegroundNotificationConfig(
                notificationTitle: 'TETRA Terminal',
                notificationText: 'Sending your position (LIP)',
                notificationChannelName: 'Location (LIP)',
                setOngoing: true,
                enableWakeLock: true,
              ),
      );
    default:
      return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 0);
  }
}

/// Tracks the GPS fix and hands LIP reports to [send] on a timer and on
/// demand (PTT, emergency).
class LocationService {
  LocationService(this.send, {Stream<Position> Function(LocationSettings settings)? positions, this.onChange})
      : _positions = positions ?? ((s) => Geolocator.getPositionStream(locationSettings: s));

  final void Function(LocationInfo loc, int reason) send;
  final Stream<Position> Function(LocationSettings settings) _positions;

  /// Called when the state shown in the settings changes (fix, error, report sent).
  final VoidCallback? onChange;

  /// Android: use the device's own GPS from the start (PoC radios).
  bool deviceGps = false;

  /// Android: run the updates in geolocator's own foreground service (with
  /// its own notification). False while the app's live service runs, which
  /// then carries the location type itself. Read when the updates start.
  bool ownService = true;

  /// Android: without a fix after this time the updates are started again on
  /// the device's own GPS, for devices whose fused provider stays silent.
  static const fallbackAfter = Duration(seconds: 30);

  StreamSubscription<Position>? _sub;
  Timer? _timer;
  Timer? _fallback;
  bool _onDeviceGps = false;
  Position? last;

  /// When the last fix came in, and the last report went out.
  DateTime? lastFixAt;
  DateTime? lastSentAt;

  /// Why there is no position: no permission, location switched off, or the
  /// error of the location updates.
  String? error;

  /// Whether the updates run on the device's own GPS (Android).
  bool get onDeviceGps => _onDeviceGps;

  Future<bool> ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      error = 'Location is switched off on this device';
      return false;
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    final ok = p == LocationPermission.always || p == LocationPermission.whileInUse;
    error = ok ? null : 'The app is not allowed to use the location';
    return ok;
  }

  /// Starts updates and the periodic report. Already running: only the timer
  /// is restarted, so a reconnect in the background keeps the updates (iOS
  /// and Android do not let a backgrounded app start them again).
  Future<void> start(Duration interval, {bool checkPermission = true}) async {
    _timer?.cancel();
    if (_sub == null) {
      if (checkPermission && !await ensurePermission()) {
        onChange?.call();
        return;
      }
      _listen(deviceGps);
      if (defaultTargetPlatform == TargetPlatform.android && !_onDeviceGps) {
        _fallback = Timer(fallbackAfter, () {
          if (last != null || _sub == null) return;
          _sub?.cancel();
          _listen(true);
          onChange?.call();
        });
      }
    }
    _timer = Timer.periodic(interval, (_) => sendNow(LipReason.periodic));
    onChange?.call();
  }

  void _listen(bool onDeviceGps) {
    _onDeviceGps = onDeviceGps && defaultTargetPlatform == TargetPlatform.android;
    _sub = _positions(lipLocationSettings(defaultTargetPlatform, deviceGps: _onDeviceGps, ownService: ownService)).listen((p) {
      final first = last == null;
      last = p;
      lastFixAt = DateTime.now();
      error = null;
      if (first) sendNow(LipReason.powerOn);
      onChange?.call();
    }, onError: (Object e) {
      error = '$e';
      onChange?.call();
    });
  }

  bool get running => _sub != null;

  /// Sends a report with the last fix. False without a fix: nothing is sent.
  bool sendNow(int reason) {
    final p = last;
    if (p == null) return false;
    send(
      LocationInfo(
        latitude: p.latitude,
        longitude: p.longitude,
        accuracyM: p.accuracy > 0 ? p.accuracy : null,
        speedKmh: p.speed >= 0 ? p.speed * 3.6 : null,
        headingDeg: p.heading >= 0 ? p.heading : null,
      ),
      reason,
    );
    lastSentAt = DateTime.now();
    onChange?.call();
    return true;
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _fallback?.cancel();
    _fallback = null;
    await _sub?.cancel();
    _sub = null;
  }
}
