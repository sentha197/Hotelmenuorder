import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/widgets.dart';

import '../state/session_controller.dart';
import '../state/shell_controller.dart';
import 'server_sync.dart';

/// Runtime switches for the customer app.
class CustomerConfig {
  const CustomerConfig({
    this.enableCamera = true,
    this.demoMode = true,
    this.api,
  });

  /// From the build:
  /// - `--dart-define=DINEQR_API_URL=<url>` runs against the DineQR API;
  /// - `--dart-define=DINEQR_MODE=demo` runs the offline demo explicitly.
  /// Without either, a debug build uses the local development API
  /// ([ApiConfig.localDevelopmentUrl]) and a profile or release build the
  /// deployed API ([ApiConfig.productionUrl]). An address that cannot work
  /// leaves [isConfigured] false, and the app says so instead of showing any
  /// invented data.
  factory CustomerConfig.fromEnvironment() {
    const mode = String.fromEnvironment('DINEQR_MODE');
    if (mode == 'demo') return const CustomerConfig();
    return CustomerConfig(demoMode: false, api: ApiConfig.fromEnvironment());
  }

  /// When false the QR screen always uses demo mode (used by tests).
  final bool enableCamera;

  /// Offline demo: sample orders and the labelled kitchen simulator on the
  /// tracking screen. Off in production builds.
  final bool demoMode;

  /// The DineQR API (backend mode).
  final ApiConfig? api;

  bool get isConfigured => demoMode || api != null;

  AppConfig get app => AppConfig(demoMode: demoMode);
}

/// Creates and wires the customer app's state. Staff sign-in, staff
/// accounts and inventory are not part of this app; privileged actions are
/// refused by [GuestAccess]. Guests take no payment in the app: they pay at
/// the restaurant's billing counter.
class CustomerDependencies {
  CustomerDependencies._({
    required this.config,
    required this.services,
    required this.session,
    required this.access,
    required this.locationAccess,
    required this.legal,
    required this.cart,
    required this.shell,
    this.backend,
    this.liveUpdates,
    this.sync,
  });

  /// How long a kept copy of the restaurant's settings, and of its menu, may
  /// be shown while the current one loads. Older copies are dropped: after
  /// that long the guest waits for the server instead.
  static const settingsKeptFor = Duration(days: 30);
  static const menuKeptFor = Duration(days: 7);

