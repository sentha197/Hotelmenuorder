// Start-up timing against a simulated hosted server: how long a guest waits
// (in app time) before the first page after the splash appears, and before
// the menu is on screen, when the server is warm, waking from sleep (a
// Render free instance takes about a minute) or unreachable.
//
// Run with `flutter test test/startup_benchmark_test.dart`; each scenario
// prints one line. The assertions are the start-up guarantees.

import 'dart:async';
import 'dart:convert';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_customer/app/app.dart';
import 'package:dineqr_customer/app/dependencies.dart';
import 'package:dineqr_customer/state/session_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_flow_test.dart' show usePhoneScreen;

/// One hosted server shared by every repository: asleep until the first
/// request has waited [coldStart], then answering in [rtt]. When
/// [reachable] is false every request fails at the client timeout.
class _Server {
  _Server({
    this.coldStart = Duration.zero,
    this.rtt = const Duration(milliseconds: 300),
    this.reachable = true,
  });

  final Duration coldStart;
  final Duration rtt;
  bool reachable;
  Future<void>? _awake;
  int requests = 0;

  Future<T> call<T>(T Function() answer) async {
    requests++;
    if (!reachable) {
      await Future<void>.delayed(const Duration(seconds: 20));
      throw const ApiException.timeout();
    }
    await (_awake ??= Future<void>.delayed(coldStart));
    await Future<void>.delayed(rtt);
    return answer();
  }
}

class _Settings implements SettingsRepository {
  _Settings(this.server);

  final _Server server;

  @override
  Future<RestaurantSettings> fetchSettings() => server.call(
    () => const RestaurantSettings(
      name: 'Server Restaurant',
      takeawayOrdersEnabled: true,
    ),
  );

  @override
  Future<List<RestaurantTable>> fetchTables() => server.call(
    () => [for (var n = 1; n <= 30; n++) RestaurantTable(number: n)],
  );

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

class _Menu implements MenuRepository {
  _Menu(this.server);

  final _Server server;
  final _demo = DemoMenuRepository(latency: Duration.zero);

  @override
  Future<List<MenuCategory>> fetchCategories() async {
    final categories = await _demo.fetchCategories();
    return server.call(() => categories);
  }

  @override
  Future<List<MenuItem>> fetchMenu() async {
    final items = await _demo.fetchMenu();
    return server.call(() => items);
  }

