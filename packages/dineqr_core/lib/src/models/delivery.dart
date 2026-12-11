import 'dart:math' as math;

/// Delivery models, as the API sends them (`/api/v1/...` delivery
/// endpoints). Money is integer paise, times UTC, distances metres,
/// durations seconds, coordinates WGS84 degrees.

DateTime? _time(Object? value) =>
    value is String ? DateTime.parse(value).toLocal() : null;

double? _double(Object? value) => value is num ? value.toDouble() : null;

int _int(Object? value) => value is num ? value.toInt() : 0;

List<Map<String, dynamic>> _maps(Object? value) => [
  for (final item in value as List? ?? const [])
    Map<String, dynamic>.from(item as Map),
];

/// Where a delivery is (the kitchen's progress is the order's own status).
enum DeliveryStatus {
  pending('Waiting for a delivery partner'),
  offered('Finding a delivery partner'),
  assigned('Delivery partner assigned'),
  arrivedAtRestaurant('Delivery partner arrived at restaurant'),
  pickedUp('Picked up'),
  onTheWay('On the way'),
  arrivingSoon('Arriving soon'),
  arrivedAtCustomer('Delivery partner has arrived'),
  delivered('Delivered'),
  cancelled('Cancelled');

  const DeliveryStatus(this.label);

  final String label;

  static DeliveryStatus parse(String? value) => values.firstWhere(
    (s) => s.name == value,
    orElse: () => DeliveryStatus.pending,
  );

  /// The customer sees the partner on the map.
  bool get isTracked => switch (this) {
    assigned ||
    arrivedAtRestaurant ||
    pickedUp ||
    onTheWay ||
    arrivingSoon ||
    arrivedAtCustomer => true,
    _ => false,
  };

  bool get isPickedUp => switch (this) {
    pickedUp ||
    onTheWay ||
    arrivingSoon ||
    arrivedAtCustomer ||
    delivered => true,
    _ => false,
  };

  bool get needsPartner => this == pending || this == offered;

  bool get isFinished => this == delivered || this == cancelled;
}

enum VehicleType {
  bicycle('Bicycle'),
  motorbike('Motorbike'),
  scooter('Scooter'),
  car('Car'),
  onFoot('On foot');

  const VehicleType(this.label);

  final String label;

  static VehicleType parse(String? value) => values.firstWhere(
    (v) => v.name == value,
    orElse: () => VehicleType.motorbike,
  );

  /// Needs a registration number.
  bool get isMotorised => this == motorbike || this == scooter || this == car;
}

class LatLngPoint {
  const LatLngPoint(this.latitude, this.longitude);

  final double latitude;
  final double longitude;

  /// Great-circle distance in metres (haversine).
  double distanceTo(LatLngPoint other) {
    const earth = 6371008.8;
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(other.latitude - latitude);
    final dLng = rad(other.longitude - longitude);
    final a =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(latitude)) *
            math.cos(rad(other.latitude)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return 2 * earth * math.asin(math.min(1, math.sqrt(a)));
  }

  /// The compass bearing from here to [other], in degrees.
  double bearingTo(LatLngPoint other) {
    double rad(double d) => d * math.pi / 180;
    final y =
        math.sin(rad(other.longitude - longitude)) *
        math.cos(rad(other.latitude));
    final x =
        math.cos(rad(latitude)) * math.sin(rad(other.latitude)) -
        math.sin(rad(latitude)) *
            math.cos(rad(other.latitude)) *
            math.cos(rad(other.longitude - longitude));
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  /// The point a fraction [t] of the way to [other] (for smooth markers).
  LatLngPoint lerp(LatLngPoint other, double t) => LatLngPoint(
    latitude + (other.latitude - latitude) * t,
    longitude + (other.longitude - longitude) * t,
  );

  Map<String, dynamic> toJson() => {
    'latitude': latitude,
    'longitude': longitude,
  };

  @override
  bool operator ==(Object other) =>
      other is LatLngPoint &&
      other.latitude == latitude &&
      other.longitude == longitude;

  @override
  int get hashCode => Object.hash(latitude, longitude);

  @override
  String toString() => '($latitude, $longitude)';
}

/// Google's encoded polyline format.
abstract final class PolylineCodec {
  static List<LatLngPoint> decode(String encoded) {
    final points = <LatLngPoint>[];
    var index = 0, lat = 0, lng = 0;
    int next() {
      var result = 0, shift = 0, b = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20 && index < encoded.length);
      return (result & 1) != 0 ? ~(result >> 1) : result >> 1;
    }

    while (index < encoded.length) {
      lat += next();
      if (index >= encoded.length) break;
      lng += next();
      points.add(LatLngPoint(lat / 1e5, lng / 1e5));
    }
    return points;
  }
}

