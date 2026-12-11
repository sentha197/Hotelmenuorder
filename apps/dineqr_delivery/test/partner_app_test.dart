import 'package:dineqr_delivery/app/dependencies.dart';
import 'package:dineqr_delivery/app/partner_app.dart';
import 'package:dineqr_delivery/services/partner_gps.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  setUp(() => DeliveryMaps.overrideSupported = false);

  Future<void> launch(WidgetTester tester, PartnerDependencies deps) async {
    tester.view
      ..physicalSize = const Size(1080, 2340)
      ..devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DineQrDeliveryApp(dependencies: deps));
    await deps.controller.start();
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester, PartnerDependencies deps) async {
    await tester.pumpWidget(const SizedBox());
    deps.controller.dispose();
    deps.tracker.dispose();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    final finder = find.text(text).last;
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('a partner takes an offer from pickup to a paid handover', (
    tester,
  ) async {
    final server = FakePartnerServer();
    final gps = FakeGps();
    final realtime = FakeRealtime();
    final deps = await partnerApp(server, gps: gps, realtime: realtime);
    await launch(tester, deps);

    expect(find.text('Hi, Ravi Kumar'), findsOneWidget);
    expect(find.text('You are online'), findsOneWidget);
    expect(realtime.starts, 1);
    // Online: the GPS runs and real readings reach the server.
    expect(gps.watching, isTrue);
    gps.emit(reading(13.041, 80.241));
    await tester.pumpAndSettle();
    expect(server.positions, hasLength(1));
    expect(server.positions.single['latitude'], 13.041);

    // The offer, with what it pays and what to collect.
    expect(find.text('New order #OD100001'), findsOneWidget);
    expect(find.text('Collect ₹250'), findsOneWidget);
    expect(find.text('Earn ₹43'), findsOneWidget);
    await tapText(tester, 'Accept');
    expect(
      server.calls,
      contains('POST /delivery-partners/orders/OD100001/accept'),
    );

    // The delivery screen: heading to the restaurant.
    expect(find.text('PICK UP FROM'), findsOneWidget);
    expect(
      find.text(
        'Collect ₹250 from the customer (cash or UPI) before handing over.',
      ),
      findsOneWidget,
    );
    expect(realtime.tracked, {'OD100001'});
    expect(gps.watchTitles.last, 'Delivering order #OD100001');
    await tapText(tester, 'Arrived at restaurant');
    expect(find.text('Waiting for the kitchen…'), findsOneWidget);

    // The kitchen marks it ready; the server says so live.
    server.orderStatus = 'readyToServe';
    realtime.push('orderUpdated', {'orderId': 'OD100001'});
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Order #OD100001 is ready for pickup.'), findsOneWidget);
    await tapText(tester, 'Picked up the order');
    expect(find.text('DELIVER TO'), findsOneWidget);
    expect(find.text('Ring the bell twice'), findsOneWidget);

    await tapText(tester, 'Arrived at customer');
    await tapText(tester, 'Complete delivery');

    // A wrong code is refused by the server and nothing is recorded.
    await tester.enterText(find.byKey(const ValueKey('handover-code')), '1111');
    await tester.tap(find.byKey(const ValueKey('collected')));
    await tester.pumpAndSettle();
    await tapText(tester, 'Complete delivery');
    expect(
      find.text('That code is not correct. 4 attempts left.'),
      findsOneWidget,
    );
    expect(server.status, 'arrivedAtCustomer');

    // The right code, with the cash taken at the door.
    await tapText(tester, 'Complete delivery');
    await tester.enterText(find.byKey(const ValueKey('handover-code')), '4321');
    await tester.tap(find.byKey(const ValueKey('collected')));
    await tester.pumpAndSettle();
    await tapText(tester, 'Complete delivery');
    final completed =
        server.bodies['/delivery-partners/orders/OD100001/complete']!;
    expect(completed, {'code': '4321', 'method': 'cash', 'amount': 25000});
    expect(find.text('Order #OD100001 delivered'), findsOneWidget);

    await tapText(tester, 'Done');
    expect(find.text('Waiting for orders'), findsOneWidget);
    expect(find.text('₹43'), findsWidgets);
    // Still online without a delivery: back to the idle notification.
    expect(gps.watchTitles.last, 'You are online');
    await finish(tester, deps);
  });

  testWidgets('the handover needs the code and, when due, the payment', (
    tester,
  ) async {
    final server = FakePartnerServer()
      ..offered = false
      ..status = 'arrivedAtCustomer'
      ..orderStatus = 'readyToServe';
    final deps = await partnerApp(server);
    await launch(tester, deps);
    await tapText(tester, 'Open');
    await tapText(tester, 'Complete delivery');

    await tapText(tester, 'Complete delivery');
    expect(find.text('Ask the customer for the 4-digit code.'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('handover-code')), '4321');
    await tapText(tester, 'Complete delivery');
    expect(find.text('Confirm you collected ₹250.'), findsOneWidget);
    expect(server.calls.where((c) => c.endsWith('/complete')), isEmpty);

    await tapText(tester, 'UPI');
    expect(find.text('I saw ₹250 arrive by UPI'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('collected')));
    await tester.pumpAndSettle();
    await tapText(tester, 'Complete delivery');
    expect(server.bodies['/delivery-partners/orders/OD100001/complete'], {
      'code': '4321',
      'method': 'upi',
      'amount': 25000,
    });
    await finish(tester, deps);
  });

  testWidgets('a paid order sends no payment with the code', (tester) async {
    final server = FakePartnerServer(amountDue: 0)
      ..offered = false
      ..status = 'arrivedAtCustomer'
      ..orderStatus = 'readyToServe';
    final deps = await partnerApp(server);
    await launch(tester, deps);
    await tapText(tester, 'Open');
    expect(find.text('Paid online. Do not collect any money.'), findsOneWidget);
    await tapText(tester, 'Complete delivery');
    expect(find.byKey(const ValueKey('collected')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('handover-code')), '4321');
    await tapText(tester, 'Complete delivery');
    expect(server.bodies['/delivery-partners/orders/OD100001/complete'], {
      'code': '4321',
    });
    await finish(tester, deps);
  });

  testWidgets('a new number registers and waits to be verified', (
    tester,
  ) async {
    final server = FakePartnerServer(knownPhone: false);
    final gps = FakeGps();
    final deps = await partnerApp(server, gps: gps, signedIn: false);
    await launch(tester, deps);

    expect(find.text('Sign in with your mobile number.'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('phone')), '98765');
    await tapText(tester, 'Send code');
    expect(find.text('Enter your 10-digit mobile number.'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('phone')), '9876543210');
    await tapText(tester, 'Send code');
    expect(find.text('Enter the code sent to +91******3210.'), findsOneWidget);
    expect(find.text('Resend in 30s'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('code')), '000000');
    await tapText(tester, 'Verify');
    expect(find.text('That code is not correct.'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('code')), '123456');
    await tapText(tester, 'Verify');
    expect(find.text('New here? Tell us who you are.'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('name')), 'Meena S');
    await tapText(tester, 'Create account');
    expect(find.text('Enter your vehicle number.'), findsOneWidget);
    await tapText(tester, 'Bicycle');
    expect(find.byKey(const ValueKey('vehicle-number')), findsNothing);
    await tapText(tester, 'Create account');

    expect(server.bodies['/delivery-partners/register'], {
      'registrationToken': 'reg-1',
      'name': 'Meena S',
      'vehicleType': 'bicycle',
      'vehicleNumber': '',
    });
    expect(find.text('Hi, Meena S'), findsOneWidget);
    expect(
      find.textContaining('has not verified your account'),
      findsOneWidget,
    );
    // Not verified: cannot go online, and the GPS stays off.
    final toggle = tester.widget<Switch>(
      find.byKey(const ValueKey('online-switch')),
    );
    expect(toggle.onChanged, isNull);
    expect(gps.watching, isFalse);
    await finish(tester, deps);
  });

  testWidgets('going online needs location access', (tester) async {
    final server = FakePartnerServer(online: false);
    final gps = FakeGps(access: GpsAccess.denied);
    final deps = await partnerApp(server, gps: gps);
    await launch(tester, deps);
    expect(find.text('You are offline'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('online-switch')));
    await tester.pumpAndSettle();
    expect(find.text(GpsAccess.denied.problem), findsWidgets);
    expect(
      server.calls,
      isNot(contains('PUT /delivery-partners/availability')),
    );
    expect(find.text('You are offline'), findsOneWidget);

    gps.access = GpsAccess.granted;
    await tester.tap(find.byKey(const ValueKey('online-switch')));
    await tester.pumpAndSettle();
    expect(server.calls, contains('PUT /delivery-partners/availability'));
    expect(find.text('You are online'), findsOneWidget);
    expect(gps.watching, isTrue);
    await finish(tester, deps);
  });

  testWidgets('a withdrawn offer disappears and rejecting asks the server', (
    tester,
  ) async {
    final server = FakePartnerServer();
    final realtime = FakeRealtime();
    final deps = await partnerApp(server, realtime: realtime);
    await launch(tester, deps);
    expect(find.text('New order #OD100001'), findsOneWidget);

    server.offered = false;
    realtime.push('offerWithdrawn', {'orderId': 'OD100001'});
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('New order #OD100001'), findsNothing);
    expect(
      find.text('The offer for order #OD100001 was withdrawn.'),
      findsOneWidget,
    );

    server.offered = true;
    realtime.push('offer', {'orderId': 'OD100001'});
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('New order #OD100001'), findsOneWidget);
    await tapText(tester, 'Reject');
    expect(
      server.calls,
      contains('POST /delivery-partners/orders/OD100001/reject'),
    );
    expect(find.text('New order #OD100001'), findsNothing);
    await finish(tester, deps);
  });
}