  @override
  Future<List<Promotion>> fetchPromotions() async {
    final promotions = await _demo.fetchPromotions();
    return server.call(() => promotions);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<CustomerDependencies> _open(MemoryStore store, _Server server) =>
    CustomerDependencies.create(
      store: store,
      config: CustomerConfig(
        enableCamera: false,
        demoMode: false,
        api: ApiConfig(baseUrl: Uri.parse('http://api.test')),
      ),
      settingsRepository: _Settings(server),
      menuRepository: _Menu(server),
      orderRepository: LocalOrderRepository(
        store,
        latency: Duration.zero,
        seedDemoOrders: false,
      ),
      billingRepository: LocalBillingRepository(store),
      connectivity: const Stream.empty(),
      accessPollEvery: null,
    );

/// A guest seated at table 7 [ago], with a server session still valid.
Future<void> _seat(MemoryStore store, Duration ago) async {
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

final _landing = find.byWidgetPredicate(
  (w) =>
      w.runtimeType.toString() == 'HomeScreen' ||
      w.runtimeType.toString() == 'QrScannerScreen',
);
final _scanner = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == 'QrScannerScreen',
);
final _menu = find.text('Popular Dishes');

/// Runs the app until [until] (or [limit]) and reports when the landing
/// page and the menu first appeared, in app time.
Future<({Duration? landing, Duration? menu, bool scanner})> _run(
  WidgetTester tester,
  CustomerDependencies deps, {
  Duration limit = const Duration(seconds: 150),
}) async {
  await tester.pumpWidget(DineQrApp(dependencies: deps));
  const step = Duration(milliseconds: 100);
  var t = Duration.zero;
  Duration? landing;
  Duration? menu;
  while (t < limit) {
    await tester.pump(step);
    t += step;
    if (landing == null && _landing.evaluate().isNotEmpty) landing = t;
    if (menu == null && _menu.evaluate().isNotEmpty) menu = t;
    if (landing != null && (menu != null || _scanner.evaluate().isNotEmpty)) {
      break;
    }
  }
  final scanner = _scanner.evaluate().isNotEmpty;
  deps.liveUpdates?.dispose().ignore();
  deps.backend?.realtime.stop().ignore();
  try {
    (deps as dynamic).sync?.dispose();
  } on NoSuchMethodError {
    // Code from before ServerSync (the baseline measurement).
  }
  await tester.pumpWidget(const SizedBox());
  // Lets any request still in flight finish under the test clock.
  await tester.pump(const Duration(minutes: 3));
  return (landing: landing, menu: menu, scanner: scanner);
}

String _s(Duration? d) => d == null
    ? 'never (>150 s)'
    : '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';

void _report(
  String scenario,
  ({Duration? landing, Duration? menu, bool scanner}) r,
) {
  // ignore: avoid_print
  print(
    'STARTUP | $scenario | landing ${_s(r.landing)}'
    '${r.landing == null
        ? ' (still on splash)'
        : r.scanner
        ? ' (scanner)'
        : ' (home)'}'
    ' | menu ${r.scanner ? 'n/a' : _s(r.menu)}',
  );
  // The guarantee: whatever the server does, the guest is past the splash
  // as soon as its animation (2.6 s) ends, and a returning guest sees the
  // menu at the same moment.
  expect(r.landing, lessThan(const Duration(seconds: 3)), reason: scenario);
  if (!r.scanner) {
    expect(r.menu, lessThan(const Duration(seconds: 3)), reason: scenario);
  }
}

/// A first, successful start against a warm server: what a returning
/// guest's device has kept from earlier visits.
Future<void> _visitOnce(WidgetTester tester, MemoryStore store) async {
  await _run(tester, await _open(store, _Server()));
}

/// Server conditions, from production measured on 2026-11-26: a request
/// to a sleeping Render instance waited 25.5 s, the first reads after it
/// (cold database connections, Neon) about 1.1 s, warm ones 0.2-0.3 s.
final _conditions = <String, _Server Function()>{
  'Render awake (0.3 s/request)': _Server.new,
  'Render sleeping (25.5 s wake)': () =>
      _Server(coldStart: const Duration(milliseconds: 25500)),
  'Neon cold (1.1 s/request)': () =>
      _Server(rtt: const Duration(milliseconds: 1100)),
  'poor connection (3 s/request)': () =>
      _Server(rtt: const Duration(seconds: 3)),
  'Render unavailable (20 s timeouts)': () => _Server(reachable: false),
};

void main() {
  for (final MapEntry(key: condition, value: server) in _conditions.entries) {
    group(condition, () {
      testWidgets('fresh install', (tester) async {
        usePhoneScreen(tester);
        final r = await _run(tester, await _open(MemoryStore(), server()));
        _report('$condition | fresh install', r);
      });

      testWidgets('returning guest, new visit', (tester) async {
        usePhoneScreen(tester);
        final store = MemoryStore();
        await _visitOnce(tester, store);
        final r = await _run(tester, await _open(store, server()));
        _report('$condition | returning guest, new visit', r);
      });

      testWidgets('returning guest mid-meal', (tester) async {
        usePhoneScreen(tester);
        final store = MemoryStore();
        await _seat(store, const Duration(minutes: 20));
        await _visitOnce(tester, store);
        final r = await _run(tester, await _open(store, server()));
        _report('$condition | returning guest mid-meal', r);
      });
    });
  }
}