/// A partner's position.
class LiveLocation {
  const LiveLocation({
    required this.point,
    required this.recordedAt,
    this.accuracy,
    this.speed,
    this.heading,
    this.stale = false,
  });

  factory LiveLocation.fromJson(Map<String, dynamic> json) => LiveLocation(
    point: LatLngPoint(_double(json['latitude'])!, _double(json['longitude'])!),
    accuracy: _double(json['accuracy']),
    speed: _double(json['speed']),
    heading: _double(json['heading']),
    recordedAt: _time(json['recordedAt']) ?? DateTime.now(),
    stale: json['stale'] as bool? ?? false,
  );

  final LatLngPoint point;
  final double? accuracy;

  /// Metres per second.
  final double? speed;

  /// Degrees clockwise from north.
  final double? heading;
  final DateTime recordedAt;

  /// No new position for a while (signal lost).
  final bool stale;

  bool isStaleAt(DateTime now) =>
      stale || now.difference(recordedAt) > const Duration(minutes: 2);
}

/// The route still to travel. [points] is empty for an estimate (no road
/// route from the server): apps then draw a straight dashed line.
class DeliveryRoute {
  DeliveryRoute({
    required this.points,
    required this.distanceMeters,
    required this.etaSeconds,
    required this.source,
    required this.computedAt,
    required this.leg,
  });

  factory DeliveryRoute.fromJson(Map<String, dynamic> json) => DeliveryRoute(
    points: json['polyline'] is String
        ? PolylineCodec.decode(json['polyline'] as String)
        : const [],
    distanceMeters: _int(json['distanceMeters']),
    etaSeconds: _int(json['etaSeconds']),
    source: json['source'] as String? ?? 'estimate',
    computedAt: _time(json['computedAt']) ?? DateTime.now(),
    leg: json['leg'] as String? ?? 'toCustomer',
  );

  final List<LatLngPoint> points;
  final int distanceMeters;
  final int etaSeconds;

  /// `google` (road route) or `estimate`.
  final String source;
  final DateTime computedAt;

  /// `toRestaurant` (before pickup, through the restaurant) or `toCustomer`.
  final String leg;

  bool get isEstimate => source != 'google';

  int get etaMinutes => math.max(1, (etaSeconds / 60).ceil());
}

class TimelineStep {
  const TimelineStep({
    required this.key,
    required this.label,
    required this.state,
    this.at,
  });

  factory TimelineStep.fromJson(Map<String, dynamic> json) => TimelineStep(
    key: json['key'] as String,
    label: json['label'] as String,
    at: _time(json['at']),
    state: json['state'] as String? ?? 'upcoming',
  );

  final String key;
  final String label;
  final DateTime? at;

  /// `done`, `current`, `upcoming` or `cancelled`.
  final String state;

  bool get isDone => state == 'done';

  bool get isCurrent => state == 'current';
}

/// The partner as the customer sees them.
class CustomerPartner {
  const CustomerPartner({
    required this.name,
    required this.profileImage,
    required this.vehicleType,
    required this.vehicleNumber,
    required this.ratingCount,
    this.rating,
    this.phone,
  });

  factory CustomerPartner.fromJson(Map<String, dynamic> json) =>
      CustomerPartner(
        name: json['name'] as String? ?? '',
        profileImage: json['profileImage'] as String? ?? '',
        vehicleType: VehicleType.parse(json['vehicleType'] as String?),
        vehicleNumber: json['vehicleNumber'] as String? ?? '',
        rating: _double(json['rating']),
        ratingCount: _int(json['ratingCount']),
        phone: json['phone'] as String?,
      );

  final String name;
  final String profileImage;
  final VehicleType vehicleType;
  final String vehicleNumber;
  final double? rating;
  final int ratingCount;

  /// Only while the delivery is on its way.
  final String? phone;

  String get initials => _initials(name);
}

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
  return parts.take(2).map((p) => p[0].toUpperCase()).join();
}

class DeliveryPlace {
  const DeliveryPlace({
    required this.name,
    required this.point,
    required this.address,
    this.phone,
    this.landmark = '',
  });

  factory DeliveryPlace.fromJson(Map<String, dynamic> json) => DeliveryPlace(
    name: json['name'] as String? ?? '',
    point: LatLngPoint(
      _double(json['latitude']) ?? 0,
      _double(json['longitude']) ?? 0,
    ),
    address: json['address'] as String? ?? '',
    phone: json['phone'] as String?,
    landmark: json['landmark'] as String? ?? '',
  );

  final String name;
  final LatLngPoint point;
  final String address;
  final String? phone;
  final String landmark;
}

