import 'dart:async';

import '../models/delivery.dart';
import 'api_auth.dart';
import 'api_client.dart';

String _id(String orderId) => Uri.encodeComponent(orderId);

List<Map<String, dynamic>> _list(Object? json) => [
  for (final item in json as List? ?? const [])
    Map<String, dynamic>.from(item as Map),
];

Map<String, dynamic> _map(Object? json) =>
    Map<String, dynamic>.from(json! as Map);

/// The customer's side of a delivery order, with the guest session's token.
class CustomerDeliveryApi {
  CustomerDeliveryApi(this._api);

  final ApiClient _api;

  Future<DeliveryTracking> tracking(String orderId) async =>
      DeliveryTracking.fromJson(
        _map(await _api.get('/orders/${_id(orderId)}/tracking')),
      );

  /// Confirms the order arrived and rates the partner (1 to 5).
  Future<DeliveryTracking> confirmAndRate(
    String orderId, {
    required int rating,
    String comment = '',
  }) async => DeliveryTracking.fromJson(
    _map(
      await _api.post('/orders/${_id(orderId)}/delivery-confirmation', {
        'rating': rating,
        'comment': comment,
      }),
    ),
  );

  Future<List<DeliveryMessage>> messages(String orderId) async => [
    for (final m in _list(await _api.get('/orders/${_id(orderId)}/messages')))
      DeliveryMessage.fromJson(m),
  ];

  Future<DeliveryMessage> sendMessage(String orderId, String body) async =>
      DeliveryMessage.fromJson(
        _map(
          await _api.post('/orders/${_id(orderId)}/messages', {'body': body}),
        ),
      );

  /// Tells the restaurant something went wrong with the delivery.
  Future<DeliveryMessage> reportIssue(String orderId, String body) async =>
      DeliveryMessage.fromJson(
        _map(
          await _api.post('/orders/${_id(orderId)}/delivery-issues', {
            'body': body,
          }),
        ),
      );
}

/// A delivery partner's sign-in: SMS code, then tokens. The access token is
/// kept in memory and renewed before it expires; the refresh token is kept
/// in [TokenStorage] (secure storage on the phone) so the partner stays
/// signed in across restarts until the 30-day session ends.
class PartnerSession {
  PartnerSession(
    ApiConfig config,
    this._storage, {
    ApiClient? plain,
    DateTime Function()? clock,
  }) : _plain = plain ?? ApiClient(config),
       _clock = clock ?? DateTime.now;

  static const _refreshKey = 'dineqr.partner.refresh';
  static const _base = '/delivery-partners';

  final ApiClient _plain;
  final TokenStorage _storage;
  final DateTime Function() _clock;

  String? _access;
  DateTime? _accessExpires;
  String? _refresh;
  Future<bool>? _renewing;
  DeliveryPartner? _partner;

  final _signedOut = StreamController<void>.broadcast();

  /// Fires when the session ended on the server (revoked, expired, or the
  /// partner was deactivated): the app returns to sign-in.
  Stream<void> get signedOut => _signedOut.stream;

  DeliveryPartner? get partner => _partner;

  bool get isSignedIn => _access != null || _refresh != null;

  /// Lets [api] call partner endpoints with this session.
  void attach(ApiClient api) {
    api
      ..token = accessToken
      ..renewSession = renew;
  }

  /// Asks for a sign-in code by SMS. [phone] may be a 10-digit Indian
  /// number or international (`+…`).
  Future<PartnerCodeSent> requestCode(String phone) async =>
      PartnerCodeSent.fromJson(
        _map(await _plain.post('$_base/otp', {'phone': phone.trim()})),
      );

  /// Checks the code. A new number gets a registration token instead.
  Future<PartnerLoginResult> verifyCode(String phone, String code) async {
    final json = _map(
      await _plain.post('$_base/login', {
        'phone': phone.trim(),
        'code': code.trim(),
      }),
    );
    if (json['status'] == 'signedIn' && json['auth'] is Map) {
      return PartnerLoginResult(auth: await _accept(_map(json['auth'])));
    }
    return PartnerLoginResult(
      registrationToken: json['registrationToken'] as String?,
      phone: json['phone'] as String?,
    );
  }

  /// Creates the partner after a verified code. The restaurant must verify
  /// them before they can go online.
  Future<PartnerAuth> register({
    required String registrationToken,
    required String name,
    required VehicleType vehicleType,
    String vehicleNumber = '',
  }) async => _accept(
    _map(
      await _plain.post('$_base/register', {
        'registrationToken': registrationToken,
        'name': name.trim(),
        'vehicleType': vehicleType.name,
        'vehicleNumber': vehicleNumber.trim(),
      }),
    ),
  );

  /// Restores the saved session. Null when there is none or the server
  /// refused it; throws [ApiException] when offline, keeping the token.
  Future<PartnerAuth?> restore() async {
    final saved = await _storage.read(_refreshKey);
    if (saved == null || saved.isEmpty) return null;
    try {
      return await _accept(
        _map(await _plain.post('$_base/refresh', {'refreshToken': saved})),
      );
    } on ApiException catch (error) {
      if (error.isOffline || error.status >= 500) rethrow;
      await _clear();
      return null;
    }
  }

