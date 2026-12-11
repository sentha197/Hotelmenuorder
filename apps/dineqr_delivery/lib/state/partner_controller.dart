import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';

import '../services/offer_alerts.dart';
import 'location_tracker.dart';

enum PartnerPhase {
  /// Restoring the saved session.
  starting,
  signedOut,
  signedIn,

  /// A saved session exists but the server could not be reached.
  unreachable,
}

/// The partner app's state: who is signed in, whether they are online, the
/// offers waiting for them and the deliveries they hold. Everything comes
/// from the server; live events only say when to read it again, and a
/// slow poll covers a dropped connection.
class PartnerController extends ChangeNotifier {
  PartnerController({
    required this._session,
    required this._api,
    required this._realtime,
    required this.tracker,
    this._alerts = const SilentOfferAlerts(),
    this._pollEvery = const Duration(seconds: 30),
  });

  final PartnerSession _session;
  final PartnerDeliveryApi _api;
  final DeliveryRealtime _realtime;
  final LocationTracker tracker;
  final OfferAlerts _alerts;
  final Duration _pollEvery;

  PartnerPhase _phase = PartnerPhase.starting;
  DeliveryPartner? _partner;
  PartnerSummary? _summary;
  List<PartnerDelivery> _offers = const [];
  List<PartnerDelivery> _active = const [];
  final _busy = <String>{};
  final _tracked = <String>{};
  final _alerted = <String>{};
  final _dismissed = <String>{};
  bool _loading = false;
  bool _foreground = true;
  bool _togglingOnline = false;
  String? _loadError;
  StreamSubscription<DeliveryEvent>? _events;
  StreamSubscription<void>? _signedOut;
  Timer? _poll;
  Timer? _refreshSoon;
  bool _disposed = false;

  final _messages = StreamController<(String, DeliveryMessage)>.broadcast();
  final _notices = StreamController<String>.broadcast();

  PartnerPhase get phase => _phase;

  DeliveryPartner? get partner => _partner;

  PartnerSummary? get summary => _summary;

  /// Offers waiting for an answer, newest first.
  List<PartnerDelivery> get offers => _offers;

  /// Deliveries the partner accepted and has not finished.
  List<PartnerDelivery> get active => _active;

  bool get loading => _loading;

  /// Why the last refresh failed (shown until one succeeds).
  String? get loadError => _loadError;

  bool get online => _partner?.online ?? false;

  bool get verified => _partner?.verified ?? false;

  bool get togglingOnline => _togglingOnline;

  bool isBusy(String orderId) => _busy.contains(orderId);

  /// Chat messages on [orderId] (from anyone), as they arrive.
  Stream<DeliveryMessage> messagesFor(String orderId) =>
      _messages.stream.where((m) => m.$1 == orderId).map((m) => m.$2);

  /// Short notes for a snackbar ("Order #12 is ready for pickup").
  Stream<String> get notices => _notices.stream;

  PartnerDelivery? activeOrder(String orderId) =>
      _active.where((d) => d.orderId == orderId).firstOrNull;

  // ---------------------------------------------------------------- session

  /// Restores the saved session, if there is one.
  Future<void> start() async {
    _signedOut ??= _session.signedOut.listen((_) {
      unawaited(_endSession('Your session ended. Please sign in again.'));
    });
    _setPhase(PartnerPhase.starting);
    try {
      final auth = await _session.restore();
      if (auth == null) {
        _setPhase(PartnerPhase.signedOut);
      } else {
        await _enter(auth.partner);
      }
    } on ApiException {
      _setPhase(PartnerPhase.unreachable);
    }
  }

  Future<PartnerCodeSent> requestCode(String phone) =>
      _session.requestCode(phone);

  /// Signs in with the SMS code; a new number must [register] next.
  Future<PartnerLoginResult> verifyCode(String phone, String code) async {
    final result = await _session.verifyCode(phone, code);
    final auth = result.auth;
    if (auth != null) await _enter(auth.partner);
    return result;
  }

  Future<void> register({
    required String registrationToken,
    required String name,
    required VehicleType vehicleType,
    String vehicleNumber = '',
  }) async {
    final auth = await _session.register(
      registrationToken: registrationToken,
      name: name,
      vehicleType: vehicleType,
      vehicleNumber: vehicleNumber,
    );
    await _enter(auth.partner);
  }

  Future<void> signOut() async {
    if (online && _active.isEmpty) {
      try {
        await _api.setOnline(false);
      } on ApiException {
        // The server takes partners offline when their session ends anyway.
      }
    }
    await _session.signOut();
    await _endSession(null);
  }

  Future<void> _enter(DeliveryPartner partner) async {
    _partner = partner;
    _setPhase(PartnerPhase.signedIn);
    _events ??= _realtime.events.listen(_onEvent);
    unawaited(_realtime.start());
    _poll?.cancel();
    _poll = Timer.periodic(_pollEvery, (_) => unawaited(refresh()));
    await refresh();
  }

