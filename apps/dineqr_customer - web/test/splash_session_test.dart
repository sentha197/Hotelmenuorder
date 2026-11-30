import 'dart:async';
import 'dart:convert';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_customer/app/app.dart';
import 'package:dineqr_customer/app/dependencies.dart';
import 'package:dineqr_customer/features/splash/splash_screen.dart';
import 'package:dineqr_customer/features/table_confirmation/table_confirmation_screen.dart';
import 'package:dineqr_customer/state/session_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_flow_test.dart' show settle, usePhoneScreen;

void main() {
  final start = DateTime(2026, 10, 22, 19, 30);

  Future<CustomerDependencies> reopen(MemoryStore store, DateTime now) =>
      CustomerDependencies.create(
        store: store,
        config: const CustomerConfig(enableCamera: false),
        menuLatency: Duration.zero,
        seedDemoData: false,
        clock: () => now,
      );

  Future<void> passSplash(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 2700));
    await settle(tester, 900);
  }

  test('a table session resumes only within the dining window', () async {
    final store = MemoryStore();
    var now = start;
    final session = SessionController(store, clock: () => now);
    await session.startSession(7);
    expect(session.resumableTable, 7);

    now = start.add(const Duration(hours: 3, minutes: 59));
    expect(SessionController(store, clock: () => now).resumableTable, 7);

    now = start.add(const Duration(hours: 4, minutes: 1));
    final later = SessionController(store, clock: () => now);
    expect(later.resumableTable, isNull);
    // The table is still remembered for the scanner's "continue" option.
    expect(later.tableNumber, 7);
  });

  testWidgets('reopening mid-meal goes straight back to the menu', (
    tester,
  ) async {
    usePhoneScreen(tester);
    final store = MemoryStore();
    await SessionController(store, clock: () => start).startSession(7);

    final deps = await reopen(store, start.add(const Duration(minutes: 40)));
    await tester.pumpWidget(DineQrApp(dependencies: deps));
    await passSplash(tester);

    expect(find.text('Scan QR Code'), findsNothing);
    expect(find.text('Popular Dishes'), findsOneWidget);
  });

  testWidgets('an expired session opens the scanner', (tester) async {
    usePhoneScreen(tester);
    final store = MemoryStore();
    await SessionController(store, clock: () => start).startSession(7);

    final deps = await reopen(store, start.add(const Duration(hours: 6)));
    await tester.pumpWidget(DineQrApp(dependencies: deps));
    await passSplash(tester);
    expect(find.text('Scan QR Code'), findsOneWidget);
  });

  testWidgets('a takeaway session resumes while takeaway is open', (
    tester,
  ) async {
    usePhoneScreen(tester);
    final store = MemoryStore();
    await SessionController(
      store,
      clock: () => start,
    ).startSession(OrderTables.takeaway);

    final deps = await reopen(store, start.add(const Duration(minutes: 20)));
    await tester.pumpWidget(DineQrApp(dependencies: deps));
    await passSplash(tester);
    expect(find.text('Popular Dishes'), findsOneWidget);
    expect(deps.session.isTakeaway, isTrue);
  });

  testWidgets('a takeaway session is not resumed once takeaway closes', (
    tester,
  ) async {
    usePhoneScreen(tester);
    final store = MemoryStore();
    await SessionController(
      store,
      clock: () => start,
    ).startSession(OrderTables.takeaway);
    await store.write(
      StorageKeys.settings,
      jsonEncode(
        LocalSettingsRepository.defaults
            .copyWith(takeawayOrdersEnabled: false)
            .toJson(),
      ),
    );

    final deps = await reopen(store, start.add(const Duration(minutes: 20)));
    await tester.pumpWidget(DineQrApp(dependencies: deps));
    await passSplash(tester);
    expect(find.text('Scan QR Code'), findsOneWidget);
  });

  group('with a server', () {
    Future<CustomerDependencies> withServer(
      SettingsRepository settings, {
      MemoryStore? store,
      MenuRepository? menu,
      String url = 'http://api.test',
    }) {
      final s = store ?? MemoryStore();
      return CustomerDependencies.create(
        store: s,
        config: CustomerConfig(
          enableCamera: false,
          demoMode: false,
          api: ApiConfig(baseUrl: Uri.parse(url)),
        ),
        settingsRepository: settings,
        menuRepository:
            menu ?? DemoMenuRepository(latency: Duration.zero, store: s),
        orderRepository: LocalOrderRepository(
          s,
          latency: Duration.zero,
          seedDemoOrders: false,
        ),
        billingRepository: LocalBillingRepository(s),
        connectivity: const Stream.empty(),
        accessPollEvery: null,
      );
    }

    /// Stops what keeps timers running; awaiting a stream cancel would never
    /// finish under the test clock.
    Future<void> shutDown(
      WidgetTester tester,
      CustomerDependencies deps,
    ) async {
      deps.liveUpdates?.dispose().ignore();
      deps.backend?.realtime.stop().ignore();
      deps.sync?.dispose();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    }

    /// A guest seated at table 7 [ago] with a server session still valid.
    Future<void> seat(MemoryStore store, Duration ago) async {
      final since = DateTime.now().subtract(ago);
      await SessionController(store, clock: () => since).startSession(7);
      await store.write(
        'guest.session',
        jsonEncode({
          'token': 'guest-token',
          'table': 7,
          'expires': since.add(const Duration(hours: 8)).toIso8601String(),
        }),
      );
    }

    /// An earlier visit that read the restaurant from a working server.
    Future<MemoryStore> visitedBefore(WidgetTester tester) async {
      final store = MemoryStore();
      final deps = await withServer(
        _ServerSettings()..name = 'Spice Garden',
        store: store,
      );
      await tester.pumpWidget(DineQrApp(dependencies: deps));
      await tester.pump(const Duration(milliseconds: 2700));
      await settle(tester, 900);
      await shutDown(tester, deps);
      expect(store.read(StorageKeys.settingsCache), isNotNull);
      expect(store.read(StorageKeys.menuCache), isNotNull);
      return store;
    }

    final welcome = find.byType(TableConfirmationScreen);

    testWidgets('kept data belongs to its server only', (tester) async {
      usePhoneScreen(tester);
      final store = await visitedBefore(tester);

      // The same server, its address written with a trailing slash.
      final same = await withServer(
        _ServerSettings()..failures = 1000,
        store: store,
        url: 'http://api.test/',
      );
      expect(same.settings.source, DataSource.cached);
      expect(same.settings.settings.name, 'Spice Garden');
      same.sync!.dispose();
      same.liveUpdates!.dispose().ignore();

      // Another restaurant's server on the same device: nothing of the
      // first one is shown, and the old copy is dropped.
      final other = await withServer(
        _ServerSettings()..failures = 1000,
        store: store,
        url: 'https://other-hotel.example',
      );
      expect(other.settings.source, DataSource.none);
      expect(other.settings.settings.name, isNot('Spice Garden'));
      expect(other.catalog.source, isNot(DataSource.cached));
      await shutDown(tester, other);
      await shutDown(tester, same);
    });

    testWidgets('a first visit opens the scanner without waiting', (
      tester,
    ) async {
      usePhoneScreen(tester);
      final settings = _ServerSettings()..gate = Completer<void>();
      final deps = await withServer(settings);
      await tester.pumpWidget(DineQrApp(dependencies: deps));
      expect(find.byType(SplashScreen), findsOneWidget);

      // The server has not answered, and the scanner is open anyway.
      await tester.pump(const Duration(milliseconds: 2700));
      await settle(tester, 900);
      expect(find.text('Scan QR Code'), findsOneWidget);

      // A code scanned now waits for the restaurant's tables, saying so.
      await tester.tap(find.text('Use a demo QR code'));
      await settle(tester, 500);
      await tester.tap(find.text('Table 05').last);
      await settle(tester, 300);
      expect(find.textContaining('Connecting to the restaurant'), findsOne);
      expect(welcome, findsNothing);

      settings.gate!.complete();
      await settle(tester, 1000);
      await settle(tester, 1000);
      expect(welcome, findsOneWidget);
      await shutDown(tester, deps);
    });

    testWidgets('a code scanned while the server is down can be retried', (
      tester,
    ) async {
      usePhoneScreen(tester);
      final settings = _ServerSettings()..failures = 1000;
      final deps = await withServer(settings);
      await tester.pumpWidget(DineQrApp(dependencies: deps));
      await tester.pump(const Duration(milliseconds: 2700));
      await settle(tester, 900);
      expect(find.text('Scan QR Code'), findsOneWidget);

      // The server cannot be reached: the guest is told, and can rescan.
      await tester.tap(find.text('Use a demo QR code'));
      await settle(tester, 500);
      await tester.tap(find.text('Table 05').last);
      await settle(tester, 600);
      expect(find.text(const ApiException.network().message), findsOneWidget);
      expect(welcome, findsNothing);
      expect(find.text('Scan QR Code'), findsOneWidget);

      // The server is back: the same code is accepted.
      settings.failures = 0;
      await tester.tap(find.text('Use a demo QR code'));
      await settle(tester, 500);
      await tester.tap(find.text('Table 05').last);
      await settle(tester, 1000);
      await settle(tester, 1000);
      expect(welcome, findsOneWidget);
      await shutDown(tester, deps);
    });

    testWidgets('a returning guest opens on the kept restaurant at once', (
      tester,
    ) async {
      usePhoneScreen(tester);
      final store = await visitedBefore(tester);
      await seat(store, const Duration(minutes: 20));

      // The server is asleep: nothing it sends arrives during the splash.
      final settings = _ServerSettings()
        ..name = 'Spice Garden & Grill'
        ..gate = Completer<void>();
      final deps = await withServer(
        settings,
        store: store,
        menu: _GatedMenu(settings.gate!.future),
      );
      expect(deps.settings.source, DataSource.cached);
      await tester.pumpWidget(DineQrApp(dependencies: deps));
      await tester.pump(const Duration(milliseconds: 2700));
      await settle(tester, 900);

      // Straight back to the menu of the last visit.
      expect(find.text('Popular Dishes'), findsOneWidget);
      expect(find.textContaining('Spice Garden'), findsWidgets);
      expect(find.textContaining('Spice Garden & Grill'), findsNothing);
      expect(deps.catalog.source, DataSource.cached);

      // The server wakes: its answer replaces the kept copies.
      settings.gate!.complete();
      await settle(tester, 600);
      expect(find.textContaining('Spice Garden & Grill'), findsWidgets);
      expect(deps.settings.source, DataSource.fresh);
      expect(deps.catalog.source, DataSource.fresh);
      expect(deps.sync!.isUpToDate, isTrue);
      await shutDown(tester, deps);
    });

    testWidgets('a seated guest with nothing kept waits for the server', (
      tester,
    ) async {
      // The first start after updating from a version that kept nothing:
      // the restaurant's tables decide whether the session can resume.
      usePhoneScreen(tester);
      final store = MemoryStore();
      await seat(store, const Duration(minutes: 20));
      final settings = _ServerSettings()..gate = Completer<void>();
      final deps = await withServer(settings, store: store);
      await tester.pumpWidget(DineQrApp(dependencies: deps));

      await tester.pump(const Duration(milliseconds: 2700));
      expect(find.text('Connecting to the restaurant…'), findsOneWidget);
      await tester.pump(SplashScreen.slowAfter);
      expect(find.textContaining('can take up to a minute'), findsOneWidget);

      settings.gate!.complete();
      await settle(tester, 900);
      expect(find.text('Popular Dishes'), findsOneWidget);
      await shutDown(tester, deps);
    });

    testWidgets('…and gets a retry when it cannot be reached', (tester) async {
      usePhoneScreen(tester);
      final store = MemoryStore();
      await seat(store, const Duration(minutes: 20));
      // The read started with the app and the splash's own one both fail.
      final settings = _ServerSettings()..failures = 2;
      final deps = await withServer(settings, store: store);
      await tester.pumpWidget(DineQrApp(dependencies: deps));
      await tester.pump(const Duration(milliseconds: 2700));

      expect(find.text("Can't reach the restaurant"), findsOneWidget);
      expect(find.text(const ApiException.network().message), findsOneWidget);

      await tester.tap(find.text('Try again'));
      await settle(tester, 900);
      expect(find.text('Popular Dishes'), findsOneWidget);
      await shutDown(tester, deps);
    });
  });
}