  Future<void> signOut() async {
    final refresh = _refresh;
    try {
      if (refresh != null) {
        await _plain.post('$_base/logout', {'refreshToken': refresh});
      }
    } on ApiException {
      // Best effort: the session expires on the server anyway.
    } finally {
      await _clear();
    }
  }

  /// A valid access token, renewed shortly before it expires.
  Future<String?> accessToken() async {
    final expires = _accessExpires;
    if (_access != null &&
        expires != null &&
        _clock().isBefore(expires.subtract(const Duration(seconds: 30)))) {
      return _access;
    }
    if (_refresh == null) return _access;
    await renew();
    return _access;
  }

  /// Exchanges the refresh token for a new pair (one call at a time).
  Future<bool> renew() => _renewing ??= _renew().whenComplete(() {
    _renewing = null;
  });

  Future<bool> _renew() async {
    final refresh = _refresh;
    if (refresh == null) return false;
    try {
      await _accept(
        _map(await _plain.post('$_base/refresh', {'refreshToken': refresh})),
      );
      return true;
    } on ApiException catch (error) {
      if (!error.isOffline && error.status < 500) {
        await _clear();
        _signedOut.add(null);
      }
      return false;
    }
  }

  /// Keeps the partner shown in the app current (after a profile change).
  void updatePartner(DeliveryPartner value) => _partner = value;

  Future<PartnerAuth> _accept(Map<String, dynamic> json) async {
    final auth = PartnerAuth.fromJson(json);
    _access = auth.accessToken;
    _accessExpires = auth.accessTokenExpiresAt;
    _refresh = auth.refreshToken;
    _partner = auth.partner;
    final refresh = auth.refreshToken;
    if (refresh != null) await _storage.write(_refreshKey, refresh);
    return auth;
  }

  Future<void> _clear() async {
    _access = null;
    _accessExpires = null;
    _refresh = null;
    _partner = null;
    await _storage.delete(_refreshKey);
  }

  Future<void> dispose() => _signedOut.close();
}

/// What a signed-in partner does. [api] must carry the partner session
/// ([PartnerSession.attach]).
class PartnerDeliveryApi {
  PartnerDeliveryApi(this._api);

  static const _base = '/delivery-partners';

  final ApiClient _api;

  Future<DeliveryPartner> profile() async =>
      DeliveryPartner.fromJson(_map(await _api.get('$_base/profile')));

  Future<DeliveryPartner> updateProfile({
    required String name,
    required VehicleType vehicleType,
    String vehicleNumber = '',
    String? profileImage,
  }) async => DeliveryPartner.fromJson(
    _map(
      await _api.put('$_base/profile', {
        'name': name.trim(),
        'vehicleType': vehicleType.name,
        'vehicleNumber': vehicleNumber.trim(),
        'profileImage': ?profileImage,
      }),
    ),
  );

  Future<DeliveryPartner> setOnline(bool online) async =>
      DeliveryPartner.fromJson(
        _map(await _api.put('$_base/availability', {'online': online})),
      );

  Future<PartnerSummary> summary() async =>
      PartnerSummary.fromJson(_map(await _api.get('$_base/summary')));

  Future<List<PartnerDelivery>> offers() async => [
    for (final d in _list(await _api.get('$_base/available-orders')))
      PartnerDelivery.fromJson(d),
  ];

  Future<List<PartnerDelivery>> active() async => [
    for (final d in _list(await _api.get('$_base/active-orders')))
      PartnerDelivery.fromJson(d),
  ];

  Future<List<PartnerDelivery>> history({DateTime? from, DateTime? to}) async =>
      [
        for (final d in _list(
          await _api.get(
            '$_base/history',
            query: {
              if (from != null) 'from': from.toUtc().toIso8601String(),
              if (to != null) 'to': to.toUtc().toIso8601String(),
            },
          ),
        ))
          PartnerDelivery.fromJson(d),
      ];

  Future<PartnerDelivery> order(String orderId) async =>
      PartnerDelivery.fromJson(
        _map(await _api.get('$_base/orders/${_id(orderId)}')),
      );

  Future<PartnerDelivery> _action(String orderId, String action) async =>
      PartnerDelivery.fromJson(
        _map(await _api.post('$_base/orders/${_id(orderId)}/$action')),
      );

  Future<PartnerDelivery> accept(String orderId) => _action(orderId, 'accept');

  Future<void> reject(String orderId, {String? reason}) async {
    await _api.post('$_base/orders/${_id(orderId)}/reject', {
      'reason': ?reason,
    });
  }

  Future<PartnerDelivery> arrivedAtRestaurant(String orderId) =>
      _action(orderId, 'arrived');

  /// Refused until the kitchen marks the order ready, and when the
  /// partner's last position is far from the restaurant.
  Future<PartnerDelivery> pickUp(String orderId) => _action(orderId, 'pickup');