/// The customer's tracking screen.
class DeliveryTracking {
  DeliveryTracking({
    required this.orderId,
    required this.status,
    required this.statusLabel,
    required this.orderStatus,
    required this.tracking,
    required this.timeline,
    required this.restaurant,
    required this.destination,
    required this.amountDue,
    required this.paymentMethod,
    required this.canRate,
    required this.updatedAt,
    this.partner,
    this.partnerLocation,
    this.route,
    this.handoverCode,
    this.rating,
    this.cancelReason,
    this.deliveredAt,
  });

  factory DeliveryTracking.fromJson(Map<String, dynamic> json) =>
      DeliveryTracking(
        orderId: json['orderId'] as String,
        status: DeliveryStatus.parse(json['status'] as String?),
        statusLabel: json['statusLabel'] as String? ?? '',
        orderStatus: json['orderStatus'] as String? ?? 'placed',
        tracking: json['tracking'] as bool? ?? false,
        timeline: [
          for (final s in _maps(json['timeline'])) TimelineStep.fromJson(s),
        ],
        partner: json['partner'] is Map
            ? CustomerPartner.fromJson(
                Map<String, dynamic>.from(json['partner'] as Map),
              )
            : null,
        partnerLocation: json['partnerLocation'] is Map
            ? LiveLocation.fromJson(
                Map<String, dynamic>.from(json['partnerLocation'] as Map),
              )
            : null,
        route: json['route'] is Map
            ? DeliveryRoute.fromJson(
                Map<String, dynamic>.from(json['route'] as Map),
              )
            : null,
        restaurant: DeliveryPlace.fromJson(
          Map<String, dynamic>.from(json['restaurant'] as Map),
        ),
        destination: DeliveryPlace.fromJson(
          Map<String, dynamic>.from(json['destination'] as Map),
        ),
        handoverCode: json['handoverCode'] as String?,
        amountDue: _int(json['amountDue']),
        paymentMethod: json['paymentMethod'] as String? ?? 'cashOnDelivery',
        rating: json['rating'] as int?,
        canRate: json['canRate'] as bool? ?? false,
        cancelReason: json['cancelReason'] as String?,
        deliveredAt: _time(json['deliveredAt']),
        updatedAt: _time(json['updatedAt']) ?? DateTime.now(),
      );

  final String orderId;
  final DeliveryStatus status;
  final String statusLabel;
  final String orderStatus;
  final bool tracking;
  final List<TimelineStep> timeline;
  final CustomerPartner? partner;
  final LiveLocation? partnerLocation;
  final DeliveryRoute? route;
  final DeliveryPlace restaurant;
  final DeliveryPlace destination;
  final String? handoverCode;
  final int amountDue;

  /// `cashOnDelivery` or `paid`.
  final String paymentMethod;
  final int? rating;
  final bool canRate;
  final String? cancelReason;
  final DateTime? deliveredAt;
  final DateTime updatedAt;

  /// A copy with a live update applied.
  DeliveryTracking withLocation(LiveLocation location, DeliveryRoute? next) =>
      DeliveryTracking(
        orderId: orderId,
        status: status,
        statusLabel: statusLabel,
        orderStatus: orderStatus,
        tracking: tracking,
        timeline: timeline,
        partner: partner,
        partnerLocation: tracking ? location : null,
        route: tracking ? (next ?? route) : null,
        restaurant: restaurant,
        destination: destination,
        handoverCode: handoverCode,
        amountDue: amountDue,
        paymentMethod: paymentMethod,
        rating: rating,
        canRate: canRate,
        cancelReason: cancelReason,
        deliveredAt: deliveredAt,
        updatedAt: DateTime.now(),
      );

  /// The headline: "Your order is on the way!" and friends.
  String get headline => switch (status) {
    DeliveryStatus.pending || DeliveryStatus.offered =>
      orderStatus == 'placed'
          ? 'Waiting for the restaurant to confirm'
          : 'Preparing your order',
    DeliveryStatus.assigned =>
      'Your delivery partner is on the way to the restaurant',
    DeliveryStatus.arrivedAtRestaurant =>
      'Your delivery partner is at the restaurant',
    DeliveryStatus.pickedUp ||
    DeliveryStatus.onTheWay => 'Your order is on the way!',
    DeliveryStatus.arrivingSoon => 'Arriving soon',
    DeliveryStatus.arrivedAtCustomer => 'Your delivery partner has arrived',
    DeliveryStatus.delivered => 'Delivered. Enjoy your meal!',
    DeliveryStatus.cancelled => 'This delivery was cancelled',
  };
}

