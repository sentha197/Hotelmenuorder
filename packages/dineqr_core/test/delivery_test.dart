import 'dart:convert';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _config = ApiConfig(baseUrl: Uri.parse('http://api.test'));

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _trackingJson() => {
  'orderId': 'OD100001',
  'status': 'onTheWay',
  'statusLabel': 'On the way',
  'orderStatus': 'readyToServe',
  'tracking': true,
  'timeline': [
    {
      'key': 'placed',
      'label': 'Order placed',
      'at': '2026-12-11T10:00:00Z',
      'state': 'done',
    },
    {'key': 'onTheWay', 'label': 'On the way', 'at': null, 'state': 'current'},
  ],
  'partner': {
    'name': 'Ravi Kumar',
    'profileImage': '',
    'vehicleType': 'scooter',
    'vehicleNumber': 'TN 01 AB 1234',
    'rating': 4.6,
    'ratingCount': 12,
    'phone': '+919876543210',
  },
  'partnerLocation': {
    'latitude': 13.05,
    'longitude': 80.25,
    'accuracy': 8.0,
    'speed': 6.5,
    'heading': 90.0,
    'recordedAt': '2026-12-11T10:20:00Z',
    'stale': false,
  },
  'route': {
    'polyline': '_p~iF~ps|U_ulLnnqC_mqNvxq`@',
    'distanceMeters': 2400,
    'etaSeconds': 420,
    'source': 'google',
    'computedAt': '2026-12-11T10:20:00Z',
    'leg': 'toCustomer',
  },
  'restaurant': {
    'name': 'DineQR',
    'latitude': 13.04,
    'longitude': 80.24,
    'address': 'Main Road',
    'phone': '+914400000000',
  },
  'destination': {
    'name': 'Asha',
    'latitude': 13.06,
    'longitude': 80.26,
    'address': '12 Beach Road',
    'landmark': 'Blue gate',
  },
  'handoverCode': '4821',
  'amountDue': 36750,
  'paymentMethod': 'cashOnDelivery',
  'rating': null,
  'canRate': false,
  'cancelReason': null,
  'deliveredAt': null,
  'updatedAt': '2026-12-11T10:20:00Z',
};