  Future<PartnerDelivery> arrivedAtCustomer(String orderId) =>
      _action(orderId, 'arrived-at-customer');

  /// Hands the order over with the customer's [code]. [method] (`cash` or
  /// `upi`) and [amount] (paise) record what was taken at the door when
  /// something was due.
  Future<PartnerDelivery> complete(
    String orderId, {
    required String code,
    String? method,
    int? amount,
  }) async => PartnerDelivery.fromJson(
    _map(
      await _api.post('$_base/orders/${_id(orderId)}/complete', {
        'code': code.trim(),
        'method': ?method,
        'amount': ?amount,
      }),
    ),
  );

  Future<List<DeliveryMessage>> messages(String orderId) async => [
    for (final m in _list(
      await _api.get('$_base/orders/${_id(orderId)}/messages'),
    ))
      DeliveryMessage.fromJson(m),
  ];

  Future<DeliveryMessage> sendMessage(String orderId, String body) async =>
      DeliveryMessage.fromJson(
        _map(
          await _api.post('$_base/orders/${_id(orderId)}/messages', {
            'body': body,
          }),
        ),
      );

  /// The REST fallback for positions (and for those buffered offline).
  Future<LocationAck> sendLocations(List<GpsReading> points) async =>
      LocationAck.fromJson(
        _map(
          await _api.post('/delivery-tracking/location', {
            'points': [for (final p in points) p.toJson()],
          }),
        ),
      );
}

/// The restaurant's delivery management, with a staff session.
class DeliveryAdminApi {
  DeliveryAdminApi(this._api);

  static const _base = '/admin/delivery';

  final ApiClient _api;

  Future<DeliverySettings> settings() async =>
      DeliverySettings.fromJson(_map(await _api.get('$_base/settings')));

  Future<DeliverySettings> saveSettings(DeliverySettings value) async =>
      DeliverySettings.fromJson(
        _map(await _api.put('$_base/settings', value.toJson())),
      );

  Future<List<StaffPartner>> partners() async => [
    for (final p in _list(await _api.get('$_base/partners')))
      StaffPartner.fromJson(p),
  ];

  Future<DeliveryPartner> createPartner({
    required String name,
    required String phone,
    required VehicleType vehicleType,
    String vehicleNumber = '',
    bool verified = true,
  }) async => DeliveryPartner.fromJson(
    _map(
      await _api.post('$_base/partners', {
        'name': name.trim(),
        'phone': phone.trim(),
        'vehicleType': vehicleType.name,
        'vehicleNumber': vehicleNumber.trim(),
        'verified': verified,
      }),
    ),
  );

  Future<DeliveryPartner> updatePartner(
    String id, {
    String? name,
    VehicleType? vehicleType,
    String? vehicleNumber,
    bool? verified,
    bool? active,
  }) async => DeliveryPartner.fromJson(
    _map(
      await _api.patch('$_base/partners/${_id(id)}', {
        'name': ?name?.trim(),
        'vehicleType': ?vehicleType?.name,
        'vehicleNumber': ?vehicleNumber?.trim(),
        'verified': ?verified,
        'active': ?active,
      }),
    ),
  );

  Future<List<StaffDelivery>> active() async => [
    for (final d in _list(await _api.get('$_base/active')))
      StaffDelivery.fromJson(d),
  ];

  Future<List<StaffDelivery>> history({DateTime? from, DateTime? to}) async => [
    for (final d in _list(
      await _api.get(
        '$_base/history',
        query: {
          if (from != null) 'from': from.toUtc().toIso8601String(),
          if (to != null) 'to': to.toUtc().toIso8601String(),
        },
      ),
    ))
      StaffDelivery.fromJson(d),
  ];

  Future<StaffDelivery> delivery(String orderId) async =>
      StaffDelivery.fromJson(
        _map(await _api.get('$_base/orders/${_id(orderId)}')),
      );

  /// Offers the delivery to [partnerId] (replacing any current partner).
  Future<StaffDelivery> assign(String orderId, String partnerId) async =>
      StaffDelivery.fromJson(
        _map(
          await _api.post('$_base/orders/${_id(orderId)}/assign', {
            'partnerId': partnerId,
          }),
        ),
      );

  Future<StaffDelivery> autoAssign(String orderId) async =>
      StaffDelivery.fromJson(
        _map(await _api.post('$_base/orders/${_id(orderId)}/auto-assign')),
      );

  Future<StaffDelivery> unassign(String orderId) async =>
      StaffDelivery.fromJson(
        _map(await _api.post('$_base/orders/${_id(orderId)}/unassign')),
      );

  Future<List<DeliveryMessage>> messages(String orderId) async => [
    for (final m in _list(
      await _api.get('$_base/orders/${_id(orderId)}/messages'),
    ))
      DeliveryMessage.fromJson(m),
  ];

  /// Where the partner has been on this delivery (staff only).
  Future<List<LiveLocation>> trail(String orderId) async => [
    for (final l in _list(
      await _api.get('/delivery-tracking/${_id(orderId)}/history'),
    ))
      LiveLocation.fromJson(l),
  ];
}
