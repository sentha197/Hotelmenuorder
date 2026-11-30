import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_customer/app/server_sync.dart';
import 'package:flutter_test/flutter_test.dart';

/// A server that fails until [down] is cleared, counting reads.
class _Settings implements SettingsRepository {
  bool down = true;
  int reads = 0;

  @override
  Future<RestaurantSettings> fetchSettings() async {
    reads++;
    if (down) throw const ApiException.network();
    return const RestaurantSettings(name: 'Spice Garden');
  }

  @override
  Future<List<RestaurantTable>> fetchTables() async {
    if (down) throw const ApiException.network();
    return const [RestaurantTable(number: 1)];
  }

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

class _Menu extends DemoMenuRepository {
  _Menu(this.settings) : super(latency: Duration.zero);

  final _Settings settings;

  @override
  Future<List<MenuCategory>> fetchCategories() async {
    if (settings.down) throw const ApiException.network();
    return super.fetchCategories();
  }
}

void main() {
  late _Settings server;
  late SettingsController settings;
  late CatalogController catalog;
  late StreamController<bool> connection;
  late ServerSync sync;

  // Built inside each test, so its streams and futures run on the test clock.
  void open() {
    server = _Settings();
    settings = SettingsController(server, const GuestAccess(), null);
    catalog = CatalogController(_Menu(server), MemoryStore());
    connection = StreamController<bool>.broadcast();
    sync = ServerSync(
      settings: settings,
      catalog: catalog,
      connectivity: connection.stream,
    );
    addTearDown(() {
      sync.dispose();
      connection.close();
    });
  }

  testWidgets('retries with growing waits, then stops', (tester) async {
    open();
    sync.start();
    await tester.pump();
    expect(server.reads, 1);

    // 3 s, 8 s, 15 s, 30 s, 30 s, 30 s: one read after each wait.
    final waits = [3, 8, 15, 30, 30, 30];
    for (final (i, seconds) in waits.indexed) {
      await tester.pump(
        Duration(seconds: seconds) - const Duration(milliseconds: 1),
      );
      expect(server.reads, i + 1, reason: 'before wait ${i + 1}');
      await tester.pump(const Duration(milliseconds: 1));
      expect(server.reads, i + 2, reason: 'after wait ${i + 1}');
    }
    expect(server.reads, sync.maxAttempts + 1);

    // Then it rests: no more reads however long the server stays down.
    await tester.pump(const Duration(minutes: 30));
    expect(server.reads, sync.maxAttempts + 1);
    expect(settings.hasSettings, isFalse);
    expect(catalog.state, LoadState.error);
  });

  testWidgets('the connection coming back retries at once', (tester) async {
    open();
    sync.start();
    await tester.pump(const Duration(minutes: 30));
    final reads = server.reads;

    server.down = false;
    connection.add(false); // going offline asks nothing
    await tester.pump();
    expect(server.reads, reads);
    connection.add(true);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pump();
    expect(server.reads, reads + 1);
    expect(settings.source, DataSource.fresh);
    expect(catalog.source, DataSource.fresh);
    expect(sync.isUpToDate, isTrue);

    // Up to date: nothing more is asked.
    connection.add(true);
    sync.retryNow();
    await tester.pump(const Duration(minutes: 5));
    expect(server.reads, reads + 1);
  });

  testWidgets('stops retrying once the server answers', (tester) async {
    open();
    sync.start();
    await tester.pump();
    server.down = false;
    await tester.pump(const Duration(seconds: 3));
    expect(sync.isUpToDate, isTrue);
    final reads = server.reads;
    await tester.pump(const Duration(minutes: 10));
    expect(server.reads, reads);
  });

  testWidgets('callers waiting for settings share one read', (tester) async {
    open();
    server.down = false;
    final a = sync.ensureSettings();
    final b = sync.ensureSettings();
    expect(identical(a, b), isTrue);
    await tester.pump();
    await Future.wait([a, b]);
    expect(server.reads, 1);
  });
}
