import 'package:dineqr_core/dineqr_core.dart';
import 'package:http/http.dart' as http;

import '../services/offer_alerts.dart';
import '../services/partner_gps.dart';
import '../state/location_tracker.dart';
import '../state/partner_controller.dart';

/// Everything the partner app talks to, built once at start-up. Nothing
/// here touches the network until [PartnerController.start].
class PartnerDependencies {
  PartnerDependencies._({
    required this.config,
    required this.session,
    required this.api,
    required this.realtime,
    required this.tracker,
    required this.controller,
  });

  factory PartnerDependencies.create({
    required ApiConfig config,
    required TokenStorage tokens,
    PartnerGps gps = const AndroidPartnerGps(),
    OfferAlerts alerts = const SilentOfferAlerts(),
    http.Client? client,
    DeliveryRealtime? realtime,
    Duration pollEvery = const Duration(seconds: 30),
  }) {
    final session = PartnerSession(
      config,
      tokens,
      plain: ApiClient(config, client: client),
    );
    final apiClient = ApiClient(config, client: client);
    session.attach(apiClient);
    final api = PartnerDeliveryApi(apiClient);
    final live =
        realtime ?? DeliveryRealtime(config, token: session.accessToken);
    final tracker = LocationTracker(
      gps: gps,
      live: live.sendLocations,
      rest: api.sendLocations,
    );
    return PartnerDependencies._(
      config: config,
      session: session,
      api: api,
      realtime: live,
      tracker: tracker,
      controller: PartnerController(
        session: session,
        api: api,
        realtime: live,
        tracker: tracker,
        alerts: alerts,
        pollEvery: pollEvery,
      ),
    );
  }

  final ApiConfig config;
  final PartnerSession session;
  final PartnerDeliveryApi api;
  final DeliveryRealtime realtime;
  final LocationTracker tracker;
  final PartnerController controller;
}
