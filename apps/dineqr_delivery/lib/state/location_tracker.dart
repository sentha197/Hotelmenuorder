import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/foundation.dart';

import '../services/partner_gps.dart';

/// Sends positions over the live connection; null when it is not connected.
typedef LiveLocationSender = Future<LocationAck?> Function(List<GpsReading>);

/// Sends positions over REST; throws [ApiException].
typedef RestLocationSender = Future<LocationAck> Function(List<GpsReading>);

/// Reads the GPS while the partner is online or delivering and sends the
/// readings to the server: over the live connection when it is up, else over
/// REST, and from a buffer when the phone was offline. The server says how
/// often it wants a position ([LocationAck.nextInterval]: often while moving
/// on a delivery, rarely while waiting for an offer).
///
/// Only real readings are sent. Readings from a mock-location app are kept
/// back (the server would refuse them anyway) and shown as a problem.
class LocationTracker extends ChangeNotifier {
  LocationTracker({
    required this._gps,
    required this._live,
    required this._rest,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// The server refuses readings older than 30 minutes.
  static const maxAge = Duration(minutes: 29);
  static const maxBuffered = 500;
  static const batchSize = 100;

  /// The server refuses readings less accurate than this.
  static const maxAccuracy = 150.0;

  final PartnerGps _gps;
  final LiveLocationSender _live;
  final RestLocationSender _rest;
  final DateTime Function() _clock;

  StreamSubscription<GpsReading>? _subscription;
  final _buffer = <GpsReading>[];
  bool _wanted = false;
  bool _sending = false;
  bool _disposed = false;
  String _title = '';
  String _text = '';
  final _fixes = StreamController<GpsReading>.broadcast();

  GpsAccess? _access;
  GpsReading? _lastFix;
  DateTime? _lastSentAt;
  LocationAck? _lastAck;
  int _interval = 10;
  bool _offline = false;
  bool _mocked = false;

  /// Whether the GPS should be on (online, or a delivery in hand).
  bool get wanted => _wanted;

  /// Reading the GPS now.
  bool get running => _subscription != null;

  /// Why the GPS cannot be read, when it cannot.
  GpsAccess? get access => _access;

  bool get blocked => _wanted && _access != null && !_access!.isGranted;

  GpsReading? get lastFix => _lastFix;

  DateTime? get lastSentAt => _lastSentAt;

  LocationAck? get lastAck => _lastAck;

  /// Readings waiting for the connection to come back.
  int get pending => _buffer.length;

  /// The last send failed for lack of a connection.
  bool get offline => _offline;

  /// The phone reports mock (fake) locations.
  bool get mocked => _mocked;

  /// The current GPS reading was too inaccurate to send.
  bool get weakSignal => (_lastFix?.accuracy ?? 0) > maxAccuracy;

  /// Every reading, for the map.
  Stream<GpsReading> get fixes => _fixes.stream;

  /// Starts or stops the GPS. [title] and [text] go in the notification
  /// that keeps tracking alive in the background.
  Future<void> want(
    bool value, {
    String title = 'You are online',
    String text = 'Sharing your location with the restaurant.',
  }) async {
    final textChanged = title != _title || text != _text;
    _title = title;
    _text = text;
    if (value == _wanted && !(value && textChanged && running)) {
      if (value && !running) await _start();
      return;
    }
    _wanted = value;
    if (!value) {
      _stop();
      // What was buffered is still worth sending (a delivery's last metres).
      unawaited(flush());
      _notify();
      return;
    }
    // A new notification text needs the service restarted.
    if (running) _stop();
    await _start();
  }

  /// Asks for location access again (after the partner fixed a problem).
  Future<void> retry() async {
    if (!_wanted || running) return;
    await _start();
  }

  Future<bool> openSettings() async {
    final access = _access;
    return access != null && await _gps.openSettings(access);
  }

  Future<void> _start() async {
    _access = await _gps.ensureAccess();
    if (_disposed) return;
    if (!_wanted || !_access!.isGranted || running) {
      _notify();
      return;
    }
    _subscription = _gps
        .watch(title: _title, text: _text)
        .listen(
          _onReading,
          onError: (Object error) {
            if (kDebugMode) debugPrint('GPS stream error: $error');
            // Location turned off, or the service was stopped.
            _subscription?.cancel();
            _subscription = null;
            _access = GpsAccess.serviceOff;
            _notify();
          },
        );
    _notify();
  }

  /// Not awaited: the platform stream lets go of its listener at once, so a
  /// new [PartnerGps.watch] can start straight away.
  void _stop() {
    final subscription = _subscription;
    _subscription = null;
    unawaited(subscription?.cancel());
  }

  void _onReading(GpsReading reading) {
    _lastFix = reading;
    _mocked = reading.mocked;
    if (!_fixes.isClosed) _fixes.add(reading);
    if (!reading.mocked && reading.accuracy <= maxAccuracy) {
      _buffer.add(reading);
      if (_buffer.length > maxBuffered) {
        _buffer.removeRange(0, _buffer.length - maxBuffered);
      }
    }
    final last = _lastSentAt;
    final due =
        last == null ||
        _clock().difference(last) >= Duration(seconds: _interval);
    if (due) unawaited(flush());
    _notify();
  }

  /// Sends what is buffered: live first, REST when that is not connected.
  Future<void> flush() async {
    if (_sending || _buffer.isEmpty) return;
    _sending = true;
    try {
      final cutoff = _clock().subtract(maxAge);
      _buffer.removeWhere((r) => r.recordedAt.isBefore(cutoff));
      while (_buffer.isNotEmpty) {
        final batch = _buffer.take(batchSize).toList();
        final ack = await _send(batch);
        if (ack == null) return;
        _buffer.removeRange(0, batch.length);
        _lastAck = ack;
        _lastSentAt = _clock();
        _interval = ack.nextInterval.clamp(2, 120);
        _offline = false;
      }
    } finally {
      _sending = false;
      _notify();
    }
  }

  Future<LocationAck?> _send(List<GpsReading> batch) async {
    final live = await _live(batch);
    if (live != null) return live;
    try {
      return await _rest(batch);
    } on ApiException catch (error) {
      if (error.isOffline || error.status >= 500) {
        _offline = true;
        return null;
      }
      // Refused outright (e.g. the account was deactivated): these readings
      // will never be accepted, so they are dropped.
      if (kDebugMode) debugPrint('Positions refused: ${error.message}');
      _buffer.removeRange(0, batch.length);
      _lastSentAt = _clock();
      return null;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _wanted = false;
    _stop();
    unawaited(_fixes.close());
    super.dispose();
  }
}