  Future<void> _endSession(String? notice) async {
    _poll?.cancel();
    _poll = null;
    _refreshSoon?.cancel();
    await tracker.want(false);
    for (final id in _tracked) {
      unawaited(_realtime.stopTracking(id));
    }
    _tracked.clear();
    await _realtime.stop();
    for (final id in {..._alerted, ..._active.map((d) => d.orderId)}) {
      unawaited(_alerts.clear(id));
    }
    _partner = null;
    _summary = null;
    _offers = const [];
    _active = const [];
    _alerted.clear();
    _dismissed.clear();
    _loadError = null;
    _setPhase(PartnerPhase.signedOut);
    if (notice != null && !_notices.isClosed) _notices.add(notice);
  }

  /// The app moved to or from the background: offers alert the phone only
  /// while the partner is not looking at the app.
  void setForeground(bool value) {
    _foreground = value;
    if (value) unawaited(refresh());
  }

  // ---------------------------------------------------------------- data

  Future<void> refresh() async {
    if (_phase != PartnerPhase.signedIn || _loading) return;
    _loading = true;
    _notify();
    try {
      final results = await Future.wait([
        _api.profile(),
        _api.summary(),
        _api.offers(),
        _api.active(),
      ]);
      if (_phase != PartnerPhase.signedIn) return;
      final previous = {for (final d in _active) d.orderId: d};
      _partner = results[0] as DeliveryPartner;
      _session.updatePartner(_partner!);
      _summary = results[1] as PartnerSummary;
      _offers = [
        for (final o in results[2] as List<PartnerDelivery>)
          if (!_dismissed.contains(o.orderId)) o,
      ];
      _active = results[3] as List<PartnerDelivery>;
      _loadError = null;
      _afterRefresh(previous);
    } on ApiException catch (error) {
      _loadError = error.isOffline
          ? 'No connection. Showing what was last loaded.'
          : error.message;
    } finally {
      _loading = false;
      _notify();
    }
  }

  void _afterRefresh(Map<String, PartnerDelivery> previous) {
    // New offers ring the phone when the app is in the background.
    for (final offer in _offers) {
      if (_alerted.add(offer.orderId) && !_foreground) {
        unawaited(_alerts.offer(offer));
      }
    }
    final offerIds = {for (final o in _offers) o.orderId};
    final activeIds = {for (final d in _active) d.orderId};
    for (final id in [..._alerted]) {
      if (!offerIds.contains(id)) {
        _alerted.remove(id);
        if (!activeIds.contains(id)) unawaited(_alerts.clear(id));
      }
    }
    // The kitchen finished an order the partner is waiting for.
    for (final delivery in _active) {
      final before = previous[delivery.orderId];
      if (before != null && !before.isReady && delivery.isReady) {
        final text = 'Order #${delivery.orderId} is ready for pickup.';
        if (!_notices.isClosed) _notices.add(text);
        if (!_foreground) {
          unawaited(_alerts.update(delivery.orderId, 'Order ready', text));
        }
      }
    }
    // Deliveries that ended elsewhere (cancelled, reassigned).
    for (final id in previous.keys) {
      if (!activeIds.contains(id)) unawaited(_alerts.clear(id));
    }
    // Chat and status for the deliveries in hand arrive live.
    for (final id in activeIds.difference(_tracked)) {
      _tracked.add(id);
      unawaited(_realtime.trackOrder(id));
    }
    for (final id in _tracked.difference(activeIds).toList()) {
      _tracked.remove(id);
      unawaited(_realtime.stopTracking(id));
    }
    unawaited(_syncTracking());
  }

  /// The GPS runs while the partner is online, or holds a delivery.
  Future<void> _syncTracking() {
    final delivering = _active.firstOrNull;
    final wanted =
        _phase == PartnerPhase.signedIn &&
        (delivering != null || (online && verified));
    if (delivering != null) {
      final heading = delivering.status.isPickedUp
          ? 'to the customer'
          : 'to ${delivering.pickup.name}';
      return tracker.want(
        true,
        title: 'Delivering order #${delivering.orderId}',
        text: 'Sharing your location $heading.',
      );
    }
    return tracker.want(
      wanted,
      title: 'You are online',
      text: 'Sharing your location while you wait for orders.',
    );
  }

  void _onEvent(DeliveryEvent event) {
    switch (event.name) {
      case 'offerWithdrawn':
        final id = event.orderId;
        if (id != null && _offers.any((o) => o.orderId == id)) {
          _offers = [
            for (final o in _offers)
              if (o.orderId != id) o,
          ];
          if (!_notices.isClosed) {
            _notices.add('The offer for order #$id was withdrawn.');
          }
          unawaited(_alerts.clear(id));
          _notify();
        }
        _refreshShortly();
      case 'message':
        final message = event.message;
        final orderId = event.orderId;
        if (message == null || orderId == null || _messages.isClosed) return;
        _messages.add((orderId, message));
        if (message.sender != 'partner' && !_foreground) {
          final from = message.senderName.isEmpty
              ? 'Message'
              : 'Message from ${message.senderName}';
          unawaited(_alerts.update(orderId, from, message.body));
        }
      case 'offer' ||
          'orderUpdated' ||
          'delivery' ||
          'deliveries' ||
          'connected':
        _refreshShortly();
    }
  }