/// Where a delivery goes, sent with a delivery order.
class DeliveryAddress {
  const DeliveryAddress({
    required this.name,
    required this.phone,
    required this.address,
    required this.point,
    this.landmark = '',
  });

  factory DeliveryAddress.fromJson(Map<String, dynamic> json) =>
      DeliveryAddress(
        name: json['name'] as String? ?? '',
        phone: json['phone'] as String? ?? '',
        address: json['address'] as String? ?? '',
        landmark: json['landmark'] as String? ?? '',
        point: LatLngPoint(
          _double(json['latitude']) ?? 0,
          _double(json['longitude']) ?? 0,
        ),
      );

  final String name;
  final String phone;
  final String address;
  final String landmark;
  final LatLngPoint point;

  Map<String, dynamic> toJson() => {
    'name': name,
    'phone': phone,
    'address': address,
    'landmark': landmark,
    'latitude': point.latitude,
    'longitude': point.longitude,
  };
}

/// The delivery summary on an order (`delivery` in the order JSON).
class OrderDeliverySummary {
  const OrderDeliverySummary({
    required this.status,
    required this.label,
    required this.name,
    required this.address,
    this.partner,
  });

  factory OrderDeliverySummary.fromJson(Map<String, dynamic> json) =>
      OrderDeliverySummary(
        status: DeliveryStatus.parse(json['status'] as String?),
        label: json['label'] as String? ?? '',
        name: json['name'] as String? ?? '',
        address: json['address'] as String? ?? '',
        partner: json['partner'] as String?,
      );

  final DeliveryStatus status;
  final String label;
  final String name;
  final String address;
  final String? partner;

  Map<String, dynamic> toJson() => {
    'status': status.name,
    'label': label,
    'name': name,
    'address': address,
    'partner': ?partner,
  };
}

/// Delivery as guests see it in the public settings.
class PublicDelivery {
  const PublicDelivery({
    this.enabled = false,
    this.maxDistance = 0,
    this.pickup,
  });

  factory PublicDelivery.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PublicDelivery();
    final lat = _double(json['pickupLatitude']);
    final lng = _double(json['pickupLongitude']);
    return PublicDelivery(
      enabled: json['enabled'] as bool? ?? false,
      maxDistance: _int(json['maxDistance']),
      pickup: lat == null || lng == null ? null : LatLngPoint(lat, lng),
    );
  }

  static const off = PublicDelivery();

  final bool enabled;
  final int maxDistance;
  final LatLngPoint? pickup;

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'maxDistance': maxDistance,
    'pickupLatitude': ?pickup?.latitude,
    'pickupLongitude': ?pickup?.longitude,
  };
}

// ------------------------------------------------------------- partners

class DeliveryPartner {
  const DeliveryPartner({
    required this.id,
    required this.name,
    required this.phone,
    required this.profileImage,
    required this.vehicleType,
    required this.vehicleNumber,
    required this.online,
    required this.verified,
    required this.active,
    required this.ratingCount,
    required this.createdAt,
    this.rating,
  });

  factory DeliveryPartner.fromJson(Map<String, dynamic> json) =>
      DeliveryPartner(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        phone: json['phone'] as String? ?? '',
        profileImage: json['profileImage'] as String? ?? '',
        vehicleType: VehicleType.parse(json['vehicleType'] as String?),
        vehicleNumber: json['vehicleNumber'] as String? ?? '',
        online: json['online'] as bool? ?? false,
        verified: json['verified'] as bool? ?? false,
        active: json['active'] as bool? ?? true,
        rating: _double(json['rating']),
        ratingCount: _int(json['ratingCount']),
        createdAt: _time(json['createdAt']) ?? DateTime.now(),
      );

  final String id;
  final String name;
  final String phone;
  final String profileImage;
  final VehicleType vehicleType;
  final String vehicleNumber;
  final bool online;
  final bool verified;
  final bool active;
  final double? rating;
  final int ratingCount;
  final DateTime createdAt;

  String get initials => _initials(name);
}

/// A delivery as its partner sees it: an offer, an active delivery, or one
/// from their history.
class PartnerDelivery {
  PartnerDelivery({
    required this.orderId,
    required this.assignmentStatus,
    required this.status,
    required this.orderStatus,
    required this.pickup,
    required this.drop,
    required this.distanceMeters,
    required this.estimatedMinutes,
    required this.amountDue,
    required this.orderTotal,
    required this.paymentMethod,
    required this.itemCount,
    required this.items,
    required this.instructions,
    required this.earning,
    required this.placedAt,
    this.expiresAt,
    this.customerPhone,
    this.pickupDistanceMeters,
    this.readyAt,
    this.pickedUpAt,
    this.deliveredAt,
    this.route,
  });