/// The demo menu, held back until [gate] completes (a server asleep).
class _GatedMenu extends DemoMenuRepository {
  _GatedMenu(this.gate) : super(latency: Duration.zero);

  final Future<void> gate;

  @override
  Future<List<MenuCategory>> fetchCategories() async {
    await gate;
    return super.fetchCategories();
  }
}

/// Restaurant settings from a server that can be slow ([gate]) or fail
/// ([failures] times).
class _ServerSettings implements SettingsRepository {
  Completer<void>? gate;
  int failures = 0;
  int calls = 0;
  String name = 'Server Restaurant';

  @override
  Future<RestaurantSettings> fetchSettings() async {
    calls++;
    await gate?.future;
    if (failures > 0) {
      failures--;
      throw const ApiException.network();
    }
    return RestaurantSettings(name: name, takeawayOrdersEnabled: true);
  }

  @override
  Future<List<RestaurantTable>> fetchTables() async => [
    for (var n = 1; n <= 30; n++) RestaurantTable(number: n),
  ];

  @override
  Future<void> saveSettings(RestaurantSettings settings) async {}

  @override
  Future<DiscountOffer> saveOffer(
    DiscountOffer offer, {
    String? originalCode,
  }) async => offer;

  @override
  Future<DiscountOffer> setOfferActive(String code, bool active) =>
      throw UnimplementedError();

  @override
  Future<void> deleteOffer(String code) async {}

  @override
  Future<void> saveTables(List<RestaurantTable> tables) async {}

  @override
  Future<void> reset() async {}
}