  static Future<CustomerDependencies> create({
    KeyValueStore? store,
    MenuRepository? menuRepository,
    OrderRepository? orderRepository,
    BillingRepository? billingRepository,
    SettingsRepository? settingsRepository,
    BillingBackend? billingBackend,
    CustomerConfig config = const CustomerConfig(),
    Duration menuLatency = const Duration(milliseconds: 450),
    Duration orderLatency = const Duration(milliseconds: 900),
    bool? seedDemoData,
    DateTime Function()? clock,
    NetworkAccessChecker? networkAccessChecker,
    LegalRepository? legalRepository,
    GuestLocationChecker? locationChecker,
    LocationProvider locationProvider = const GeolocatorLocationProvider(),
    Stream<bool>? connectivity,
    Duration? accessPollEvery = const Duration(seconds: 30),
  }) async {
    final storage = store ?? await DineQrServices.openStorage();
    final api = config.demoMode ? null : config.api;
    final backend = api == null ? null : DineQrBackend.guest(api, storage);
    // With a server, the last settings and menu it sent are kept on the
    // device, so the next start shows them at once (see [prepare]). They
    // belong to that server only.
    SnapshotCache? kept(String key, Duration maxAge) => api == null
        ? null
        : SnapshotCache(
            storage,
            key,
            // One server, however its address was written.
            scope: api.baseUrl.toString().replaceFirst(RegExp(r'/+$'), ''),
            maxAge: maxAge,
            clock: clock,
          );
    // Nothing here waits on the server, so the splash shows at once. The
    // splash waits only for [prepare]; the rest loads in the background.
    final services = await DineQrServices.create(
      store: storage,
      config: config.app,
      menuRepository: menuRepository ?? backend?.menu,
      orderRepository: orderRepository ?? backend?.orders,
      billingRepository: billingRepository ?? backend?.billing,
      settingsRepository: settingsRepository ?? backend?.settings,
      billingBackend: billingBackend ?? backend?.billingBackend,
      menuLatency: menuLatency,
      orderLatency: orderLatency,
      seedDemoData: seedDemoData,
      clock: clock,
      settingsCache: kept(StorageKeys.settingsCache, settingsKeptFor),
      menuCache: kept(StorageKeys.menuCache, menuKeptFor),
    );
    final settings = services.settings;
    final catalog = services.catalog;
    // The restaurant as it was on the last visit, until the server answers.
    settings.restoreCached();
    // One stream of connection changes, shared by everything that listens.
    final connection =
        (connectivity ?? (backend == null ? null : _connectionStates()))
            ?.asBroadcastStream();

    final cart = CartController(
      storage,
      pricingSource: () => settings.pricing,
      offerLookup: (code) => settings.settings.offerByCode(code),
      promotionSource: () => catalog.promotions,
      clock: clock,
    );
    settings.addListener(cart.pricingChanged);

    // Restore the saved cart once the menu is available, and keep it in
    // step with menu changes (new prices, sold-out or removed dishes).
    catalog.addListener(() {
      if (catalog.state != LoadState.ready) return;
      cart
        ..hydrate(catalog.allItems)
        ..syncWithMenu(catalog.allItems);
    });
    services.startMenu();

    // The restaurant's Terms & Conditions and Privacy Policy, from the
    // server (none in the offline demo, which has no server to record an
    // acceptance).
    final legal = LegalController(
      legalRepository ?? backend?.legal ?? const UnavailableLegalRepository(),
    );

    // Live updates: staff status changes, menu, settings and table changes
    // reach the guest without a restart; data is re-read from the API.
    LiveUpdates? live;
    final guest = backend?.guestSession;
    if (backend != null) {
      // Orders belong to a guest session; without one the server can only
      // refuse them, so polling skips them.
      Future<void> Function() inSession(Future<void> Function() load) =>
          () => guest!.isActive ? load() : Future<void>.value();
      live = LiveUpdates(
        backend.realtime,
        handlers: {
          'orders': inSession(services.orders.load),
          'menu': services.catalog.refresh,
          // Also sent when staff publish or withdraw a document version.
          'settings': () =>
              Future.wait([services.settings.load(), legal.documentsChanged()]),
          'tables': services.settings.load,
        },
      );
      if (guest!.isActive) {
        // A session from an earlier start: its own orders.
        unawaited(backend.realtime.start());
        unawaited(_loadGuestRecords(services));
      }
    }

    // The table whose session is being started (see the access wiring).
    int? starting;
    final session = SessionController(
      storage,
      clock: clock,
      // With the API, a table session is a server guest session: the
      // server checks the table (or that takeaway is open, or that the
      // guest is on the restaurant's Wi-Fi) and scopes the guest's orders
      // and bills.
      hasServerSession: guest == null ? null : () => guest.isActive,
      onStart: backend == null
          ? null
          : (table, cardKey) async {
              await guest!.start(
                TableQrParser.payloadFor(table, cardKey: cardKey),
              );
              starting = table;
              unawaited(backend.realtime.start());
              await _loadGuestRecords(services);
            },
    );

    // The dine-in Wi-Fi restriction. The server refuses orders from any
    // network but the restaurant's; this keeps the app locked (with
    // the reason) while it does, and checks again on resume, on a network
    // change and while ordering.
    final access = DineInAccessController(
      checker: networkAccessChecker ?? backend?.networkAccess,
      wifi: () => settings.settings.wifi,
      table: () => session.tableNumber,
      connectivity: connection,
      pollEvery: accessPollEvery,
    );
    // The GPS ordering area: a separate check and lock. The server measures
    // the position sent with each order; this asks the device for it (and
    // for permission) when the area covers the session, on resume, and
    // before checkout.
    final locationAccess = LocationAccessController(
      checker: locationChecker ?? backend?.location,
      provider: locationProvider,
      area: () => settings.settings.location,
      table: () => session.tableNumber,
    );
    backend?.api.onServerError = (error) {
      if (error.code == DineInWifi.blockedCode) access.reportBlocked();
      if (DineInLocation.codes.contains(error.code)) {
        locationAccess.reportRefused(error.code, error.message);
      }
    };
    settings.addListener(access.contextChanged);
    settings.addListener(locationAccess.contextChanged);
    session.addListener(locationAccess.contextChanged);
    // Acceptances belong to a guest session: another table (or none) has
    // its own.
    var legalTable = session.tableNumber;
    session.addListener(() {
      if (session.tableNumber != legalTable) {
        legalTable = session.tableNumber;
        legal.sessionChanged();
      }
    });
    session.addListener(() {
      // A session the server just issued was verified by it.
      if (starting != null && starting == session.tableNumber) {
        starting = null;
        access.sessionStarted();
      } else {
        access.contextChanged();
      }
    });

    final dependencies = CustomerDependencies._(
      config: config,
      services: services,
      session: session,
      access: access,
      locationAccess: locationAccess,
      legal: legal,
      cart: cart,
      shell: ShellController(),
      backend: backend,
      liveUpdates: live,
      sync: backend == null
          ? null
          : ServerSync(
              settings: settings,
              catalog: catalog,
              connectivity: connection,
            ),
    );
    // Started now, so it is under way while the splash plays.
    dependencies.prepare().ignore();
    return dependencies;
  }