  factory PartnerDelivery.fromJson(Map<String, dynamic> json) =>
      PartnerDelivery(
        orderId: json['orderId'] as String,
        assignmentStatus: json['assignmentStatus'] as String? ?? 'offered',
        status: DeliveryStatus.parse(json['status'] as String?),
        orderStatus: json['orderStatus'] as String? ?? 'placed',
        expiresAt: _time(json['expiresAt']),
        pickup: DeliveryPlace.fromJson(
          Map<String, dynamic>.from(json['pickup'] as Map),
        ),
        drop: DeliveryPlace.fromJson(
          Map<String, dynamic>.from(json['drop'] as Map),
        ),
        customerPhone: json['customerPhone'] as String?,
        distanceMeters: _int(json['distanceMeters']),
        pickupDistanceMeters: json['pickupDistanceMeters'] as int?,
        estimatedMinutes: _int(json['estimatedMinutes']),
        amountDue: _int(json['amountDue']),
        orderTotal: _int(json['orderTotal']),
        paymentMethod: json['paymentMethod'] as String? ?? 'cashOnDelivery',
        itemCount: _int(json['itemCount']),
        items: [for (final i in json['items'] as List? ?? const []) '$i'],
        instructions: json['instructions'] as String? ?? '',
        earning: _int(json['earning']),
        placedAt: _time(json['placedAt']) ?? DateTime.now(),
        readyAt: _time(json['readyAt']),
        pickedUpAt: _time(json['pickedUpAt']),
        deliveredAt: _time(json['deliveredAt']),
        route: json['route'] is Map
            ? DeliveryRoute.fromJson(
                Map<String, dynamic>.from(json['route'] as Map),
              )
            : null,
      );

  final String orderId;

  /// `offered`, `accepted`, `completed`...
  final String assignmentStatus;
  final DeliveryStatus status;
  final String orderStatus;
  final DateTime? expiresAt;
  final DeliveryPlace pickup;
  final DeliveryPlace drop;
  final String? customerPhone;
  final int distanceMeters;
  final int? pickupDistanceMeters;
  final int estimatedMinutes;
  final int amountDue;
  final int orderTotal;
  final String paymentMethod;
  final int itemCount;
  final List<String> items;
  final String instructions;
  final int earning;
  final DateTime placedAt;
  final DateTime? readyAt;
  final DateTime? pickedUpAt;
  final DateTime? deliveredAt;
  final DeliveryRoute? route;

  bool get isOffer => assignmentStatus == 'offered';

  bool get isActive => assignmentStatus == 'accepted';

  bool get isReady => orderStatus == 'readyToServe';

  bool get isCashOnDelivery => amountDue > 0;

  /// Where the partner is heading now.
  DeliveryPlace get target => status.isPickedUp ? drop : pickup;
}

class PartnerSummary {
  const PartnerSummary({
    required this.online,
    required this.verified,
    required this.deliveredToday,
    required this.earnedToday,
    required this.cashToday,
    required this.deliveredTotal,
    required this.earnedTotal,
    required this.activeCount,
    required this.offerCount,
  });

  factory PartnerSummary.fromJson(Map<String, dynamic> json) => PartnerSummary(
    online: json['online'] as bool? ?? false,
    verified: json['verified'] as bool? ?? false,
    deliveredToday: _int(json['deliveredToday']),
    earnedToday: _int(json['earnedToday']),
    cashToday: _int(json['cashToday']),
    deliveredTotal: _int(json['deliveredTotal']),
    earnedTotal: _int(json['earnedTotal']),
    activeCount: _int(json['activeCount']),
    offerCount: _int(json['offerCount']),
  );

  final bool online;
  final bool verified;
  final int deliveredToday;
  final int earnedToday;
  final int cashToday;
  final int deliveredTotal;
  final int earnedTotal;
  final int activeCount;
  final int offerCount;
}

/// A partner's sign-in.
class PartnerAuth {
  const PartnerAuth({
    required this.accessToken,
    required this.accessTokenExpiresAt,
    required this.sessionExpiresAt,
    required this.partner,
    this.refreshToken,
  });

  factory PartnerAuth.fromJson(Map<String, dynamic> json) => PartnerAuth(
    accessToken: json['accessToken'] as String,
    accessTokenExpiresAt: DateTime.parse(
      json['accessTokenExpiresAt'] as String,
    ),
    refreshToken: json['refreshToken'] as String?,
    sessionExpiresAt: DateTime.parse(json['sessionExpiresAt'] as String),
    partner: DeliveryPartner.fromJson(
      Map<String, dynamic>.from(json['partner'] as Map),
    ),
  );

