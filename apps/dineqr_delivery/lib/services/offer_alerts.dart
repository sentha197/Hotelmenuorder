import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Phone notifications for what needs the partner now: a new offer, or a
/// change to their delivery. Shown while the app is open in the background
/// (the GPS foreground service keeps it running while online); there is no
/// push service, so a partner who closed the app sees offers when they open
/// it again.
abstract interface class OfferAlerts {
  Future<void> init();

  Future<void> offer(PartnerDelivery offer);

  Future<void> update(String orderId, String title, String body);

  Future<void> clear(String orderId);
}

/// For tests and platforms without notifications.
class SilentOfferAlerts implements OfferAlerts {
  const SilentOfferAlerts();

  @override
  Future<void> init() async {}

  @override
  Future<void> offer(PartnerDelivery offer) async {}

  @override
  Future<void> update(String orderId, String title, String body) async {}

  @override
  Future<void> clear(String orderId) async {}
}

class LocalOfferAlerts implements OfferAlerts {
  LocalOfferAlerts([FlutterLocalNotificationsPlugin? plugin])
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _ready = false;

  static const _offers = AndroidNotificationDetails(
    'delivery_offers',
    'Delivery offers',
    channelDescription: 'New orders to deliver',
    importance: Importance.max,
    priority: Priority.high,
    category: AndroidNotificationCategory.call,
    visibility: NotificationVisibility.public,
    ticker: 'New delivery offer',
  );

  static const _updates = AndroidNotificationDetails(
    'delivery_updates',
    'Delivery updates',
    channelDescription: 'Changes to the order you are delivering',
    importance: Importance.high,
    priority: Priority.high,
  );

  /// One notification per order, replaced as it changes.
  static int _id(String orderId) => orderId.hashCode & 0x7fffffff;

  @override
  Future<void> init() async {
    if (_ready || kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      );
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      _ready = true;
    } on Object catch (error) {
      if (kDebugMode) debugPrint('Notifications unavailable: $error');
    }
  }

  @override
  Future<void> offer(PartnerDelivery offer) async {
    if (!_ready) return;
    final pay = offer.earning > 0
        ? ' · earn ${CurrencyFormatter.format(Money(offer.earning))}'
        : '';
    await _show(
      offer.orderId,
      'New delivery: ${formatDistance(offer.distanceMeters)}$pay',
      'Pick up at ${offer.pickup.name}. Open the app to accept.',
      _offers,
    );
  }

  @override
  Future<void> update(String orderId, String title, String body) async {
    if (!_ready) return;
    await _show(orderId, title, body, _updates);
  }

  Future<void> _show(
    String orderId,
    String title,
    String body,
    AndroidNotificationDetails details,
  ) async {
    try {
      await _plugin.show(
        id: _id(orderId),
        title: title,
        body: body,
        notificationDetails: NotificationDetails(android: details),
        payload: orderId,
      );
    } on Object catch (error) {
      if (kDebugMode) debugPrint('Notification failed: $error');
    }
  }

  @override
  Future<void> clear(String orderId) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(id: _id(orderId));
    } on Object {
      // Already gone.
    }
  }
}
