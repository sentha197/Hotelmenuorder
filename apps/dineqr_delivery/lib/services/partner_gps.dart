import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Color;
import 'package:geolocator_android/geolocator_android.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

/// Whether the app may read the GPS.
enum GpsAccess {
  granted,
  denied,
  deniedForever,
  serviceOff,
  unavailable;

  bool get isGranted => this == granted;

  String get problem => switch (this) {
    granted => '',
    denied => 'Allow location so the restaurant and the customer can see you.',
    deniedForever =>
      'Location is blocked for DineQR Delivery. Allow it in the app settings.',
    serviceOff => 'Turn on location (GPS) on this phone.',
    unavailable => 'This phone cannot give a GPS position.',
  };
}

/// The phone's GPS as the partner app needs it: readings as they come, kept
/// alive by a foreground service (with a notification) while the app is in
/// the background.
abstract interface class PartnerGps {
  /// Checks, and asks for, location access.
  Future<GpsAccess> ensureAccess();

  /// Readings until the subscription is cancelled. [title] and [text] are
  /// shown in the notification that keeps tracking alive.
  Stream<GpsReading> watch({required String title, required String text});

  /// Opens the app's settings (after a permanent refusal) or the phone's
  /// location settings (GPS off).
  Future<bool> openSettings(GpsAccess access);
}

/// [PartnerGps] on Android's fused location provider (geolocator_android).
class AndroidPartnerGps implements PartnerGps {
  const AndroidPartnerGps();

  static GeolocatorPlatform get _geo => GeolocatorPlatform.instance;

  @override
  Future<GpsAccess> ensureAccess() async {
    try {
      if (!await _geo.isLocationServiceEnabled()) return GpsAccess.serviceOff;
      var permission = await _geo.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await _geo.requestPermission();
      }
      return switch (permission) {
        LocationPermission.denied => GpsAccess.denied,
        LocationPermission.deniedForever => GpsAccess.deniedForever,
        LocationPermission.unableToDetermine => GpsAccess.unavailable,
        LocationPermission.whileInUse ||
        LocationPermission.always => GpsAccess.granted,
      };
    } on Object catch (error) {
      if (kDebugMode) debugPrint('Location access check failed: $error');
      return GpsAccess.unavailable;
    }
  }

  @override
  Stream<GpsReading> watch({required String title, required String text}) {
    final settings = defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(
            accuracy: LocationAccuracy.high,
            // A reading every few seconds even when standing still, so the
            // position never looks stale; the tracker decides how often to
            // send them (as the server asks).
            distanceFilter: 0,
            intervalDuration: const Duration(seconds: 5),
            foregroundNotificationConfig: ForegroundNotificationConfig(
              notificationTitle: title,
              notificationText: text,
              notificationChannelName: 'Delivery tracking',
              enableWakeLock: true,
              setOngoing: true,
              color: const Color(0xFFB5121B),
            ),
          )
        : const LocationSettings(accuracy: LocationAccuracy.high);
    return _geo
        .getPositionStream(locationSettings: settings)
        .map(
          (p) => GpsReading(
            point: LatLngPoint(p.latitude, p.longitude),
            accuracy: p.accuracy,
            speed: p.speed >= 0 ? p.speed : null,
            heading: p.heading >= 0 ? p.heading : null,
            recordedAt: p.timestamp.toUtc(),
            mocked: p.isMocked,
          ),
        );
  }

  @override
  Future<bool> openSettings(GpsAccess access) async {
    try {
      return access == GpsAccess.serviceOff
          ? await _geo.openLocationSettings()
          : await _geo.openAppSettings();
    } on Object {
      return false;
    }
  }
}
