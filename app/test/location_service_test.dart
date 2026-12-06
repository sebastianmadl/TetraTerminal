import 'dart:io';
import 'dart:async';

import 'package:fake_async/fake_async.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:tetra_terminal/screens/settings_screen.dart' show clockTime;
import 'package:tetra_terminal/services/location_service.dart';

void main() {
  test('the status shows the time with seconds', () {
    expect(clockTime(DateTime(2026, 11, 30, 9, 18, 5)), '09:18:05');
    expect(clockTime(DateTime(2026, 11, 30, 23, 0, 59)), '23:00:59');
  });

  test('iOS keeps location updates running in the background', () {
    final s = lipLocationSettings(TargetPlatform.iOS) as AppleSettings;
    expect(s.allowBackgroundLocationUpdates, isTrue);
    expect(s.pauseLocationUpdatesAutomatically, isFalse);
    expect(s.showBackgroundLocationIndicator, isTrue);
    expect(s.accuracy, LocationAccuracy.high);
  });

  test('Android runs location updates in a foreground service', () {
    final s = lipLocationSettings(TargetPlatform.android) as AndroidSettings;
    expect(s.foregroundNotificationConfig, isNotNull);
    expect(s.foregroundNotificationConfig!.setOngoing, isTrue);
  });

  test('Android with the live notification on: no second notification, the updates ride on the app\'s own service', () async {
    // Without a service of its own geolocator shows no notification ...
    expect((lipLocationSettings(TargetPlatform.android, ownService: false) as AndroidSettings).foregroundNotificationConfig, isNull);
    expect((lipLocationSettings(TargetPlatform.android, deviceGps: true, ownService: false) as AndroidSettings).forceLocationManager, isTrue);

    // ... and the service asks for it per start.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final opened = <AndroidSettings>[];
    final loc = LocationService((_, __) {}, positions: (s) {
      opened.add(s as AndroidSettings);
      return const Stream<Position>.empty();
    })
      ..deviceGps = true
      ..ownService = false;
    await loc.start(const Duration(seconds: 60), checkPermission: false);
    await loc.stop();
    loc.ownService = true;
    await loc.start(const Duration(seconds: 60), checkPermission: false);
    await loc.stop();
    expect(opened.map((s) => s.foregroundNotificationConfig != null), [false, true]);
    debugDefaultTargetPlatformOverride = null;

    // ... which the app's live service must be able to carry: type location
    // in the manifest and at startForeground (Kotlin is only compiled in CI).
    final manifest = File('packages/tetra_live/android/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android:foregroundServiceType="microphone|mediaPlayback|location"'));
    expect(manifest, contains('android.permission.FOREGROUND_SERVICE_LOCATION'));
    final service = File('packages/tetra_live/android/src/main/kotlin/org/tetra/live/LiveService.kt').readAsStringSync();
    expect(service, contains('FOREGROUND_SERVICE_TYPE_LOCATION'));
  });

  test('a reconnect keeps the running updates and only restarts the timer', () async {
    final opened = <LocationSettings>[];
    final ctrl = StreamController<Position>.broadcast();
    final loc = LocationService((_, __) {}, positions: (s) {
      opened.add(s);
      return ctrl.stream;
    });
    await loc.start(const Duration(seconds: 60), checkPermission: false);
    await loc.start(const Duration(seconds: 30), checkPermission: false);
    expect(opened.length, 1);
    expect(loc.running, isTrue);
    await loc.stop();
    expect(loc.running, isFalse);
    await loc.start(const Duration(seconds: 60), checkPermission: false);
    expect(opened.length, 2);
    await loc.stop();
    await ctrl.close();
  });

  Position fix() => Position(
      latitude: 47.85, longitude: 16.97, timestamp: DateTime(2026), accuracy: 5, altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0);

  test('PoC radios read the device GPS, phones the fused provider', () {
    expect((lipLocationSettings(TargetPlatform.android) as AndroidSettings).forceLocationManager, isFalse);
    expect((lipLocationSettings(TargetPlatform.android, deviceGps: true) as AndroidSettings).forceLocationManager, isTrue);
  });

  test('Android without a fix: the updates start again on the device GPS, once', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    fakeAsync((a) {
      final opened = <AndroidSettings>[];
      final sent = <int>[];
      final streams = <StreamController<Position>>[];
      final loc = LocationService((_, reason) => sent.add(reason), positions: (s) {
        opened.add(s as AndroidSettings);
        streams.add(StreamController<Position>());
        return streams.last.stream;
      });
      loc.start(const Duration(seconds: 60), checkPermission: false);
      a.elapse(LocationService.fallbackAfter - const Duration(seconds: 1));
      expect(opened.map((s) => s.forceLocationManager), [false]);
      a.elapse(const Duration(seconds: 2));
      expect(opened.map((s) => s.forceLocationManager), [false, true]);
      expect(loc.onDeviceGps, isTrue);
      // The first fix goes out at once, then one report per interval.
      streams.last.add(fix());
      a.flushMicrotasks();
      expect(sent, [LipReason.powerOn]);
      a.elapse(const Duration(seconds: 120));
      expect(opened.length, 2);
      expect(sent.where((r) => r == LipReason.periodic).length, greaterThanOrEqualTo(2));
      loc.stop();
    });
  });

  test('Android with a fix in time stays on the fused provider; a PoC radio starts on the device GPS', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    fakeAsync((a) {
      for (final poc in [false, true]) {
        final opened = <AndroidSettings>[];
        final ctrl = StreamController<Position>();
        final loc = LocationService((_, __) {}, positions: (s) {
          opened.add(s as AndroidSettings);
          return ctrl.stream;
        })
          ..deviceGps = poc;
        loc.start(const Duration(seconds: 60), checkPermission: false);
        ctrl.add(fix());
        a.elapse(const Duration(seconds: 90));
        expect(opened.map((s) => s.forceLocationManager), [poc]);
        loc.stop();
      }
    });
  });

  test('without a fix nothing is sent and the reason is kept; with one the report time is noted', () async {
    final ctrl = StreamController<Position>();
    var changes = 0;
    final sent = <int>[];
    final loc = LocationService((_, r) => sent.add(r), positions: (_) => ctrl.stream, onChange: () => changes++);
    await loc.start(const Duration(seconds: 60), checkPermission: false);
    expect(loc.sendNow(LipReason.user), isFalse);
    expect(sent, isEmpty);
    ctrl.addError('no provider');
    await Future<void>.delayed(Duration.zero);
    expect(loc.error, 'no provider');
    ctrl.add(fix());
    await Future<void>.delayed(Duration.zero);
    expect(loc.error, isNull);
    expect(loc.lastFixAt, isNotNull);
    expect(loc.sendNow(LipReason.user), isTrue);
    expect(sent, [LipReason.powerOn, LipReason.user]);
    expect(loc.lastSentAt, isNotNull);
    expect(changes, greaterThan(2));
    await loc.stop();
  });
}
