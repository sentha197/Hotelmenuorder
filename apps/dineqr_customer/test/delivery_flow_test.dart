import 'dart:convert';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_customer/features/delivery/delivery_address_form.dart';
import 'package:dineqr_customer/features/delivery/delivery_tracking_controller.dart';
import 'package:dineqr_customer/features/delivery/delivery_tracking_screen.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _config = ApiConfig(baseUrl: Uri.parse('http://api.test'));

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _tracking({
  String status = 'onTheWay',
  bool canRate = false,
}) => {
  'orderId': 'OD100001',
  'status': status,
  'statusLabel': status == 'delivered' ? 'Delivered' : 'On the way',
  'orderStatus': status == 'delivered' ? 'served' : 'readyToServe',
  'tracking': status != 'delivered',
  'timeline': [
    {
      'key': 'placed',
      'label': 'Order placed',
      'at': '2026-12-11T10:00:00Z',
      'state': 'done',
    },
    {
      'key': 'onTheWay',
      'label': 'On the way',
      'at': null,
      'state': status == 'delivered' ? 'done' : 'current',
    },
  ],
  'partner': {
    'name': 'Ravi Kumar',
    'profileImage': '',
    'vehicleType': 'scooter',
    'vehicleNumber': 'TN 01 AB 1234',
    'rating': 4.6,
    'ratingCount': 12,
    'phone': status == 'delivered' ? null : '+919876543210',
  },
  'partnerLocation': status == 'delivered'
      ? null
      : {
          'latitude': 13.05,
          'longitude': 80.25,
          'accuracy': 8.0,
          'speed': 6.5,
          'heading': 90.0,
          'recordedAt': DateTime.now().toUtc().toIso8601String(),
          'stale': false,
        },
  'route': status == 'delivered'
      ? null
      : {
          'polyline': null,
          'distanceMeters': 2400,
          'etaSeconds': 420,
          'source': 'estimate',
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
  'handoverCode': status == 'delivered' ? null : '4821',
  'amountDue': 36750,
  'paymentMethod': 'cashOnDelivery',
  'rating': null,
  'canRate': canRate,
  'cancelReason': null,
  'deliveredAt': null,
  'updatedAt': '2026-12-11T10:20:00Z',
};

RestaurantOrder _order() => RestaurantOrder.fromJson({
  'id': 'OD100001',
  'table': -1,
  'createdAt': '2026-12-11T10:00:00Z',
  'lines': <Object>[],
  'subtotal': 35000,
  'tax': 1750,
  'total': 36750,
  'taxRate': 500,
  'status': 'readyToServe',
  'statusTimes': {'placed': '2026-12-11T10:00:00Z'},
  'readyAt': '2026-12-11T10:20:00Z',
});

class _FixedLocation implements LocationProvider {
  @override
  Future<LocationReading> current() async => LocationReading.position(
    GuestPosition(
      latitude: 13.06,
      longitude: 80.26,
      accuracy: 10,
      capturedAt: DateTime.now(),
    ),
  );

  @override
  Future<bool> openSettings(LocationFailure failure) async => false;
}

void main() {
  setUp(() => DeliveryMaps.overrideSupported = false);

  test('the address form says what is missing', () {
    String? check({
      String name = 'Asha',
      String phone = '98765 43210',
      String address = '12 Beach Road, Chennai',
      LatLngPoint? point = const LatLngPoint(13.06, 80.26),
    }) => DeliveryAddressForm.problemWith(
      name: name,
      phone: phone,
      address: address,
      point: point,
    );
    expect(check(), isNull);
    expect(check(phone: '+919876543210'), isNull);
    expect(check(name: 'A'), contains('name'));
    expect(check(phone: '12345'), contains('mobile'));
    expect(check(address: 'Beach'), contains('address'));
    expect(check(point: null), contains('map'));
  });

  testWidgets('the address form reports a complete address', (tester) async {
    DeliveryAddress? reported;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DeliveryAddressForm(
              delivery: const PublicDelivery(
                enabled: true,
                maxDistance: 5000,
                pickup: LatLngPoint(13.04, 80.24),
              ),
              locations: _FixedLocation(),
              onChanged: (value) => reported = value,
            ),
          ),
        ),
      ),
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'House / flat, street, area'),
      '12 Beach Road, Chennai',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Asha');
    await tester.enterText(
      find.widgetWithText(TextField, 'Mobile number'),
      '98765 43210',
    );
    await tester.pumpAndSettle();
    expect(reported, isNull, reason: 'no location yet');
    expect(find.text('Set the delivery location on the map.'), findsOneWidget);

    await tester.ensureVisible(find.text('Use current location'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use current location'));
    await tester.pumpAndSettle();
    expect(reported, isNotNull);
    expect(reported!.phone, '9876543210');
    expect(reported!.point, const LatLngPoint(13.06, 80.26));
    expect(find.textContaining('from the restaurant'), findsOneWidget);
  });

  testWidgets('the tracking screen shows the partner, code and ETA', (
    tester,
  ) async {
    final controller = DeliveryTrackingController(
      orderId: 'OD100001',
      api: CustomerDeliveryApi(
        ApiClient(_config, client: MockClient((_) async => _json(_tracking()))),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DeliveryTrackingScreen(order: _order(), controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Your order is on the way!'), findsOneWidget);
    expect(find.text('Ravi Kumar'), findsOneWidget);
    expect(find.text('4821'), findsOneWidget);
    expect(find.text('7'), findsOneWidget, reason: 'ETA minutes');
    expect(find.textContaining('2.4 km away · estimate'), findsOneWidget);
    expect(find.byType(SchematicMap), findsOneWidget);
    expect(find.byIcon(Icons.two_wheeler_rounded), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('a delivered order can be rated', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    Map<String, dynamic>? rated;
    final controller = DeliveryTrackingController(
      orderId: 'OD100001',
      api: CustomerDeliveryApi(
        ApiClient(
          _config,
          client: MockClient((request) async {
            if (request.method == 'POST') {
              rated = jsonDecode(request.body) as Map<String, dynamic>;
              return _json(_tracking(status: 'delivered')..['rating'] = 5);
            }
            return _json(_tracking(status: 'delivered', canRate: true));
          }),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DeliveryTrackingScreen(order: _order(), controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Delivered. Enjoy your meal!'), findsOneWidget);
    expect(find.text('4821'), findsNothing);
    await tester.ensureVisible(find.byTooltip('5 stars'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('5 stars'));
    await tester.pump();
    await tester.ensureVisible(find.text('Submit Rating'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Submit Rating'));
    await tester.pumpAndSettle();
    expect(rated, {'rating': 5, 'comment': ''});
    await tester.dragUntilVisible(
      find.text('You rated this delivery'),
      find.byType(ListView),
      const Offset(0, 200),
    );
    expect(find.text('You rated this delivery'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
    controller.dispose();
  });
}
