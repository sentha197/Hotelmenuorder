import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';

import '../state/admin_session_controller.dart';
import '../state/delivery_board_controller.dart';
import '../state/inventory_controller.dart';
import '../state/legal_admin_controller.dart';
import '../state/receipt_paper_controller.dart';
import '../state/service_section_controller.dart';
import '../state/staff_controller.dart';

/// Creates and wires the admin app's state: the staff session (which is the
/// [AccessGuard] for every privileged action), staff accounts, inventory and
/// the shared business services.
class AdminDependencies {
  AdminDependencies._({
    required this.config,
    required this.services,
    required this.admin,
    required this.staff,
    required this.inventory,
    required this.networkSettings,
    required this.geofence,
    required this.locationProvider,
    required this.legal,
    required this.sections,
    required this.receiptPaper,
    required this.audit,
    required this.printer,
    this.backend,
    this.liveUpdates,
    this.deliveries,
  });

  /// Which mode the build runs in:
  /// - `--dart-define=DINEQR_API_URL=<url>`: the DineQR API at that address;
  /// - `--dart-define=DINEQR_MODE=demo`: the explicit offline demo;
  /// - neither: the local development API in a debug build, the deployed
  ///   API ([ApiConfig.productionUrl]) in a profile or release build.
  static const _mode = String.fromEnvironment('DINEQR_MODE');

  static bool get demoRequested => _mode == 'demo';

  static ApiConfig? get apiFromEnvironment => ApiConfig.fromEnvironment();

  static Future<AdminDependencies> create({
    KeyValueStore? store,
    MenuRepository? menuRepository,
    OrderRepository? orderRepository,
    BillingRepository? billingRepository,
    SettingsRepository? settingsRepository,
    StaffRepository? staffRepository,
    InventoryRepository? inventoryRepository,
    NetworkAccessSettingsRepository? networkSettingsRepository,
    GeofenceSettingsRepository? geofenceRepository,
    LocationProvider locationProvider = const GeolocatorLocationProvider(),
    LegalAdminRepository? legalRepository,
    BillingBackend? billingBackend,
    AuthService? authService,
    ThermalPrinter printer = const UnavailableThermalPrinter(),
    AppConfig config = const AppConfig(),
    ApiConfig? api,
    TokenStorage? tokens,
    Duration menuLatency = const Duration(milliseconds: 450),
    Duration orderLatency = const Duration(milliseconds: 900),
    bool? seedDemoData,
    DateTime Function()? clock,
  }) async {
    final storage = store ?? await DineQrServices.openStorage();
    final now = (clock ?? DateTime.now)();
    final demo = config.demoMode;
    // With the API, staff stay signed in (up to the 8-hour session) through
    // a refresh token kept in secure storage.
    final backend = demo || api == null
        ? null
        : DineQrBackend.staff(api, tokens ?? MemoryTokenStorage());
    backend?.auth?.keepSignedIn = true;

    final staffRepo =
        staffRepository ??
        backend?.staff ??
        LocalStaffRepository(
          storage,
          // Demo accounts exist only in demo mode, on a fresh install.
          seed: () => demo ? DemoCredentials.seedAccounts(now) : [],
        );
    final audit = AuditLog(staffRepo, clock: clock);
    final admin = AdminSessionController(
      authService ??
          backend?.auth ??
          (demo
              ? DemoAuthService(staffRepo, storage, clock: clock)
              : const UnavailableAuthService()),
      audit,
      clock: clock,
    );

    // With the API nothing here waits on the server, so the splash shows at
    // once; the saved session is restored behind it (AdminGate), and staff
    // data loads after sign-in.
    final services = await DineQrServices.create(
      store: storage,
      config: config,
      guard: admin,
      audit: audit,
      menuRepository: menuRepository ?? backend?.menu,
      orderRepository: orderRepository ?? backend?.orders,
      billingRepository: billingRepository ?? backend?.billing,
      settingsRepository: settingsRepository ?? backend?.settings,
      billingBackend: billingBackend ?? backend?.billingBackend,
      menuLatency: menuLatency,
      orderLatency: orderLatency,
      seedDemoData: seedDemoData,
      clock: clock,
    );

    final staff = StaffController(
      staffRepo,
      admin,
      audit,
      onAccountChanged: admin.refreshActor,
      clock: clock,
    );

    final inventory = InventoryController(
      inventoryRepository ??
          backend?.inventory ??
          LocalInventoryRepository(
            storage,
            seed: () => demo ? DemoSeed.inventory(now) : [],
          ),
      admin,
      audit,
      services.catalog,
      autoUnavailable: () =>
          services.settings.settings.autoUnavailableWhenOutOfStock,
      clock: clock,
    );

    // The dine-in Wi-Fi restriction: only the server sees which network a
    // guest is on, so the offline demo has none.
    final networkSettings = NetworkAccessSettingsController(
      networkSettingsRepository ??
          backend?.networkSettings ??
          const UnavailableNetworkAccessSettingsRepository(),
      admin,
    );

    // The GPS ordering area (independent of the Wi-Fi restriction above):
    // only the server can enforce it, so the offline demo has none.
    final geofence = GeofenceSettingsController(
      geofenceRepository ??
          backend?.geofenceSettings ??
          const UnavailableGeofenceSettingsRepository(),
      admin,
    );

    // Terms & Conditions and Privacy Policy versions and acceptances (the
    // server records them, so the offline demo has none).
    final legal = LegalAdminController(
      legalRepository ??
          backend?.legalAdmin ??
          const UnavailableLegalRepository(),
      admin,
    );

    LiveUpdates? live;
    // The delivery board (server only); its live connection runs while a
    // staff member who may see deliveries is signed in.
    final deliveries = backend?.deliveryAdmin == null
        ? null
        : DeliveryBoardController(
            api: backend!.deliveryAdmin!,
            realtime: backend.deliveryRealtime,
            can: admin.can,
          );
    if (backend == null) {
      await admin.restore();
      await staff.load();
      await inventory.load();
      services.startMenu();
    } else {
      // Everything is re-read whenever a staff member signs in (the server
      // decides what their role may see), side by side, and kept current
      // while signed in.
      Future<void> reloadAll() async {
        Future<void> quietly(Future<void> Function() load) async {
          try {
            await load();
          } on Object catch (error) {
            // Screens show their own error or empty states; nothing invented.
            debugPrint('Loading after sign-in failed: $error');
          }
        }

        await Future.wait([
          for (final load in <Future<void> Function()>[
            services.settings.load,
            () => services.catalog.load(force: true),
            services.orders.load,
            services.billing.load,
            staff.load,
            inventory.load,
            networkSettings.load,
            geofence.load,
            legal.load,
          ])
            quietly(load),
        ]);
      }

      String? signedIn;
      admin.addListener(() {
        final id = admin.actor?.id;
        if (id == signedIn) return;
        signedIn = id;
        if (id == null) {
          unawaited(backend.realtime.stop());
          unawaited(backend.deliveryRealtime.stop());
          deliveries?.clear();
        } else {
          unawaited(reloadAll());
          unawaited(backend.realtime.start());
          if (admin.can(Permission.viewDeliveries)) {
            unawaited(backend.deliveryRealtime.start());
          }
        }
      });
      // Staff data needs a session; polling waits for one.
      Future<void> Function() signedInOnly(Future<void> Function() load) =>
          () => admin.isSignedIn ? load() : Future<void>.value();
      live = LiveUpdates(
        backend.realtime,
        handlers: {
          'orders': signedInOnly(services.orders.load),
          'bills': signedInOnly(services.billing.load),
          'menu': signedInOnly(services.catalog.refresh),
          'settings': signedInOnly(
            () => Future.wait([
              services.settings.load(),
              networkSettings.load(),
              geofence.load(),
              legal.load(),
            ]),
          ),
          'tables': signedInOnly(services.settings.load),
          'inventory': signedInOnly(inventory.load),
          'staff': signedInOnly(staff.load),
        },
        // An order or bill event names its record: only that one is re-read
        // (not every order or bill of the last 90 days). Anything unusable
        // falls back to the full re-read above.
        patchers: {
          'orders': (data) async {
            final id = data['orderId'];
            final orders = backend.orders;
            if (!admin.isSignedIn || id is! String) return false;
            if (orders is! HttpOrderRepository) return false;
            services.orders.acceptFromServer(await orders.fetchOrder(id));
            return true;
          },
          'bills': (data) async {
            final orderId = data['orderId'];
            if (!admin.isSignedIn || orderId is! String) return false;
            services.billing.acceptFromServer(
              await backend.billingBackend.billForOrder(orderId),
            );
            return true;
          },
        },
      );
      // Starts an idle server while the splash plays. It stores nothing: the
      // staff view of the settings is loaded after sign-in, and a late public
      // answer must never replace it.
      unawaited(backend.warmUp());
    }

    return AdminDependencies._(
      config: config,
      services: services,
      admin: admin,
      staff: staff,
      inventory: inventory,
      networkSettings: networkSettings,
      geofence: geofence,
      locationProvider: locationProvider,
      legal: legal,
      sections: ServiceSectionController(storage),
      receiptPaper: ReceiptPaperController(storage),
      audit: audit,
      printer: printer,
      backend: backend,
      liveUpdates: live,
      deliveries: deliveries,
    );
  }