void main() {
  group('delivery models', () {
    test('decodes Google encoded polylines', () {
      final points = PolylineCodec.decode('_p~iF~ps|U_ulLnnqC_mqNvxq`@');
      expect(points, hasLength(3));
      expect(points[0].latitude, closeTo(38.5, 1e-9));
      expect(points[0].longitude, closeTo(-120.2, 1e-9));
      expect(points[2].latitude, closeTo(43.252, 1e-9));
      expect(points[2].longitude, closeTo(-126.453, 1e-9));
    });

    test('measures distances and bearings', () {
      const a = LatLngPoint(13.0, 80.0);
      const b = LatLngPoint(13.0, 80.01);
      expect(a.distanceTo(b), closeTo(1083, 5));
      expect(a.bearingTo(b), closeTo(90, 0.1));
      expect(formatDistance(850), '850 m');
      expect(formatDistance(3400), '3.4 km');
      expect(formatEta(61), '2 min');
      expect(formatEta(3900), '1 h 05 min');
    });

    test('reads the tracking view and applies live positions', () {
      final tracking = DeliveryTracking.fromJson(_trackingJson());
      expect(tracking.status, DeliveryStatus.onTheWay);
      expect(tracking.headline, 'Your order is on the way!');
      expect(tracking.partner!.initials, 'RK');
      expect(tracking.partner!.vehicleType, VehicleType.scooter);
      expect(tracking.route!.points, hasLength(3));
      expect(tracking.route!.etaMinutes, 7);
      expect(tracking.timeline.last.isCurrent, isTrue);
      expect(tracking.destination.landmark, 'Blue gate');

      final moved = tracking.withLocation(
        LiveLocation(
          point: const LatLngPoint(13.055, 80.255),
          recordedAt: DateTime.now(),
        ),
        null,
      );
      expect(moved.partnerLocation!.point.latitude, 13.055);
      expect(moved.route, same(tracking.route), reason: 'route unchanged');
    });

    test('a delivery that is not tracked drops live positions', () {
      final json = _trackingJson()
        ..['status'] = 'offered'
        ..['tracking'] = false
        ..['partnerLocation'] = null
        ..['route'] = null;
      final tracking = DeliveryTracking.fromJson(json);
      final moved = tracking.withLocation(
        LiveLocation(
          point: const LatLngPoint(1, 1),
          recordedAt: DateTime.now(),
        ),
        null,
      );
      expect(moved.partnerLocation, isNull);
      expect(tracking.status.needsPartner, isTrue);
    });

    test('settings carry public delivery', () {
      final settings = RestaurantSettings.fromJson({
        'delivery': {
          'enabled': true,
          'maxDistance': 6000,
          'pickupLatitude': 13.04,
          'pickupLongitude': 80.24,
        },
      });
      expect(settings.delivery.enabled, isTrue);
      expect(settings.delivery.pickup, const LatLngPoint(13.04, 80.24));
      final back = RestaurantSettings.fromJson(settings.toJson());
      expect(back.delivery.maxDistance, 6000);
      expect(const RestaurantSettings().delivery.enabled, isFalse);
    });

    test('orders read their delivery summary', () {
      final order = RestaurantOrder.fromJson({
        'id': 'OD100001',
        'table': -1,
        'createdAt': '2026-12-11T10:00:00Z',
        'lines': <Object>[],
        'subtotal': 35000,
        'tax': 1750,
        'total': 36750,
        'taxRate': 500,
        'status': 'served',
        'statusTimes': {'placed': '2026-12-11T10:00:00Z'},
        'readyAt': '2026-12-11T10:20:00Z',
        'delivery': {
          'status': 'delivered',
          'label': 'Delivered',
          'name': 'Asha',
          'address': '12 Beach Road',
          'partner': 'Ravi Kumar',
        },
      });
      expect(order.isDelivery, isTrue);
      expect(order.tableLabel, 'Delivery');
      expect(order.statusLabel, 'Delivered');
      expect(order.delivery!.status, DeliveryStatus.delivered);
      expect(
        RestaurantOrder.fromJson(order.toJson()).delivery!.partner,
        'Ravi Kumar',
      );
    });
  });

  group('delivery API', () {
    test('delivery orders send the address with the order', () async {
      late Map<String, dynamic> sent;
      final repo = HttpOrderRepository(
        ApiClient(
          _config,
          client: MockClient((request) async {
            sent = jsonDecode(request.body) as Map<String, dynamic>;
            return _json({
              'id': 'OD100001',
              'table': -1,
              'createdAt': '2026-12-11T10:00:00Z',
              'lines': <Object>[],
              'subtotal': 35000,
              'tax': 1750,
              'total': 36750,
              'taxRate': 500,
              'status': 'placed',
              'statusTimes': {'placed': '2026-12-11T10:00:00Z'},
              'readyAt': '2026-12-11T10:20:00Z',
            }, 201);
          }),
        ),
        staff: false,
      );
      await repo.submitOrder(
        OrderDraft(
          tableNumber: OrderTables.delivery,
          lines: const [],
          bill: const BillBreakdown(
            subtotal: Money(35000),
            tax: Money(1750),
            total: Money(36750),
            taxRateBasisPoints: 500,
          ),
          specialInstructions: '',
          estimatedPrepMinutes: 20,
          request: const OrderRequest(
            lines: [],
            idempotencyKey: 'key-123456789',
            delivery: DeliveryAddress(
              name: 'Asha',
              phone: '9876543210',
              address: '12 Beach Road, Chennai',
              landmark: 'Blue gate',
              point: LatLngPoint(13.06, 80.26),
            ),
          ),
        ),
      );
      expect(sent['orderType'], 'delivery');
      expect(sent['delivery'], {
        'name': 'Asha',
        'phone': '9876543210',
        'address': '12 Beach Road, Chennai',
        'landmark': 'Blue gate',
        'latitude': 13.06,
        'longitude': 80.26,
      });
    });

    test('delivery refusals become checkout errors', () async {
      final repo = HttpOrderRepository(
        ApiClient(
          _config,
          client: MockClient(
            (_) async => _json({
              'status': 409,
              'title': 'Delivery orders are not being taken right now.',
              'code': 'deliveryUnavailable',
            }, 409),
          ),
        ),
        staff: false,
      );
      await expectLater(
        repo.submitOrder(
          OrderDraft(
            tableNumber: OrderTables.delivery,
            lines: const [],
            bill: const BillBreakdown(
              subtotal: Money(100),
              tax: Money.zero,
              total: Money(100),
              taxRateBasisPoints: 0,
            ),
            specialInstructions: '',
            estimatedPrepMinutes: 10,
            request: const OrderRequest(
              lines: [],
              idempotencyKey: 'k-12345678',
            ),
          ),
        ),
        throwsA(
          isA<CheckoutException>().having(
            (e) => e.error,
            'error',
            CheckoutError.deliveryUnavailable,
          ),
        ),
      );
    });

    test('a partner signs in by code and the session renews', () async {
      final calls = <String>[];
      var refreshes = 0;
      Map<String, dynamic> auth(String access, String refresh) => {
        'accessToken': access,
        'accessTokenExpiresAt': DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 15))
            .toIso8601String(),
        'refreshToken': refresh,
        'sessionExpiresAt': '2027-01-10T10:00:00Z',
        'partner': {
          'id': '7',
          'name': 'Ravi Kumar',
          'phone': '+919876543210',
          'profileImage': '',
          'vehicleType': 'scooter',
          'vehicleNumber': 'TN01',
          'online': false,
          'verified': true,
          'active': true,
          'rating': null,
          'ratingCount': 0,
          'createdAt': '2026-12-01T10:00:00Z',
        },
      };
      final client = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        final body = request.body.isEmpty
            ? const <String, dynamic>{}
            : jsonDecode(request.body) as Map<String, dynamic>;
        switch (request.url.path) {
          case '/api/v1/delivery-partners/otp':
            return _json({
              'phone': '+91 ••••••3210',
              'expiresAt': '2026-12-11T10:05:00Z',
              'resendAfter': 30,
              'codeLength': 6,
            });
          case '/api/v1/delivery-partners/login':
            expect(body['code'], '123456');
            return _json({'status': 'signedIn', 'auth': auth('a1', 'r1')});
          case '/api/v1/delivery-partners/refresh':
            refreshes++;
            expect(body['refreshToken'], 'r1');
            return _json(auth('a2', 'r2'));
          case '/api/v1/delivery-partners/summary':
            final bearer = request.headers['authorization'];
            if (bearer == 'Bearer a1') return _json({'code': 'expired'}, 401);
            expect(bearer, 'Bearer a2');
            return _json({
              'online': false,
              'verified': true,
              'deliveredToday': 2,
              'earnedToday': 9000,
              'cashToday': 40000,
              'deliveredTotal': 10,
              'earnedTotal': 45000,
              'activeCount': 0,
              'offerCount': 1,
            });
        }
        return _json(null, 404);
      });
      final storage = MemoryTokenStorage();
      final session = PartnerSession(
        _config,
        storage,
        plain: ApiClient(_config, client: client),
      );
      final sent = await session.requestCode('9876543210');
      expect(sent.codeLength, 6);
      final result = await session.verifyCode('9876543210', '123456');
      expect(result.needsRegistration, isFalse);
      expect(session.partner!.name, 'Ravi Kumar');
      expect(await storage.read('dineqr.partner.refresh'), 'r1');

      final api = ApiClient(_config, client: client);
      session.attach(api);
      final summary = await PartnerDeliveryApi(api).summary();
      expect(summary.deliveredToday, 2);
      expect(refreshes, 1, reason: 'renewed once after the 401');
      expect(await storage.read('dineqr.partner.refresh'), 'r2');
      expect(calls, contains('POST /api/v1/delivery-partners/refresh'));
    });

    test('a new number must register', () async {
      final session = PartnerSession(
        _config,
        MemoryTokenStorage(),
        plain: ApiClient(
          _config,
          client: MockClient(
            (_) async => _json({
              'status': 'registrationRequired',
              'registrationToken': 'reg-token',
              'phone': '+919876543210',
            }),
          ),
        ),
      );
      final result = await session.verifyCode('9876543210', '123456');
      expect(result.needsRegistration, isTrue);
      expect(result.registrationToken, 'reg-token');
      expect(session.isSignedIn, isFalse);
    });

    test('GPS readings are sent in UTC with their accuracy', () {
      final reading = GpsReading(
        point: const LatLngPoint(13.05, 80.25),
        accuracy: 7.5,
        speed: 4,
        recordedAt: DateTime.utc(2026, 12, 11, 10, 20),
      );
      expect(reading.toJson(), {
        'latitude': 13.05,
        'longitude': 80.25,
        'accuracy': 7.5,
        'speed': 4.0,
        'recordedAt': '2026-12-11T10:20:00.000Z',
        'mocked': false,
      });
    });
  });
}
