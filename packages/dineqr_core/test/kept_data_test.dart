import 'dart:convert';
import 'dart:io';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// Settings and tables from a server that can fail ([failing]).
class _Server implements SettingsRepository {
  _Server({this.name = 'Spice Garden'});

  String name;
  bool failing = false;
  int reads = 0;

  @override
  Future<RestaurantSettings> fetchSettings() async {
    reads++;
    if (failing) throw const ApiException.network();
    return RestaurantSettings(
      name: name,
      currencyCode: 'INR',
      takeawayOrdersEnabled: true,
      serviceChargeBasisPoints: 250,
    );
  }

  @override
  Future<List<RestaurantTable>> fetchTables() async {
    if (failing) throw const ApiException.network();
    return const [
      RestaurantTable(number: 2, seats: 2, area: 'Terrace'),
      RestaurantTable(number: 1),
      RestaurantTable(number: 3, isActive: false),
    ];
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

/// The demo menu, served by a server that can fail.
class _Menu implements MenuRepository {
  bool failing = false;
  List<MenuItem> items = demoMenuItems;
  final _demo = DemoMenuRepository(latency: Duration.zero);

  @override
  Future<List<MenuCategory>> fetchCategories() async {
    if (failing) throw const ApiException.network();
    return _demo.fetchCategories();
  }

  @override
  Future<List<MenuItem>> fetchMenu() async {
    if (failing) throw const ApiException.network();
    return items;
  }

  @override
  Future<List<Promotion>> fetchPromotions() async {
    if (failing) throw const ApiException.network();
    return _demo.fetchPromotions();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final now = DateTime.utc(2026, 11, 26, 12);

  SnapshotCache cache(
    KeyValueStore store, {
    String key = 'cache.test',
    String scope = 'https://api.example',
    Duration maxAge = const Duration(days: 7),
    DateTime? at,
  }) => SnapshotCache(
    store,
    key,
    scope: scope,
    maxAge: maxAge,
    clock: () => at ?? now,
  );

  group('SnapshotCache', () {
    test('returns what was written, with when', () async {
      final store = MemoryStore();
      await cache(store).write({'a': 1});
      final entry = cache(store).read();
      expect(entry!.data, {'a': 1});
      expect(entry.savedAt, now);
    });

    test('does not rewrite unchanged data, except to renew its age', () async {
      final store = _CountingStore();
      var at = now;
      final kept = SnapshotCache(
        store,
        'cache.test',
        scope: 'https://api.example',
        maxAge: const Duration(days: 7),
        clock: () => at,
      );
      await kept.write({'a': 1});
      await kept.write({'a': 1});
      expect(store.writes, 1);
      await kept.write({'a': 2});
      expect(store.writes, 2);
      at = now.add(SnapshotCache.unchangedRewriteAfter);
      await kept.write({'a': 2});
      expect(store.writes, 3);
      expect(cache(store, at: at).read()!.savedAt, at);
    });

    test('ignores and removes a copy from another server', () async {
      final store = MemoryStore();
      await cache(store).write({'a': 1});
      expect(cache(store, scope: 'http://10.0.2.2:5264').read(), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(store.read('cache.test'), isNull);
    });

    test('ignores a copy older than its limit, or from the future', () async {
      final store = MemoryStore();
      await cache(store).write({'a': 1});
      expect(
        cache(store, at: now.add(const Duration(days: 6))).read(),
        isNotNull,
      );
      expect(cache(store, at: now.add(const Duration(days: 8))).read(), isNull);

      await cache(store).write({'a': 1});
      expect(
        cache(store, at: now.subtract(const Duration(hours: 1))).read(),
        isNull,
      );
    });

    test('ignores another format version and unreadable data', () async {
      final store = MemoryStore();
      await store.write(
        'cache.test',
        jsonEncode({
          'v': SnapshotCache.formatVersion + 1,
          'scope': 'https://api.example',
          'savedAt': now.toIso8601String(),
          'data': {'a': 1},
        }),
      );
      expect(cache(store).read(), isNull);

      await store.write('cache.test', '{not json');
      expect(cache(store).read(), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(store.read('cache.test'), isNull);
    });
  });

  group('settings kept between starts', () {
    SettingsController controller(SettingsRepository repo, KeyValueStore s) =>
        SettingsController(
          repo,
          const GuestAccess(),
          null,
          cache: cache(s, key: StorageKeys.settingsCache),
        );

    test('a load keeps a copy that the next start shows at once', () async {
      final store = MemoryStore();
      final first = controller(_Server(), store);
      expect(first.restoreCached(), isFalse);
      expect(first.hasSettings, isFalse);
      await first.load();
      expect(first.source, DataSource.fresh);
      await Future<void>.delayed(Duration.zero);

      final server = _Server()..failing = true;
      final next = controller(server, store);
      expect(next.restoreCached(), isTrue);
      expect(next.source, DataSource.cached);
      expect(next.settings.name, 'Spice Garden');
      expect(next.settings.serviceChargeBasisPoints, 250);
      expect(next.tables.map((t) => t.number), [1, 2, 3]);
      expect(next.tables[1].area, 'Terrace');
      expect(next.isOrderable(1), isTrue);
      expect(next.isOrderable(3), isFalse);
      expect(next.isOrderable(OrderTables.takeaway), isTrue);
      // Nothing was asked of the server.
      expect(server.reads, 0);
    });

    test('the server\'s answer replaces the kept copy', () async {
      final store = MemoryStore();
      await controller(_Server(), store).load();
      await Future<void>.delayed(Duration.zero);

      final next = controller(_Server(name: 'Spice Garden Cafe'), store)
        ..restoreCached();
      var notified = 0;
      next.addListener(() => notified++);
      await next.load();
      expect(next.settings.name, 'Spice Garden Cafe');
      expect(next.source, DataSource.fresh);
      expect(notified, 1);
      // A kept copy never overwrites data already loaded.
      expect(next.restoreCached(), isFalse);
      expect(next.settings.name, 'Spice Garden Cafe');
    });

    test('a failed load keeps the copy on screen', () async {
      final store = MemoryStore();
      await controller(_Server(), store).load();
      await Future<void>.delayed(Duration.zero);

      final next = controller(_Server()..failing = true, store)
        ..restoreCached();
      await expectLater(next.load(), throwsA(isA<ApiException>()));
      expect(next.source, DataSource.cached);
      expect(next.settings.name, 'Spice Garden');
    });

    test('damaged settings are dropped, not shown', () async {
      Future<MemoryStore> keep(Map<String, dynamic> settings) async {
        final store = MemoryStore();
        await cache(store, key: StorageKeys.settingsCache).write({
          'settings': settings,
          'tables': [
            {'number': 1, 'active': true},
          ],
        });
        return store;
      }

      final valid = const RestaurantSettings().toJson();
      for (final bad in [
        {...valid, 'currency': 'XYZ'},
        {...valid, 'taxRate': -5},
        {...valid, 'utcOffset': 5000},
        {...valid, 'serviceRate': 'lots'},
      ]) {
        final store = await keep(bad);
        final next = controller(_Server(), store);
        expect(next.restoreCached(), isFalse, reason: '$bad');
        expect(next.hasSettings, isFalse);
        await Future<void>.delayed(Duration.zero);
        expect(store.read(StorageKeys.settingsCache), isNull);
      }

      final store = MemoryStore();
      await cache(store, key: StorageKeys.settingsCache).write({
        'settings': valid,
        'tables': [
          {'number': 4},
          {'number': 4},
        ],
      });
      expect(controller(_Server(), store).restoreCached(), isFalse);
    });

    test('without a cache nothing is kept (the admin app)', () async {
      final store = MemoryStore();
      final admin = SettingsController(_Server(), const GuestAccess(), null);
      await admin.load();
      expect(admin.restoreCached(), isFalse);
      expect(store.read(StorageKeys.settingsCache), isNull);
    });
  });

  group('menu kept between starts', () {
    CatalogController catalog(MenuRepository repo, KeyValueStore store) =>
        CatalogController(
          repo,
          store,
          cache: cache(store, key: StorageKeys.menuCache),
        );

    Future<MemoryStore> visitedOnce() async {
      final store = MemoryStore();
      await catalog(_Menu(), store).load();
      await Future<void>.delayed(Duration.zero);
      return store;
    }

    test('shows the kept menu at once, then the server\'s', () async {
      final store = await visitedOnce();
      final menu = _Menu()
        ..items = [
          for (final item in demoMenuItems)
            item.id == demoMenuItems.first.id
                ? item.copyWith(price: const Money.rupees(999))
                : item,
        ];
      final next = catalog(menu, store);
      final states = <(LoadState, DataSource)>[];
      next.addListener(() => states.add((next.state, next.source)));

      final loading = next.load();
      // Before the server has answered.
      expect(next.state, LoadState.ready);
      expect(next.source, DataSource.cached);
      expect(next.items, hasLength(demoMenuItems.length));
      expect(
        next.byId(demoMenuItems.first.id)!.price,
        demoMenuItems.first.price,
      );

      await loading;
      expect(next.source, DataSource.fresh);
      expect(next.byId(demoMenuItems.first.id)!.price, const Money.rupees(999));
      // Never a loading state in between.
      expect(states.map((s) => s.$1), everyElement(LoadState.ready));
    });

    test('a server that cannot be reached leaves the kept menu', () async {
      final store = await visitedOnce();
      final next = catalog(_Menu()..failing = true, store);
      await next.load();
      expect(next.state, LoadState.ready);
      expect(next.source, DataSource.cached);
      expect(next.items, isNotEmpty);
      expect(
        next.promotions.length,
        (await DemoMenuRepository(
          latency: Duration.zero,
        ).fetchPromotions()).length,
      );

      // A later forced load (the background retry) brings the current one.
      final recovered = catalog(_Menu(), store)..load().ignore();
      await recovered.load(force: true);
      expect(recovered.source, DataSource.fresh);
    });

    test('with nothing kept a failure is still an error', () async {
      final next = catalog(_Menu()..failing = true, MemoryStore());
      await next.load();
      expect(next.state, LoadState.error);
      expect(next.source, DataSource.none);
    });

    test('an empty or damaged copy is ignored', () async {
      final store = MemoryStore();
      await cache(store, key: StorageKeys.menuCache).write({
        'categories': <Object>[],
        'items': <Object>[],
        'promotions': <Object>[],
      });
      final next = catalog(_Menu()..failing = true, store);
      await next.load();
      expect(next.state, LoadState.error);

      await cache(store, key: StorageKeys.menuCache).write({'items': 5});
      final again = catalog(_Menu()..failing = true, store);
      await again.load();
      expect(again.state, LoadState.error);
    });
  });

  group('prices from kept data', () {
    /// The bill a guest would see (and send as `expectedTotal`) for one of
    /// every orderable dish, twice, with [coupon] applied.
    Map<String, Object?> priceEverything({
      required SettingsController settings,
      required CatalogController catalog,
      required String coupon,
    }) {
      final cart = CartController(
        MemoryStore(),
        pricingSource: () => settings.pricing,
        offerLookup: settings.settings.offerByCode,
        promotionSource: () => catalog.promotions,
        clock: () => now,
      );
      for (final item in catalog.items.where((i) => i.isOrderable)) {
        cart.add(item, quantity: 2);
      }
      expect(cart.applyOffer(coupon), isNull);
      final quote = cart.quote;
      return {
        'bill': quote.bill.toJson(),
        'savings': {
          for (final e in quote.savings.entries) e.key: e.value.amount.paise,
        },
        'formatted': CurrencyFormatter.format(quote.bill.total),
      };
    }

    test(
      'a kept menu and settings price a cart exactly as fresh ones',
      () async {
        final restaurant = RestaurantSettings(
          name: 'Spice Garden',
          taxName: 'GST',
          taxRateBasisPoints: 500,
          serviceChargeBasisPoints: 750,
          currencyCode: 'INR',
          offers: const [
            DiscountOffer(
              code: 'FEAST15',
              title: 'Feast',
              type: DiscountType.percent,
              value: 1500,
              minSubtotal: Money.rupees(300),
              maxDiscount: Money.rupees(250),
            ),
          ],
        );
        final special = Promotion(
          id: 'sp1',
          kind: PromotionKind.special,
          title: 'Biryani day',
          discountType: DiscountType.percent,
          discountValue: 2000,
          items: [PromotionItem(demoMenuItems.first.id)],
        );
        final combo = Promotion(
          id: 'cb1',
          kind: PromotionKind.combo,
          title: 'Lunch combo',
          comboPrice: const Money.rupees(299),
          items: [
            PromotionItem(demoMenuItems[1].id),
            PromotionItem(demoMenuItems[2].id),
          ],
        );
        final store = MemoryStore();
        final server = _FixedSettings(restaurant, const [
          RestaurantTable(number: 1),
        ]);
        final menu = _FixedMenu(
          await DemoMenuRepository(latency: Duration.zero).fetchCategories(),
          demoMenuItems,
          [special, combo],
        );

        final freshSettings = SettingsController(
          server,
          const GuestAccess(),
          null,
          cache: cache(store, key: StorageKeys.settingsCache),
        );
        await freshSettings.load();
        final freshMenu = CatalogController(
          menu,
          store,
          cache: cache(store, key: StorageKeys.menuCache),
        );
        await freshMenu.load();
        final fresh = priceEverything(
          settings: freshSettings,
          catalog: freshMenu,
          coupon: 'FEAST15',
        );
        await Future<void>.delayed(Duration.zero);

        final keptSettings = SettingsController(
          _Server()..failing = true,
          const GuestAccess(),
          null,
          cache: cache(store, key: StorageKeys.settingsCache),
        )..restoreCached();
        final keptMenu = CatalogController(
          _Menu()..failing = true,
          store,
          cache: cache(store, key: StorageKeys.menuCache),
        );
        await keptMenu.load();
        expect(keptSettings.source, DataSource.cached);
        expect(keptMenu.source, DataSource.cached);
        final kept = priceEverything(
          settings: keptSettings,
          catalog: keptMenu,
          coupon: 'FEAST15',
        );

        expect(jsonEncode(kept), jsonEncode(fresh));
        final bill = fresh['bill']! as Map<String, dynamic>;
        // The case really exercises tax, service and both kinds of discount.
        expect(bill['tax'], greaterThan(0));
        expect(bill['service'], greaterThan(0));
        expect((fresh['savings']! as Map).values, isNotEmpty);
        expect(bill['discount'], greaterThan(0));
      },
    );

    test('the kept currency and time zone are in force at once', () async {
      final store = MemoryStore();
      await SettingsController(
        _FixedSettings(
          const RestaurantSettings(currencyCode: 'USD', utcOffsetMinutes: -300),
          const [RestaurantTable(number: 1)],
        ),
        const GuestAccess(),
        null,
        cache: cache(store, key: StorageKeys.settingsCache),
      ).load();
      await Future<void>.delayed(Duration.zero);
      // Another restaurant's formatting until the kept copy is restored.
      CurrencyFormatter.configure('INR');
      RestaurantTime.configure(330);
      addTearDown(() {
        CurrencyFormatter.configure('INR');
        RestaurantTime.configure(330);
      });

      SettingsController(
        _Server()..failing = true,
        const GuestAccess(),
        null,
        cache: cache(store, key: StorageKeys.settingsCache),
      ).restoreCached();
      expect(CurrencyFormatter.code, 'USD');
      expect(CurrencyFormatter.format(const Money(1050)), contains(r'$'));
      expect(RestaurantTime.offset, const Duration(minutes: -300));
    });

    test('two servers on one device never see each other\'s data', () async {
      final store = MemoryStore();
      SnapshotCache at(String scope, String key) =>
          cache(store, key: key, scope: scope);
      await SettingsController(
        _Server(name: 'Hotel A'),
        const GuestAccess(),
        null,
        cache: at('https://a.example', StorageKeys.settingsCache),
      ).load();
      await CatalogController(
        _Menu(),
        store,
        cache: at('https://a.example', StorageKeys.menuCache),
      ).load();
      await Future<void>.delayed(Duration.zero);

      final b = SettingsController(
        _Server(name: 'Hotel B')..failing = true,
        const GuestAccess(),
        null,
        cache: at('https://b.example', StorageKeys.settingsCache),
      );
      expect(b.restoreCached(), isFalse);
      expect(b.settings.name, isNot('Hotel A'));
      final bMenu = CatalogController(
        _Menu()..failing = true,
        store,
        cache: at('https://b.example', StorageKeys.menuCache),
      );
      await bMenu.load();
      expect(bMenu.source, DataSource.none);
      expect(bMenu.items, isEmpty);
    });
  });

  // Production data through the same save-and-restore path, when its JSON
  // is supplied (DINEQR_FIXTURES=<folder with settings, tables and menu
  // .json>); read-only copies, never committed.
  final fixtures = Platform.environment['DINEQR_FIXTURES'];
  test('real server data survives being kept unchanged', () async {
    Object? read(String name) =>
        jsonDecode(File('$fixtures/$name.json').readAsStringSync());
    final settingsJson = read('settings')! as Map<String, dynamic>;
    final tablesJson = read('tables')! as List;
    final menuJson = read('menu')! as Map<String, dynamic>;

    final settings = RestaurantSettings.fromJson(settingsJson);
    final tables = [
      for (final t in tablesJson)
        RestaurantTable.fromJson(t as Map<String, dynamic>),
    ];
    final categories = [
      for (final c in menuJson['categories'] as List)
        MenuCategory.fromJson(c as Map<String, dynamic>),
    ];
    final byId = {for (final c in categories) c.id: c};
    final items = [
      for (final i in menuJson['items'] as List)
        MenuItem.fromJson(i as Map<String, dynamic>, categories: byId),
    ];
    final promotions = [
      for (final p in menuJson['promotions'] as List? ?? const [])
        Promotion.fromJson(p as Map<String, dynamic>),
    ];

    final store = MemoryStore();
    final served = _FixedSettings(settings, tables);
    await SettingsController(
      served,
      const GuestAccess(),
      null,
      cache: cache(store, key: StorageKeys.settingsCache),
    ).load();
    await CatalogController(
      _FixedMenu(categories, items, promotions),
      store,
      cache: cache(store, key: StorageKeys.menuCache),
    ).load();
    await Future<void>.delayed(Duration.zero);

    final keptSettings = SettingsController(
      served,
      const GuestAccess(),
      null,
      cache: cache(store, key: StorageKeys.settingsCache),
    );
    expect(keptSettings.restoreCached(), isTrue);
    expect(
      jsonEncode(keptSettings.settings.toJson()),
      jsonEncode(settings.toJson()),
    );
    expect(
      jsonEncode([for (final t in keptSettings.tables) t.toJson()]),
      jsonEncode([
        for (final t in [
          ...tables,
        ]..sort((a, b) => a.number.compareTo(b.number)))
          t.toJson(),
      ]),
    );

    final keptMenu = CatalogController(
      _Menu()..failing = true,
      store,
      cache: cache(store, key: StorageKeys.menuCache),
    );
    await keptMenu.load();
    expect(keptMenu.source, DataSource.cached);
    expect(
      jsonEncode([for (final i in keptMenu.allItems) i.toJson()]),
      jsonEncode([for (final i in items) i.toJson()]),
    );
    expect(
      jsonEncode([for (final c in keptMenu.allCategories) c.toJson()]),
      jsonEncode([for (final c in categories) c.toJson()]),
    );
    expect(
      jsonEncode([for (final p in keptMenu.promotions) p.toJson()]),
      jsonEncode([for (final p in promotions) p.toJson()]),
    );
    // ignore: avoid_print
    print(
      'kept: "${settings.name}", ${tables.length} tables, '
      '${items.length} dishes, ${categories.length} categories, '
      '${promotions.length} promotions',
    );
  }, skip: fixtures == null ? 'set DINEQR_FIXTURES to run' : false);
}

class _FixedSettings extends _Server {
  _FixedSettings(this.settings, this.tables);

  final RestaurantSettings settings;
  final List<RestaurantTable> tables;

  @override
  Future<RestaurantSettings> fetchSettings() async => settings;

  @override
  Future<List<RestaurantTable>> fetchTables() async => tables;
}

class _FixedMenu extends _Menu {
  _FixedMenu(this.categories, List<MenuItem> items, this.promos) {
    this.items = items;
  }

  final List<MenuCategory> categories;
  final List<Promotion> promos;

  @override
  Future<List<MenuCategory>> fetchCategories() async => categories;

  @override
  Future<List<Promotion>> fetchPromotions() async => promos;
}

class _CountingStore extends MemoryStore {
  int writes = 0;

  @override
  Future<void> write(String key, String value) {
    writes++;
    return super.write(key, value);
  }
}
