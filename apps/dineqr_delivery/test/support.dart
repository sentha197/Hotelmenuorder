import 'dart:async';
import 'dart:convert';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery/app/dependencies.dart';
import 'package:dineqr_delivery/services/partner_gps.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final testConfig = ApiConfig(baseUrl: Uri.parse('http://api.test'));

/// GPS readings pushed by the test.
class FakeGps implements PartnerGps {
  FakeGps({this.access = GpsAccess.granted});

  GpsAccess access;
  final watchTitles = <String>[];
  StreamController<GpsReading>? _readings;
  int asked = 0;

  bool get watching => _readings != null && !_readings!.isClosed;

  @override
  Future<GpsAccess> ensureAccess() async {
    asked++;
    return access;
  }

  @override
  Stream<GpsReading> watch({required String title, required String text}) {
    watchTitles.add(title);
    final controller = StreamController<GpsReading>();
    controller.onCancel = () {
      if (identical(_readings, controller)) _readings = null;
    };
    _readings = controller;
    return controller.stream;
  }

  void emit(GpsReading reading) => _readings?.add(reading);

  @override
  Future<bool> openSettings(GpsAccess access) async => true;
}

/// A live connection that never connects: events are pushed by the test,
/// and positions go over REST.
class FakeRealtime extends DeliveryRealtime {
  FakeRealtime() : super(testConfig, token: () async => null);

  final _controller = StreamController<DeliveryEvent>.broadcast();
  final tracked = <String>{};
  int starts = 0;

  @override
  Stream<DeliveryEvent> get events => _controller.stream;

  void push(String name, [Map<String, dynamic> data = const {}]) =>
      _controller.add(DeliveryEvent(name, data));

  @override
  Future<void> start() async => starts++;

  @override
  Future<void> stop() async {}

  @override
  Future<bool> trackOrder(String orderId) async => tracked.add(orderId);

  @override
  Future<void> stopTracking(String orderId) async => tracked.remove(orderId);

  @override
  Future<LocationAck?> sendLocations(List<GpsReading> points) async => null;
}

GpsReading reading(
  double lat,
  double lng, {
  DateTime? at,
  double accuracy = 8,
  bool mocked = false,
}) => GpsReading(
  point: LatLngPoint(lat, lng),
  accuracy: accuracy,
  recordedAt: at ?? DateTime.now().toUtc(),
  mocked: mocked,
);

/// The partner endpoints, with one offer that becomes a delivery.
class FakePartnerServer {
  FakePartnerServer({
    this.verified = true,
    this.online = true,
    this.knownPhone = true,
    this.amountDue = 25000,
  });

  bool verified;
  bool online;
  bool knownPhone;
  int amountDue;
  bool offered = true;
  String? status;
  String orderStatus = 'preparing';
  final calls = <String>[];
  final bodies = <String, Map<String, dynamic>>{};
  final positions = <Map<String, dynamic>>[];
  String name = 'Ravi Kumar';

  static const orderId = 'OD100001';
  static const handoverCode = '4321';

  Map<String, dynamic> partner() => {
    'id': '7',
    'name': name,
    'phone': '+919876543210',
    'profileImage': '',
    'vehicleType': 'scooter',
    'vehicleNumber': 'TN09AB1234',
    'online': online,
    'verified': verified,
    'active': true,
    'rating': 4.8,
    'ratingCount': 12,
    'createdAt': '2026-12-01T10:00:00Z',
  };

  Map<String, dynamic> auth() => {
    'accessToken': 'a1',
    'accessTokenExpiresAt': DateTime.now()
        .toUtc()
        .add(const Duration(minutes: 15))
        .toIso8601String(),
    'refreshToken': 'r1',
    'sessionExpiresAt': DateTime.now()
        .toUtc()
        .add(const Duration(days: 30))
        .toIso8601String(),
    'partner': partner(),
  };

  Map<String, dynamic> delivery({required bool offer}) => {
    'orderId': orderId,
    'assignmentStatus': offer
        ? 'offered'
        : status == 'delivered'
        ? 'completed'
        : 'accepted',
    'status': offer ? 'offered' : status,
    'orderStatus': orderStatus,
    'expiresAt': offer
        ? DateTime.now()
              .toUtc()
              .add(const Duration(seconds: 50))
              .toIso8601String()
        : null,
    'pickup': {
      'name': 'DineQR Kitchen',
      'latitude': 13.0400,
      'longitude': 80.2400,
      'address': '12 Beach Road',
      'phone': '+914412345678',
    },
    'drop': {
      'name': 'Asha',
      'latitude': 13.0500,
      'longitude': 80.2500,
      'address': '4 Lake View, Flat 2B',
      'landmark': 'Opposite the park',
    },
    'customerPhone': offer ? null : '+919000000001',
    'distanceMeters': 1600,
    'pickupDistanceMeters': 400,
    'estimatedMinutes': 9,
    'amountDue': amountDue,
    'orderTotal': 25000,
    'paymentMethod': amountDue > 0 ? 'cashOnDelivery' : 'online',
    'itemCount': 2,
    'items': ['1 × Masala Dosa', '1 × Filter Coffee'],
    'instructions': 'Ring the bell twice',
    'earning': 4300,
    'placedAt': '2026-12-11T12:00:00Z',
  };

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Response _conflict(String code, String message) =>
      _json({'code': code, 'title': message}, 409);