  final String accessToken;
  final DateTime accessTokenExpiresAt;
  final String? refreshToken;
  final DateTime sessionExpiresAt;
  final DeliveryPartner partner;
}

/// What a sign-in code led to: signed in, or a new number that must register.
class PartnerLoginResult {
  const PartnerLoginResult({this.auth, this.registrationToken, this.phone});

  final PartnerAuth? auth;
  final String? registrationToken;
  final String? phone;

  bool get needsRegistration => auth == null;
}

class PartnerCodeSent {
  const PartnerCodeSent({
    required this.maskedPhone,
    required this.expiresAt,
    required this.resendAfter,
    required this.codeLength,
  });

  factory PartnerCodeSent.fromJson(Map<String, dynamic> json) =>
      PartnerCodeSent(
        maskedPhone: json['phone'] as String? ?? '',
        expiresAt: _time(json['expiresAt']) ?? DateTime.now(),
        resendAfter: _int(json['resendAfter']),
        codeLength: json['codeLength'] as int? ?? 6,
      );

  final String maskedPhone;
  final DateTime expiresAt;
  final int resendAfter;
  final int codeLength;
}

/// What the server did with GPS readings.
class LocationAck {
  const LocationAck({
    required this.accepted,
    required this.rejected,
    required this.nextInterval,
    this.reason,
    this.orderId,
  });

  factory LocationAck.fromJson(Map<String, dynamic> json) => LocationAck(
    accepted: _int(json['accepted']),
    rejected: _int(json['rejected']),
    reason: json['reason'] as String?,
    nextInterval: json['nextInterval'] as int? ?? 10,
    orderId: json['orderId'] as String?,
  );

  final int accepted;
  final int rejected;
  final String? reason;
  final int nextInterval;
  final String? orderId;
}

/// One GPS reading from the partner's device.
class GpsReading {
  const GpsReading({
    required this.point,
    required this.accuracy,
    required this.recordedAt,
    this.speed,
    this.heading,
    this.mocked = false,
  });

  factory GpsReading.fromJson(Map<String, dynamic> json) => GpsReading(
    point: LatLngPoint(_double(json['latitude'])!, _double(json['longitude'])!),
    accuracy: _double(json['accuracy']) ?? 0,
    speed: _double(json['speed']),
    heading: _double(json['heading']),
    recordedAt: DateTime.parse(json['recordedAt'] as String),
    mocked: json['mocked'] as bool? ?? false,
  );

  final LatLngPoint point;
  final double accuracy;
  final double? speed;
  final double? heading;
  final DateTime recordedAt;
  final bool mocked;

  Map<String, dynamic> toJson() => {
    'latitude': point.latitude,
    'longitude': point.longitude,
    'accuracy': accuracy,
    'speed': ?speed,
    'heading': ?heading,
    'recordedAt': recordedAt.toUtc().toIso8601String(),
    'mocked': mocked,
  };
}

class DeliveryMessage {
  const DeliveryMessage({
    required this.id,
    required this.sender,
    required this.senderName,
    required this.kind,
    required this.body,
    required this.at,
  });

  factory DeliveryMessage.fromJson(Map<String, dynamic> json) =>
      DeliveryMessage(
        id: json['id'] as String,
        sender: json['sender'] as String? ?? '',
        senderName: json['senderName'] as String? ?? '',
        kind: json['kind'] as String? ?? 'chat',
        body: json['body'] as String? ?? '',
        at: _time(json['at']) ?? DateTime.now(),
      );

  final String id;

  /// `customer`, `partner` or `staff`.
  final String sender;
  final String senderName;

  /// `chat` or `issue`.
  final String kind;
  final String body;
  final DateTime at;
}

// ---------------------------------------------------------------- staff

class DeliverySettings {
  const DeliverySettings({
    this.enabled = false,
    this.pickup,
    this.maxDistance = 5000,
    this.autoAssign = false,
    this.assignmentRadius = 5000,
    this.offerTimeout = 60,
    this.partnerBasePay = 3000,
    this.partnerPerKm = 800,
    this.updatedAt,
    this.updatedBy,
    this.routesConfigured = false,
    this.smsConfigured = false,
  });

  factory DeliverySettings.fromJson(Map<String, dynamic> json) {
    final lat = _double(json['pickupLatitude']);
    final lng = _double(json['pickupLongitude']);
    return DeliverySettings(
      enabled: json['enabled'] as bool? ?? false,
      pickup: lat == null || lng == null ? null : LatLngPoint(lat, lng),
      maxDistance: _int(json['maxDistance']),
      autoAssign: json['autoAssign'] as bool? ?? false,
      assignmentRadius: _int(json['assignmentRadius']),
      offerTimeout: _int(json['offerTimeout']),
      partnerBasePay: _int(json['partnerBasePay']),
      partnerPerKm: _int(json['partnerPerKm']),
      updatedAt: _time(json['updatedAt']),
      updatedBy: json['updatedBy'] as String?,
      routesConfigured: json['routesConfigured'] as bool? ?? false,
      smsConfigured: json['smsConfigured'] as bool? ?? false,
    );
  }