  /// The guest session's orders. A failure leaves the list as it is (screens
  /// show their empty states, and live updates load it again).
  /// Whether the phone has any connection, each time it changes (Wi-Fi,
  /// mobile data or none; in a browser, online or offline). Only a prompt to
  /// ask the server again: it never decides access itself.
  static Stream<bool> _connectionStates() => Connectivity()
      .onConnectivityChanged
      .map((results) => results.any((r) => r != ConnectivityResult.none));

  static Future<void> _loadGuestRecords(DineQrServices services) async {
    try {
      await services.orders.load();
    } on Object catch (error) {
      debugPrint('Loading the guest\'s orders failed: $error');
    }
  }

  Future<void>? _prepared;

  /// What the splash waits for before it moves on. Normally nothing: the
  /// settings and menu are brought up to date in the background ([sync])
  /// while the app shows the copies kept from the last visit.
  ///
  /// It waits for the server only when there is no kept copy and a recent
  /// table (or takeaway) session could resume, since the restaurant's
  /// tables decide whether it can. A first visit goes straight to the
  /// scanner, which waits for them only when a code is scanned
  /// ([ensureSettings]). Local (demo) data is already loaded.
  ///
  /// Throws [ApiException] when it waited and the server cannot be reached;
  /// calling it again retries.
  Future<void> prepare() => _prepared ??= () async {
    final sync = this.sync;
    if (sync == null) return;
    sync.start();
    if (settings.hasSettings || session.resumableTable == null) return;
    try {
      await sync.ensureSettings();
    } on Object {
      _prepared = null;
      rethrow;
    }
  }();

  /// The restaurant's settings and tables, from the server unless a copy
  /// is already shown. Throws [ApiException] when the server cannot be
  /// reached.
  Future<void> ensureSettings() async {
    final sync = this.sync;
    if (sync == null || settings.hasSettings) return;
    await sync.ensureSettings();
  }

  final CustomerConfig config;
  final DineQrServices services;
  final SessionController session;

  /// Whether dine-in ordering is open (the restaurant Wi-Fi restriction).
  final DineInAccessController access;

  /// Whether the guest is within the GPS ordering area (independent of
  /// [access]).
  final LocationAccessController locationAccess;

  /// The Terms & Conditions and Privacy Policy, and what this guest
  /// session has accepted.
  final LegalController legal;

  /// The app's navigator, for the dine-in lock (which sits above it).
  final navigatorKey = GlobalKey<NavigatorState>();
  final CartController cart;
  final ShellController shell;

  /// The API connection (null in the offline demo).
  final DineQrBackend? backend;
  final LiveUpdates? liveUpdates;

  /// Keeps the settings and menu current from the server (null in the
  /// offline demo).
  final ServerSync? sync;

  SettingsController get settings => services.settings;
  CatalogController get catalog => services.catalog;
  OrderController get orders => services.orders;
  BillingController get billing => services.billing;

  late final DemoData demoData = DemoData._(this);
}

/// Resets the guest demo (only meaningful in demo mode).
class DemoData {
  DemoData._(this._deps);

  final CustomerDependencies _deps;

  bool get isAvailable => _deps.config.demoMode;

  /// Cart, favourites, orders and bills.
  Future<void> resetGuestData() async {
    if (!isAvailable) {
      throw StateError('Resetting data is only available in demo mode.');
    }
    _deps.cart.clear();
    await _deps.catalog.clearFavorites();
    await _deps.services.resetDemoRecords();
  }
}
