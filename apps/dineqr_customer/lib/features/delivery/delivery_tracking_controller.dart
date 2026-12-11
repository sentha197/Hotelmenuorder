import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';

/// One delivery's live tracking: read from the API, then kept current by
/// the delivery hub (partner positions, status changes, messages). While
/// the live connection is down it re-reads every [pollEvery], so the screen
/// never shows a position older than that without saying so.
class DeliveryTrackingController extends ChangeNotifier {
  DeliveryTrackingController({
    required this.orderId,
    required this._api,
    this._realtime,
    this.pollEvery = const Duration(seconds: 20),
  });

  final String orderId;
  final CustomerDeliveryApi _api;
  final DeliveryRealtime? _realtime;
  final Duration pollEvery;

  DeliveryTracking? _tracking;
  Object? _error;
  bool _loading = false;
  StreamSubscription<DeliveryEvent>? _events;
  Timer? _poll;
  bool _disposed = false;

  final _messages = StreamController<DeliveryMessage>.broadcast();
  final _statusChanges = StreamController<String>.broadcast();

  DeliveryTracking? get tracking => _tracking;

  /// Why the last read failed (shown when there is nothing to show yet).
  Object? get error => _error;

  bool get isLoading => _loading;

  bool get isLive => _realtime?.isConnected ?? false;

  /// Chat messages as they arrive.
  Stream<DeliveryMessage> get messages => _messages.stream;

  /// What to tell the customer when the delivery moves on (from the
  /// server's `message`, e.g. "Your delivery partner has arrived").
  Stream<String> get statusChanges => _statusChanges.stream;

  Future<void> start() async {
    final realtime = _realtime;
    if (realtime != null) {
      _events = realtime.events.listen(_onEvent);
      unawaited(realtime.trackOrder(orderId));
    }
    _poll = Timer.periodic(pollEvery, (_) {
      if (!isLive) unawaited(refresh());
    });
    await refresh();
  }

  Future<void> refresh() async {
    if (_loading) return;
    _loading = true;
    _notify();
    try {
      _tracking = await _api.tracking(orderId);
      _error = null;
    } on Object catch (error) {
      _error = error;
    } finally {
      _loading = false;
      _notify();
    }
  }

  void _onEvent(DeliveryEvent event) {
    if (event.name == 'connected') {
      unawaited(refresh());
      return;
    }
    if (event.orderId != orderId) return;
    switch (event.name) {
      case 'location':
        final location = event.location;
        final current = _tracking;
        if (location == null || current == null) return;
        _tracking = current.withLocation(location, event.route);
        _notify();
      case 'delivery':
        final previous = _tracking?.status.name;
        final status = event.data['status'] as String?;
        final message = event.data['message'];
        if (status != null && status != previous && message is Map) {
          final title = message['title'] as String?;
          if (title != null) _statusChanges.add(title);
        }
        unawaited(refresh());
      case 'message':
        final message = event.message;
        if (message != null) _messages.add(message);
    }
  }

  Future<DeliveryTracking> rate(int rating, String comment) async {
    final updated = await _api.confirmAndRate(
      orderId,
      rating: rating,
      comment: comment,
    );
    _tracking = updated;
    _notify();
    return updated;
  }

  Future<List<DeliveryMessage>> loadMessages() => _api.messages(orderId);

  Future<DeliveryMessage> sendMessage(String body) =>
      _api.sendMessage(orderId, body);

  Future<DeliveryMessage> reportIssue(String body) =>
      _api.reportIssue(orderId, body);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    unawaited(_events?.cancel());
    unawaited(_realtime?.stopTracking(orderId));
    unawaited(_messages.close());
    unawaited(_statusChanges.close());
    super.dispose();
  }
}