  late final client = MockClient((request) async {
    final path = request.url.path.replaceFirst('/api/v1', '');
    calls.add('${request.method} $path');
    final body = request.body.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(request.body) as Map);
    bodies[path] = body;
    const base = '/delivery-partners';
    const order = '$base/orders/$orderId';
    switch ((request.method, path)) {
      case ('POST', '$base/otp'):
        return _json({
          'phone': '+91******3210',
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 5))
              .toIso8601String(),
          'resendAfter': 30,
          'codeLength': 6,
        });
      case ('POST', '$base/login'):
        if (body['code'] != '123456') {
          return _json({
            'code': 'invalidCode',
            'title': 'That code is not correct.',
          }, 400);
        }
        return knownPhone
            ? _json({'status': 'signedIn', 'auth': auth()})
            : _json({
                'status': 'register',
                'registrationToken': 'reg-1',
                'phone': body['phone'],
              });
      case ('POST', '$base/register'):
        name = body['name'] as String;
        verified = false;
        online = false;
        knownPhone = true;
        return _json(auth());
      case ('POST', '$base/refresh'):
        return _json(auth());
      case ('POST', '$base/logout'):
        return _json({});
      case ('GET', '$base/profile'):
        return _json(partner());
      case ('PUT', '$base/availability'):
        if (!verified) {
          return _conflict('notVerified', 'The restaurant must verify you.');
        }
        online = body['online'] as bool;
        return _json(partner());
      case ('GET', '$base/summary'):
        return _json({
          'online': online,
          'verified': verified,
          'deliveredToday': status == 'delivered' ? 1 : 0,
          'earnedToday': status == 'delivered' ? 4300 : 0,
          'cashToday': status == 'delivered' ? amountDue : 0,
          'deliveredTotal': 40,
          'earnedTotal': 180000,
          'activeCount': _active ? 1 : 0,
          'offerCount': offered ? 1 : 0,
        });
      case ('GET', '$base/available-orders'):
        return _json([
          if (offered && online && verified) delivery(offer: true),
        ]);
      case ('GET', '$base/active-orders'):
        return _json([if (_active) delivery(offer: false)]);
      case ('GET', '$base/history'):
        return _json([if (status == 'delivered') delivery(offer: false)]);
      case ('POST', '$order/accept'):
        offered = false;
        status = 'assigned';
        return _json(delivery(offer: false));
      case ('POST', '$order/reject'):
        offered = false;
        return _json({});
      case ('POST', '$order/arrived'):
        status = 'arrivedAtRestaurant';
        return _json(delivery(offer: false));
      case ('POST', '$order/pickup'):
        if (orderStatus != 'readyToServe') {
          return _conflict('notReady', 'The kitchen has not finished.');
        }
        status = 'pickedUp';
        return _json(delivery(offer: false));
      case ('POST', '$order/arrived-at-customer'):
        status = 'arrivedAtCustomer';
        return _json(delivery(offer: false));
      case ('POST', '$order/complete'):
        if (body['code'] != handoverCode) {
          return _json({
            'code': 'invalidCode',
            'title': 'That code is not correct. 4 attempts left.',
          }, 400);
        }
        status = 'delivered';
        orderStatus = 'served';
        return _json(delivery(offer: false));
      case ('GET', '$order/messages'):
        return _json([]);
      case ('POST', '/delivery-tracking/location'):
        final points = body['points'] as List;
        positions.addAll(points.cast<Map<String, dynamic>>());
        return _json({
          'accepted': points.length,
          'rejected': 0,
          'nextInterval': _active ? 4 : 30,
          'orderId': _active ? orderId : null,
        });
    }
    return _json({'code': 'notFound', 'title': 'No route'}, 404);
  });

  bool get _active => status != null && status != 'delivered';
}

Future<PartnerDependencies> partnerApp(
  FakePartnerServer server, {
  FakeGps? gps,
  FakeRealtime? realtime,
  bool signedIn = true,
}) async {
  final tokens = MemoryTokenStorage();
  if (signedIn) await tokens.write('dineqr.partner.refresh', 'r0');
  return PartnerDependencies.create(
    config: testConfig,
    tokens: tokens,
    gps: gps ?? FakeGps(),
    client: server.client,
    realtime: realtime ?? FakeRealtime(),
    pollEvery: const Duration(minutes: 10),
  );
}
