import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SizedBox(width: 400, height: 400, child: child)),
);

void main() {
  setUp(() => DeliveryMaps.overrideSupported = false);

  test('the plain map projection round-trips and keeps north up', () {
    final projection = SchematicProjection.fit(
      const [LatLngPoint(13.0, 80.0), LatLngPoint(13.01, 80.01)],
      const Size(400, 400),
      const EdgeInsets.all(40),
    );
    final a = projection.project(const LatLngPoint(13.0, 80.0));
    final b = projection.project(const LatLngPoint(13.01, 80.01));
    expect(b.dy, lessThan(a.dy), reason: 'north is up');
    expect(b.dx, greaterThan(a.dx), reason: 'east is right');
    final back = projection.unproject(a);
    expect(back.latitude, closeTo(13.0, 1e-9));
    expect(back.longitude, closeTo(80.0, 1e-9));
    for (final o in [a, b]) {
      expect(o.dx, inInclusiveRange(39.9, 360.1));
      expect(o.dy, inInclusiveRange(39.9, 360.1));
    }
  });

  testWidgets('without a maps key the live map draws the pins', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      _host(
        DeliveryMap(
          pins: [
            const MapPin(
              id: 'restaurant',
              point: LatLngPoint(13.0, 80.0),
              kind: MapPinKind.restaurant,
              label: 'Restaurant',
            ),
            MapPin(
              id: 'partner',
              point: const LatLngPoint(13.004, 80.004),
              kind: MapPinKind.partner,
              label: 'Ravi',
              heading: 45,
              onTap: () => tapped = true,
            ),
          ],
          route: const [LatLngPoint(13.0, 80.0), LatLngPoint(13.004, 80.004)],
        ),
      ),
    );
    expect(find.byType(SchematicMap), findsOneWidget);
    expect(find.byIcon(Icons.storefront_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.two_wheeler_rounded));
    expect(tapped, isTrue);
  });

  testWidgets('a moving partner glides to the new position', (tester) async {
    Widget map(LatLngPoint partner) => _host(
      DeliveryMap(
        pins: [
          const MapPin(
            id: 'home',
            point: LatLngPoint(13.0, 80.0),
            kind: MapPinKind.destination,
          ),
          MapPin(id: 'partner', point: partner, kind: MapPinKind.partner),
        ],
      ),
    );
    await tester.pumpWidget(map(const LatLngPoint(13.01, 80.0)));
    final start = tester.getCenter(find.byIcon(Icons.two_wheeler_rounded));
    await tester.pumpWidget(map(const LatLngPoint(13.005, 80.0)));
    await tester.pump(const Duration(milliseconds: 600));
    final middle = tester.getCenter(find.byIcon(Icons.two_wheeler_rounded));
    await tester.pumpAndSettle();
    final end = tester.getCenter(find.byIcon(Icons.two_wheeler_rounded));
    // The view refits around the new positions, so compare with the
    // destination pin rather than the screen.
    final home = tester.getCenter(find.byIcon(Icons.home_rounded));
    expect((middle - home).distance, lessThan((start - home).distance));
    expect((end - home).distance, lessThan((middle - home).distance));
  });

  testWidgets('the timeline marks done and current steps', (tester) async {
    await tester.pumpWidget(
      _host(
        DeliveryTimelineView(
          steps: [
            TimelineStep(
              key: 'placed',
              label: 'Order placed',
              state: 'done',
              at: DateTime(2026, 12, 11, 10),
            ),
            const TimelineStep(
              key: 'onTheWay',
              label: 'On the way',
              state: 'current',
            ),
            const TimelineStep(
              key: 'delivered',
              label: 'Delivered',
              state: 'upcoming',
            ),
          ],
        ),
      ),
    );
    expect(find.text('Order placed'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('the partner card offers call and chat', (tester) async {
    var called = false;
    await tester.pumpWidget(
      _host(
        PartnerCard(
          partner: const CustomerPartner(
            name: 'Ravi Kumar',
            profileImage: '',
            vehicleType: VehicleType.scooter,
            vehicleNumber: 'TN 01 AB 1234',
            rating: 4.6,
            ratingCount: 12,
          ),
          onCall: () => called = true,
          onChat: () {},
        ),
      ),
    );
    expect(find.text('RK'), findsOneWidget);
    expect(find.textContaining('Scooter · TN 01 AB 1234'), findsOneWidget);
    await tester.tap(find.byTooltip('Call Ravi Kumar'));
    expect(called, isTrue);
  });
}
