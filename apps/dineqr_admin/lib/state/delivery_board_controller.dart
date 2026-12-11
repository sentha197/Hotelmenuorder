import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';

/// The staff delivery board: active deliveries, partners with their live
/// positions, delivery settings and history. Kept current by the delivery
/// hub (`deliveries`, `partnerLocation`, `partners`, `issue` events) and,
/// while that connection is down, by re-reading every [pollEvery].
class DeliveryBoardController extends ChangeNotifier {
  DeliveryBoardController({
    required this._api,
    required this._realtime,
    required this._can,
    this.pollEvery = const Duration(seconds: 30),
  });

  final DeliveryAdminApi _api;
  final DeliveryRealtime _realtime;

  /// Whether the signed-in staff member has a permission.
  final bool Function(Permission permission) _can;
  final Duration pollEvery;

  List<StaffDelivery> _active = const [];
  List<StaffPartner> _partners = const [];
  List<StaffDelivery> _history = const [];
  DeliverySettings? _settings;
  Object? _error;
  bool _loading = false;
  int _openIssues = 0;
  int _watchers = 0;
  StreamSubscription<DeliveryEvent>? _events;
  Timer? _poll;
  Timer? _debounce;
  bool _disposed = false;

  final _issues = StreamController<String>.broadcast();

  List<StaffDelivery> get active => _active;
  List<StaffPartner> get partners => _partners;
  List<StaffDelivery> get history => _history;
  DeliverySettings? get settings => _settings;
  Object? get error => _error;
  bool get isLoading => _loading;
  bool get isLive => _realtime.isConnected;

  /// Issues customers reported since the board was opened.
  int get openIssues => _openIssues;

  /// `Order OD123: what went wrong`, as customers report them.
  Stream<String> get issues => _issues.stream;

  bool get canView => _can(Permission.viewDeliveries);
  bool get canManage => _can(Permission.manageDeliveries);

  /// Deliveries still waiting for someone to take them.
  List<StaffDelivery> get unassigned =>
      _active.where((d) => d.status.needsPartner).toList();

  List<StaffPartner> get onlinePartners =>
      _partners.where((p) => p.partner.online).toList();

  /// Partners who can take [delivery] now: verified, active and online,
  /// free first, nearest to the restaurant first.
  List<StaffPartner> candidatesFor(StaffDelivery delivery) {
    final pickup = _settings?.pickup;
    final list = _partners
        .where(
          (p) => p.partner.verified && p.partner.active && p.partner.online,
        )
        .toList();
    double distance(StaffPartner p) {
      final at = p.location?.point;
      return at == null || pickup == null
          ? double.infinity
          : at.distanceTo(pickup);
    }

    list.sort((a, b) {
      if (a.isBusy != b.isBusy) return a.isBusy ? 1 : -1;
      return distance(a).compareTo(distance(b));
    });
    return list;
  }

  /// A screen showing the board started watching: live updates run while
  /// at least one does.
  Future<void> watch() async {
    _watchers++;
    if (_watchers > 1) return;
    _events = _realtime.events.listen(_onEvent);
    unawaited(_realtime.start());
    _poll = Timer.periodic(pollEvery, (_) {
      if (!_realtime.isConnected) unawaited(refresh());
    });
    await refresh(withSettings: true);
  }

  void unwatch() {
    if (_watchers == 0) return;
    _watchers--;
    if (_watchers > 0) return;
    _poll?.cancel();
    _poll = null;
    unawaited(_events?.cancel());
    _events = null;
  }

  Future<void> refresh({bool withSettings = false}) async {
    if (!canView) return;
    _loading = true;
    _notify();
    try {
      final results = await Future.wait([
        _api.active(),
        _api.partners(),
        if (withSettings || _settings == null) _api.settings(),
      ]);
      _active = results[0] as List<StaffDelivery>;
      _partners = results[1] as List<StaffPartner>;
      if (results.length > 2) _settings = results[2] as DeliverySettings;
      _error = null;
    } on Object catch (error) {
      _error = error;
    } finally {
      _loading = false;
      _notify();
    }
  }

  Future<void> loadHistory({DateTime? from, DateTime? to}) async {
    _history = await _api.history(from: from, to: to);
    _notify();
  }

  void _onEvent(DeliveryEvent event) {
    switch (event.name) {
      case 'connected':
        unawaited(refresh());
      case 'deliveries':
        _scheduleRefresh();
      case 'partners':
        _scheduleRefresh();
      case 'partnerLocation':
        final id = event.data['partnerId'] as String?;
        final location = event.location;
        if (id == null || location == null) return;
        _partners = [
          for (final p in _partners)
            p.partner.id == id ? p.withLocation(location) : p,
        ];
        _notify();
      case 'issue':
        _openIssues++;
        final body = event.message?.body ?? 'A customer reported a problem.';
        _issues.add('Order ${event.orderId ?? ''}: $body');
        _scheduleRefresh();
    }
  }

  /// Bursts of events (an offer, its acceptance, the order moving on) are
  /// read once.
  void _scheduleRefresh() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), refresh);
  }

  void clearIssues() {
    _openIssues = 0;
    _notify();
  }

  Future<StaffDelivery> delivery(String orderId) => _api.delivery(orderId);

  Future<List<LiveLocation>> trail(String orderId) => _api.trail(orderId);

  Future<List<DeliveryMessage>> messages(String orderId) =>
      _api.messages(orderId);

  Future<StaffDelivery> assign(String orderId, String partnerId) =>
      _apply(_api.assign(orderId, partnerId));

  Future<StaffDelivery> autoAssign(String orderId) =>
      _apply(_api.autoAssign(orderId));

  Future<StaffDelivery> unassign(String orderId) =>
      _apply(_api.unassign(orderId));

  Future<StaffDelivery> _apply(Future<StaffDelivery> call) async {
    final updated = await call;
    _active = [
      for (final d in _active) d.orderId == updated.orderId ? updated : d,
    ];
    _notify();
    unawaited(refresh());
    return updated;
  }

  Future<void> saveSettings(DeliverySettings value) async {
    _settings = await _api.saveSettings(value);
    _notify();
  }

  Future<DeliveryPartner> createPartner({
    required String name,
    required String phone,
    required VehicleType vehicleType,
    String vehicleNumber = '',
  }) async {
    final partner = await _api.createPartner(
      name: name,
      phone: phone,
      vehicleType: vehicleType,
      vehicleNumber: vehicleNumber,
    );
    await refresh();
    return partner;
  }

  Future<DeliveryPartner> updatePartner(
    String id, {
    String? name,
    VehicleType? vehicleType,
    String? vehicleNumber,
    bool? verified,
    bool? active,
  }) async {
    final partner = await _api.updatePartner(
      id,
      name: name,
      vehicleType: vehicleType,
      vehicleNumber: vehicleNumber,
      verified: verified,
      active: active,
    );
    await refresh();
    return partner;
  }

  /// Forgets everything (sign-out).
  void clear() {
    _active = const [];
    _partners = const [];
    _history = const [];
    _settings = null;
    _openIssues = 0;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _debounce?.cancel();
    unawaited(_events?.cancel());
    unawaited(_issues.close());
    super.dispose();
  }
}