  final bool enabled;
  final LatLngPoint? pickup;
  final int maxDistance;
  final bool autoAssign;
  final int assignmentRadius;
  final int offerTimeout;
  final int partnerBasePay;
  final int partnerPerKm;
  final DateTime? updatedAt;
  final String? updatedBy;
  final bool routesConfigured;
  final bool smsConfigured;

  DeliverySettings copyWith({
    bool? enabled,
    LatLngPoint? pickup,
    int? maxDistance,
    bool? autoAssign,
    int? assignmentRadius,
    int? offerTimeout,
    int? partnerBasePay,
    int? partnerPerKm,
  }) => DeliverySettings(
    enabled: enabled ?? this.enabled,
    pickup: pickup ?? this.pickup,
    maxDistance: maxDistance ?? this.maxDistance,
    autoAssign: autoAssign ?? this.autoAssign,
    assignmentRadius: assignmentRadius ?? this.assignmentRadius,
    offerTimeout: offerTimeout ?? this.offerTimeout,
    partnerBasePay: partnerBasePay ?? this.partnerBasePay,
    partnerPerKm: partnerPerKm ?? this.partnerPerKm,
    updatedAt: updatedAt,
    updatedBy: updatedBy,
    routesConfigured: routesConfigured,
    smsConfigured: smsConfigured,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'pickupLatitude': pickup?.latitude,
    'pickupLongitude': pickup?.longitude,
    'maxDistance': maxDistance,
    'autoAssign': autoAssign,
    'assignmentRadius': assignmentRadius,
    'offerTimeout': offerTimeout,
    'partnerBasePay': partnerBasePay,
    'partnerPerKm': partnerPerKm,
  };
}

class StaffPartner {
  const StaffPartner({
    required this.partner,
    required this.deliveredToday,
    this.location,
    this.activeOrderId,
    this.activeStatus,
  });

  factory StaffPartner.fromJson(Map<String, dynamic> json) => StaffPartner(
    partner: DeliveryPartner.fromJson(
      Map<String, dynamic>.from(json['partner'] as Map),
    ),
    location: json['location'] is Map
        ? LiveLocation.fromJson(
            Map<String, dynamic>.from(json['location'] as Map),
          )
        : null,
    activeOrderId: json['activeOrderId'] as String?,
    activeStatus: json['activeStatus'] == null
        ? null
        : DeliveryStatus.parse(json['activeStatus'] as String?),
    deliveredToday: _int(json['deliveredToday']),
  );

  final DeliveryPartner partner;
  final LiveLocation? location;
  final String? activeOrderId;
  final DeliveryStatus? activeStatus;
  final int deliveredToday;

  bool get isBusy => activeOrderId != null;

  StaffPartner withLocation(LiveLocation value) => StaffPartner(
    partner: partner,
    location: value,
    activeOrderId: activeOrderId,
    activeStatus: activeStatus,
    deliveredToday: deliveredToday,
  );
}

class DeliveryAssignment {
  const DeliveryAssignment({
    required this.id,
    required this.partnerId,
    required this.partnerName,
    required this.status,
    required this.automatic,
    required this.assignedBy,
    required this.assignedAt,
    required this.expiresAt,
    required this.remarks,
    this.acceptedAt,
    this.pickedUpAt,
    this.deliveredAt,
  });

  factory DeliveryAssignment.fromJson(Map<String, dynamic> json) =>
      DeliveryAssignment(
        id: json['id'] as String,
        partnerId: json['partnerId'] as String,
        partnerName: json['partnerName'] as String? ?? '',
        status: json['status'] as String? ?? '',
        automatic: json['automatic'] as bool? ?? false,
        assignedBy: json['assignedBy'] as String? ?? '',
        assignedAt: _time(json['assignedAt']) ?? DateTime.now(),
        expiresAt: _time(json['expiresAt']) ?? DateTime.now(),
        acceptedAt: _time(json['acceptedAt']),
        pickedUpAt: _time(json['pickedUpAt']),
        deliveredAt: _time(json['deliveredAt']),
        remarks: json['remarks'] as String? ?? '',
      );

