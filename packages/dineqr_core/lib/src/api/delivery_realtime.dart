import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:signalr_netcore/signalr_client.dart';

import '../models/delivery.dart';
import 'api_client.dart';

/// An event from the delivery hub.
///
/// - `delivery`: a delivery's status changed (customers of the order).
/// - `location`: the partner moved, with `location` and `route`.
/// - `message`: a chat message on the order.
/// - `deliveries`, `partnerLocation`, `partners`, `issue`: the staff board.
/// - `offer`, `offerWithdrawn`, `orderUpdated`: a partner's work.
/// - `connected`: after (re)connecting; re-read what is shown.
class DeliveryEvent {
  const DeliveryEvent(this.name, [this.data = const {}]);

  final String name;
  final Map<String, dynamic> data;

  String? get orderId => data['orderId'] as String?;

  /// The position in a `location` or `partnerLocation` event.
  LiveLocation? get location => data['location'] is Map
      ? LiveLocation.fromJson(
          Map<String, dynamic>.from(data['location'] as Map),
        )
      : null;

  /// The route in a `location` event (null when it did not change).
  DeliveryRoute? get route => data['route'] is Map
      ? DeliveryRoute.fromJson(Map<String, dynamic>.from(data['route'] as Map))
      : null;

  DeliveryMessage? get message => data['message'] is Map
      ? DeliveryMessage.fromJson(
          Map<String, dynamic>.from(data['message'] as Map),
        )
      : null;
}

/// The live delivery hub (`/hubs/delivery-tracking`), reconnecting on its
/// own. Customers and staff call [trackOrder] for the orders on screen (the
/// server checks they may see them, and joins them again after a
/// reconnect); partners send their position with [sendLocations].
///
/// Live events are a convenience: every screen also reads the REST API, and
/// re-reads it on `connected`, so nothing is lost while disconnected.
class DeliveryRealtime {
  DeliveryRealtime(this._config, {required this.token});

  static const eventNames = [
    'delivery',
    'location',
    'message',
    'deliveries',
    'partnerLocation',
    'partners',
    'issue',
    'offer',
    'offerWithdrawn',
    'orderUpdated',
  ];

  final ApiConfig _config;

  /// The guest, staff or partner access token.
  final Future<String?> Function() token;

  final _events = StreamController<DeliveryEvent>.broadcast();
  final _tracked = <String>{};
  HubConnection? _hub;
  Timer? _retry;
  bool _wanted = false;
  Future<void>? _starting;

  Stream<DeliveryEvent> get events => _events.stream;

  bool get isConnected => _hub?.state == HubConnectionState.Connected;

  /// Connects (again). Safe to call repeatedly.
  Future<void> start() => _starting ??= _start().whenComplete(() {
    _starting = null;
  });

  Future<void> _start() async {
    _wanted = true;
    _retry?.cancel();
    final old = _hub;
    _hub = null;
    await old?.stop().catchError((Object _) {});
    if ((await token()) == null) return;
    final hub = HubConnectionBuilder()
        .withUrl(
          _config.deliveryHubUrl.toString(),
          options: HttpConnectionOptions(
            accessTokenFactory: () async => await token() ?? '',
          ),
        )
        .withAutomaticReconnect(
          retryDelays: [0, 2000, 5000, 10000, 15000, 30000],
        )
        .build();
    hub.serverTimeoutInMilliseconds = 40000;
    hub.keepAliveIntervalInMilliseconds = 15000;
    for (final name in eventNames) {
      hub.on(name, (arguments) {
        final first = arguments == null || arguments.isEmpty
            ? null
            : arguments.first;
        _events.add(
          DeliveryEvent(
            name,
            first is Map ? Map<String, dynamic>.from(first) : const {},
          ),
        );
      });
    }
    hub.onreconnected(({connectionId}) => unawaited(_rejoin()));
    hub.onclose(({error}) => _scheduleRestart());
    _hub = hub;
    try {
      await hub.start();
      await _rejoin();
    } on Object catch (error) {
      if (kDebugMode) debugPrint('Live delivery updates unavailable: $error');
      _scheduleRestart();
    }
  }

  Future<void> _rejoin() async {
    for (final orderId in _tracked.toList()) {
      await _join(orderId);
    }
    _events.add(const DeliveryEvent('connected'));
  }

  Future<bool> _join(String orderId) async {
    final hub = _hub;
    if (hub == null || hub.state != HubConnectionState.Connected) return false;
    try {
      return await hub.invoke('TrackOrder', args: [orderId]) == true;
    } on Object catch (error) {
      if (kDebugMode) debugPrint('Tracking $orderId refused: $error');
      return false;
    }
  }

  /// Receives live updates for [orderId] (its `delivery`, `location` and
  /// `message` events). Returns whether the server allowed it; it is
  /// requested again after every reconnect either way.
  Future<bool> trackOrder(String orderId) async {
    _tracked.add(orderId);
    if (!isConnected) {
      unawaited(start());
      return false;
    }
    return _join(orderId);
  }

  Future<void> stopTracking(String orderId) async {
    _tracked.remove(orderId);
    final hub = _hub;
    if (hub == null || hub.state != HubConnectionState.Connected) return;
    try {
      await hub.invoke('StopTracking', args: [orderId]);
    } on Object {
      // Leaving a group is best effort; the connection ends anyway.
    }
  }

  /// Sends positions over the live connection. Returns null when it is not
  /// connected or the call failed: send them over REST instead.
  Future<LocationAck?> sendLocations(List<GpsReading> points) async {
    final hub = _hub;
    if (points.isEmpty ||
        hub == null ||
        hub.state != HubConnectionState.Connected) {
      return null;
    }
    try {
      final result = points.length == 1
          ? await hub.invoke('UpdateLocation', args: [points.first.toJson()])
          : await hub.invoke(
              'UpdateLocations',
              args: [
                {
                  'points': [for (final p in points) p.toJson()],
                },
              ],
            );
      return result is Map
          ? LocationAck.fromJson(Map<String, dynamic>.from(result))
          : null;
    } on Object catch (error) {
      if (kDebugMode) debugPrint('Live location send failed: $error');
      return null;
    }
  }

  void _scheduleRestart() {
    if (!_wanted) return;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 10), start);
  }

  Future<void> stop() async {
    _wanted = false;
    _retry?.cancel();
    final hub = _hub;
    _hub = null;
    await hub?.stop().catchError((Object _) {});
  }

  Future<void> dispose() async {
    await stop();
    _tracked.clear();
    await _events.close();
  }
}