  /// The API connection (null in the offline demo).
  final DineQrBackend? backend;
  final LiveUpdates? liveUpdates;

  /// Deliveries, partners and live tracking (null in the offline demo).
  final DeliveryBoardController? deliveries;

  final AppConfig config;
  final DineQrServices services;
  final AdminSessionController admin;
  final StaffController staff;
  final InventoryController inventory;

  /// The dine-in Wi-Fi restriction (owner; needs the server).
  final NetworkAccessSettingsController networkSettings;

  /// The GPS ordering area (owner; needs the server).
  final GeofenceSettingsController geofence;

  /// This device's location, for "use this device's location".
  final LocationProvider locationProvider;

  /// Terms & Conditions and Privacy Policy (needs the server).
  final LegalAdminController legal;
  final ServiceSectionController sections;

  /// The thermal roll width receipts print on (58 or 80 mm).
  final ReceiptPaperController receiptPaper;
  final AuditLog audit;
  final ThermalPrinter printer;

  SettingsController get settings => services.settings;
  CatalogController get catalog => services.catalog;
  OrderController get orders => services.orders;
  BillingController get billing => services.billing;

  late final DemoData demoData = DemoData._(this);
}

/// Resets the admin demo (only meaningful in demo mode).
class DemoData {
  DemoData._(this._deps);

  final AdminDependencies _deps;

  bool get isAvailable => _deps.config.demoMode;

  /// Owner reset: menu, settings, tables, staff, stock, orders and bills.
  Future<void> resetEverything() async {
    if (!isAvailable) {
      throw StateError('Resetting data is only available in demo mode.');
    }
    _deps.admin.require(Permission.manageSettings);
    await _deps.services.resetDemoRecords();
    await _deps.catalog.clearFavorites();
    await _deps.catalog.resetMenu();
    await _deps.settings.reset();
    await _deps.inventory.resetDemo();
    await _deps.staff.resetDemo();
    await _deps.admin.signOut(reason: 'Demo data was reset. Sign in again.');
  }
}
