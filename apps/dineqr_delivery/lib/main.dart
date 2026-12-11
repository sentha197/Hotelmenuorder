import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/material.dart';

import 'app/dependencies.dart';
import 'app/partner_app.dart';
import 'app/secure_tokens.dart';
import 'services/offer_alerts.dart';

/// DineQR Delivery, the delivery partner app:
///
///     cd apps/dineqr_delivery
///     flutter run --dart-define=DINEQR_API_URL=http://<LAN IP>:5264 \
///       --dart-define=GOOGLE_MAPS_API_KEY=<Maps SDK for Android key>
///
/// Without DINEQR_API_URL a debug build uses the API on this computer and a
/// release build the deployed API. Without GOOGLE_MAPS_API_KEY the delivery
/// map is drawn without streets, and "Navigate" still opens Google Maps.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final config = ApiConfig.fromEnvironment();
  if (config == null) {
    runApp(PartnerNotConfiguredApp(issue: ApiConfig.issueFromEnvironment()));
    return;
  }
  final alerts = LocalOfferAlerts();
  final dependencies = PartnerDependencies.create(
    config: config,
    tokens: const SecureTokenStorage(),
    alerts: alerts,
  );
  runApp(DineQrDeliveryApp(dependencies: dependencies));
  unawaited(alerts.init());
  unawaited(dependencies.controller.start());
}
