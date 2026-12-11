import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Actions that leave the app. Each returns whether something opened.
abstract final class DeliveryActions {
  /// Opens the phone's dialler with [phone] (E.164 from the server).
  static Future<bool> call(String phone) async {
    final digits = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (digits.isEmpty) return false;
    return _open(Uri(scheme: 'tel', path: digits));
  }

  /// Turn-by-turn navigation to [to]: Google Maps' navigation on Android
  /// (two-wheeler mode where the region has it), otherwise a directions
  /// link that opens Google Maps or the browser.
  static Future<bool> navigate(LatLngPoint to, {bool twoWheeler = true}) async {
    final target = '${to.latitude},${to.longitude}';
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final nav = Uri.parse(
        'google.navigation:q=$target&mode=${twoWheeler ? 'l' : 'd'}',
      );
      if (await _open(nav)) return true;
    }
    return _open(
      Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'destination': target,
        'travelmode': twoWheeler ? 'two-wheeler' : 'driving',
      }),
    );
  }

  static Future<bool> _open(Uri uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object {
      return false;
    }
  }
}