  final String id;
  final String partnerId;
  final String partnerName;
  final String status;
  final bool automatic;
  final String assignedBy;
  final DateTime assignedAt;
  final DateTime expiresAt;
  final DateTime? acceptedAt;
  final DateTime? pickedUpAt;
  final DateTime? deliveredAt;
  final String remarks;
}

class DeliveryHistoryEntry {
  const DeliveryHistoryEntry({
    required this.status,
    required this.label,
    required this.by,
    required this.at,
    required this.remarks,
  });

  factory DeliveryHistoryEntry.fromJson(Map<String, dynamic> json) =>
      DeliveryHistoryEntry(
        status: DeliveryStatus.parse(json['status'] as String?),
        label: json['label'] as String? ?? '',
        by: json['by'] as String? ?? '',
        at: _time(json['at']) ?? DateTime.now(),
        remarks: json['remarks'] as String? ?? '',
      );

  final DeliveryStatus status;
  final String label;
  final String by;
  final DateTime at;
  final String remarks;
}

/// A delivery on the staff board.
class StaffDelivery {
  StaffDelivery({
    required this.orderId,
    required this.status,
    required this.statusLabel,
    required this.orderStatus,
    required this.placedAt,
    required this.total,
    required this.amountDue,
    required this.destination,
    required this.customerPhone,
    required this.distanceMeters,
    required this.assignments,
    required this.history,
    required this.issues,
    required this.noPartner,
    this.partner,
    this.partnerLocation,
    this.route,
    this.deliveredAt,
    this.collected,
    this.collectedMethod,
  });

  factory StaffDelivery.fromJson(Map<String, dynamic> json) => StaffDelivery(
    orderId: json['orderId'] as String,
    status: DeliveryStatus.parse(json['status'] as String?),
    statusLabel: json['statusLabel'] as String? ?? '',
    orderStatus: json['orderStatus'] as String? ?? 'placed',
    placedAt: _time(json['placedAt']) ?? DateTime.now(),
    total: _int(json['total']),
    amountDue: _int(json['amountDue']),
    destination: DeliveryPlace.fromJson(
      Map<String, dynamic>.from(json['destination'] as Map),
    ),
    customerPhone: json['customerPhone'] as String? ?? '',
    distanceMeters: _int(json['distanceMeters']),
    partner: json['partner'] is Map
        ? DeliveryPartner.fromJson(
            Map<String, dynamic>.from(json['partner'] as Map),
          )
        : null,
    partnerLocation: json['partnerLocation'] is Map
        ? LiveLocation.fromJson(
            Map<String, dynamic>.from(json['partnerLocation'] as Map),
          )
        : null,
    route: json['route'] is Map
        ? DeliveryRoute.fromJson(
            Map<String, dynamic>.from(json['route'] as Map),
          )
        : null,
    assignments: [
      for (final a in _maps(json['assignments']))
        DeliveryAssignment.fromJson(a),
    ],
    history: [
      for (final h in _maps(json['history'])) DeliveryHistoryEntry.fromJson(h),
    ],
    issues: _int(json['issues']),
    deliveredAt: _time(json['deliveredAt']),
    collected: json['collected'] as int?,
    collectedMethod: json['collectedMethod'] as String?,
    noPartner: json['noPartner'] as bool? ?? false,
  );

  final String orderId;
  final DeliveryStatus status;
  final String statusLabel;
  final String orderStatus;
  final DateTime placedAt;
  final int total;
  final int amountDue;
  final DeliveryPlace destination;
  final String customerPhone;
  final int distanceMeters;
  final DeliveryPartner? partner;
  final LiveLocation? partnerLocation;
  final DeliveryRoute? route;
  final List<DeliveryAssignment> assignments;
  final List<DeliveryHistoryEntry> history;
  final int issues;
  final DateTime? deliveredAt;
  final int? collected;
  final String? collectedMethod;

  /// Automatic assignment found nobody.
  final bool noPartner;

  DeliveryAssignment? get liveAssignment => assignments
      .where((a) => a.status == 'offered' || a.status == 'accepted')
      .firstOrNull;

  /// Staff may (re)assign: confirmed by the kitchen and not picked up yet.
  bool get canAssign =>
      !status.isPickedUp &&
      !status.isFinished &&
      orderStatus != 'placed' &&
      orderStatus != 'cancelled';
}

/// Formats metres as `850 m` or `3.4 km`.
String formatDistance(num metres) => metres < 1000
    ? '${metres.round()} m'
    : '${(metres / 1000).toStringAsFixed(metres < 10000 ? 1 : 0)} km';

/// Formats seconds as `4 min` or `1 h 05 min`.
String formatEta(int seconds) {
  final minutes = math.max(1, (seconds / 60).ceil());
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} h ${(minutes % 60).toString().padLeft(2, '0')} min';
}
