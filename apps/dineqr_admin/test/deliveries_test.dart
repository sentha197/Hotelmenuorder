import 'dart:convert';

import 'package:dineqr_admin/modules/deliveries/deliveries_screen.dart';
import 'package:dineqr_admin/modules/orders/order_actions.dart';
import 'package:dineqr_admin/shell/admin_modules.dart';
import 'package:dineqr_admin/state/delivery_board_controller.dart';
import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

final _config = ApiConfig(baseUrl: Uri.parse('http://api.test'));

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _partner(
  String id,
  String name, {
  bool online = true,
  bool verified = true,
}) => {
  'id': id,
  'name': name,
  'phone': '+9198765432$id',
  'profileImage': '',
  'vehicleType': 'motorbike',
  'vehicleNumber': 'TN01',
  'online': online,
  'verified': verified,
  'active': true,
  'rating': 4.5,
  'ratingCount': 3,
  'createdAt': '2026-12-01T10:00:00Z',
};

Map<String, dynamic> _staffPartner(
  String id,
  String name, {
  required double lat,
  String? activeOrderId,
  bool online = true,
  bool verified = true,
}) => {
  'partner': _partner(id, name, online: online, verified: verified),
  'location': {
    'latitude': lat,
    'longitude': 80.24,
    'accuracy': 8.0,
    'speed': 0.0,
    'heading': null,
    'recordedAt': DateTime.now().toUtc().toIso8601String(),
    'stale': false,
  },
  'activeOrderId': activeOrderId,
  'activeStatus': activeOrderId == null ? null : 'onTheWay',
  'deliveredToday': 2,
};

Map<String, dynamic> _delivery({String status = 'pending'}) => {
  'orderId': 'OD100001',
  'status': status,
  'statusLabel': 'Waiting for a delivery partner',
  'orderStatus': 'preparing',
  'placedAt': DateTime.now().toUtc().toIso8601String(),
  'total': 36750,
  'amountDue': 36750,
  'destination': {
    'name': 'Asha',
    'latitude': 13.06,
    'longitude': 80.26,
    'address': '12 Beach Road',
    'landmark': '',
  },
  'customerPhone': '+919876543210',
  'distanceMeters': 2900,
  'partner': null,
  'partnerLocation': null,
  'route': null,
  'assignments': <Object>[],
  'history': <Object>[],
  'issues': 0,
  'deliveredAt': null,
  'collected': null,
  'collectedMethod': null,
  'noPartner': true,
};

/// Stands in for the server's /admin/delivery endpoints.
class _Server {
  final assigned = <String>[];

  late final client = MockClient((request) async {
    final path = request.url.path.replaceFirst('/api/v1/admin/delivery', '');
    switch ((request.method, path)) {
      case ('GET', '/active'):
        return _json([_delivery()]);
      case ('GET', '/partners'):
        return _json([
          _staffPartner('1', 'Far Free', lat: 13.10),
          _staffPartner('2', 'Near Busy', lat: 13.041, activeOrderId: 'OD9'),
          _staffPartner('3', 'Near Free', lat: 13.042),
          _staffPartner('4', 'Offline', lat: 13.04, online: false),
          _staffPartner('5', 'New Signup', lat: 13.04, verified: false),
        ]);
      case ('GET', '/settings'):
        return _json({
          'enabled': true,
          'pickupLatitude': 13.04,
          'pickupLongitude': 80.24,
          'maxDistance': 5000,
          'autoAssign': false,
          'assignmentRadius': 5000,
          'offerTimeout': 60,
          'partnerBasePay': 3000,
          'partnerPerKm': 800,
          'routesConfigured': false,
          'smsConfigured': true,
        });
      case ('POST', '/orders/OD100001/assign'):
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        assigned.add(body['partnerId'] as String);
        return _json(_delivery(status: 'offered'));
    }
    return _json({'code': 'notFound'}, 404);
  });
}

DeliveryBoardController _board(_Server server, {bool manage = true}) =>
    DeliveryBoardController(
      api: DeliveryAdminApi(ApiClient(_config, client: server.client)),
      // No token: the live connection never starts in tests.
      realtime: DeliveryRealtime(_config, token: () async => null),
      can: (p) => p == Permission.viewDeliveries || manage,
    );

void main() {
  setUp(() => DeliveryMaps.overrideSupported = false);

  test('staff have no "served" step for a delivery order', () {
    expect(
      OrderAction.next(OrderStatus.preparing, OrderType.delivery)?.label,
      'Ready for pickup',
    );
    expect(
      OrderAction.next(OrderStatus.readyToServe, OrderType.delivery),
      isNull,
      reason: 'the partner hands it over with the customer\'s code',
    );
    expect(
      OrderAction.next(OrderStatus.readyToServe, OrderType.takeaway)?.label,
      'Mark collected',
    );
  });

  test('roles that may see deliveries get the module', () {
    bool has(StaffRole role) =>
        AdminModule.forRole(role).contains(AdminModule.deliveries);
    expect(has(StaffRole.owner), isTrue);
    expect(has(StaffRole.manager), isTrue);
    expect(has(StaffRole.cashier), isTrue);
    expect(has(StaffRole.kitchen), isTrue, reason: 'view only');
    expect(has(StaffRole.waiter), isFalse);
    expect(has(StaffRole.accountant), isFalse);
  });

  test(
    'candidates are verified online partners, free and nearest first',
    () async {
      final server = _Server();
      final board = _board(server);
      await board.refresh(withSettings: true);
      expect(board.active.single.noPartner, isTrue);
      final names = [
        for (final p in board.candidatesFor(board.active.single))
          p.partner.name,
      ];
      expect(names, ['Near Free', 'Far Free', 'Near Busy']);
      board.dispose();
    },
  );

  testWidgets('a manager offers a waiting delivery to a partner', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.reset);
    final server = _Server();
    final board = _board(server);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DeliveryBoardController?>.value(value: board),
          Provider<LocationProvider>.value(
            value: const GeolocatorLocationProvider(),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: DeliveriesScreen())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Active deliveries'), findsWidgets);
    expect(find.text('OD100001'), findsOneWidget);
    expect(
      find.text('No partner found nearby. Assign one by hand.'),
      findsOneWidget,
    );
    expect(find.byType(SchematicMap), findsOneWidget);

    await tester.ensureVisible(find.text('Assign'));
    await tester.tap(find.text('Assign'));
    await tester.pumpAndSettle();
    expect(find.text('Assign OD100001'), findsOneWidget);
    expect(find.text('Offline'), findsNothing);
    expect(find.text('New Signup'), findsNothing);
    await tester.tap(find.text('Near Free'));
    await tester.pumpAndSettle();
    expect(server.assigned, ['3']);

    // The partners list puts the unverified sign-up up front.
    await tester.tap(find.text('Partners'));
    await tester.pumpAndSettle();
    expect(find.text('Waiting for verification'), findsOneWidget);
    expect(find.text('New Signup'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    board.dispose();
  });

  testWidgets('without manageDeliveries the board is view only', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.reset);
    final board = _board(_Server(), manage: false);
    await tester.pumpWidget(
      ChangeNotifierProvider<DeliveryBoardController?>.value(
        value: board,
        child: const MaterialApp(home: Scaffold(body: DeliveriesScreen())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('OD100001'), findsOneWidget);
    expect(find.text('Assign'), findsNothing);
    expect(find.text('Settings'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    board.dispose();
  });
}