  /// Several events often arrive together: one refresh for all of them.
  void _refreshShortly() {
    _refreshSoon?.cancel();
    _refreshSoon = Timer(
      const Duration(milliseconds: 300),
      () => unawaited(refresh()),
    );
  }

  // ---------------------------------------------------------------- actions

  /// Goes online or offline. Going online needs the GPS: returns why it
  /// could not, or null.
  Future<String?> setOnline(bool value) async {
    if (_togglingOnline) return null;
    _togglingOnline = true;
    _notify();
    try {
      if (value) {
        await tracker.want(
          true,
          title: 'You are online',
          text: 'Sharing your location while you wait for orders.',
        );
        final access = tracker.access;
        if (access != null && !access.isGranted) return access.problem;
      }
      _partner = await _api.setOnline(value);
      _session.updatePartner(_partner!);
      await _syncTracking();
      unawaited(refresh());
      return null;
    } on ApiException catch (error) {
      await _syncTracking();
      return error.message;
    } finally {
      _togglingOnline = false;
      _notify();
    }
  }

  /// An offer that ran out of time on the phone's clock: hidden until the
  /// server says otherwise.
  void expire(String orderId) {
    if (!_offers.any((o) => o.orderId == orderId)) return;
    _dismissed.add(orderId);
    _offers = [
      for (final o in _offers)
        if (o.orderId != orderId) o,
    ];
    unawaited(_alerts.clear(orderId));
    _notify();
  }

  Future<String?> accept(String orderId) => _act(orderId, () async {
    final delivery = await _api.accept(orderId);
    _offers = [
      for (final o in _offers)
        if (o.orderId != orderId) o,
    ];
    _replaceActive(delivery);
    unawaited(_alerts.clear(orderId));
  });

  Future<String?> reject(String orderId, {String? reason}) =>
      _act(orderId, () async {
        await _api.reject(orderId, reason: reason);
        _dismissed.add(orderId);
        _offers = [
          for (final o in _offers)
            if (o.orderId != orderId) o,
        ];
        unawaited(_alerts.clear(orderId));
      });

  Future<String?> arrivedAtRestaurant(String orderId) => _act(
    orderId,
    () async => _replaceActive(await _api.arrivedAtRestaurant(orderId)),
  );

  Future<String?> pickUp(String orderId) =>
      _act(orderId, () async => _replaceActive(await _api.pickUp(orderId)));

  Future<String?> arrivedAtCustomer(String orderId) => _act(
    orderId,
    () async => _replaceActive(await _api.arrivedAtCustomer(orderId)),
  );

  /// Hands the order over with the customer's code, recording the cash or
  /// UPI taken at the door when something was due.
  Future<String?> complete(
    String orderId, {
    required String code,
    String? method,
    int? amount,
  }) => _act(orderId, () async {
    final done = await _api.complete(
      orderId,
      code: code,
      method: method,
      amount: amount,
    );
    _replaceActive(done);
    unawaited(_alerts.clear(orderId));
  });

  Future<List<PartnerDelivery>> history({DateTime? from, DateTime? to}) =>
      _api.history(from: from, to: to);

  Future<List<DeliveryMessage>> loadMessages(String orderId) =>
      _api.messages(orderId);

  Future<DeliveryMessage> sendMessage(String orderId, String body) =>
      _api.sendMessage(orderId, body);

  Future<DeliveryPartner> updateProfile({
    required String name,
    required VehicleType vehicleType,
    String vehicleNumber = '',
  }) async {
    final partner = await _api.updateProfile(
      name: name,
      vehicleType: vehicleType,
      vehicleNumber: vehicleNumber,
    );
    _partner = partner;
    _session.updatePartner(partner);
    _notify();
    return partner;
  }

  void _replaceActive(PartnerDelivery delivery) {
    final others = [
      for (final d in _active)
        if (d.orderId != delivery.orderId) d,
    ];
    _active = delivery.isActive && !delivery.status.isFinished
        ? [delivery, ...others]
        : others;
  }

  /// Runs one action on an order. Returns the server's reason when it was
  /// refused (the order then shows the server's current state), or null.
  Future<String?> _act(String orderId, Future<void> Function() action) async {
    if (!_busy.add(orderId)) return null;
    _notify();
    try {
      await action();
      return null;
    } on ApiException catch (error) {
      return error.isOffline
          ? 'No connection. Check your internet and try again.'
          : error.message;
    } finally {
      _busy.remove(orderId);
      _notify();
      unawaited(refresh());
    }
  }

  void _setPhase(PartnerPhase value) {
    _phase = value;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _refreshSoon?.cancel();
    unawaited(_events?.cancel());
    unawaited(_signedOut?.cancel());
    unawaited(_messages.close());
    unawaited(_notices.close());
    super.dispose();
  }
}
