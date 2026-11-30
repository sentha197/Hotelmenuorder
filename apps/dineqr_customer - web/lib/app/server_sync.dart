import 'dart:async';
import 'dart:math' as math;

import 'package:dineqr_core/dineqr_core.dart';
import 'package:flutter/widgets.dart';

/// Brings the restaurant's settings and menu up to date from the server
/// without holding up the app.
///
/// The app opens on the copies kept from the last visit (when there are
/// any) and this replaces them as soon as the server answers. A hosted
/// server that was idle can take a minute to wake, or the guest may be
/// offline, so a failed attempt is retried after [backoff] (growing, at
/// most [maxAttempts] in a row: about two minutes, a cold start's length),
/// and again whenever the connection comes back or the app returns to the
/// foreground. Beyond that, [LiveUpdates] re-reads everything every 30
/// seconds while it has no live connection.
///
/// The server still checks every order (prices, tables, takeaway), so a
/// kept copy can be out of date but never lets a wrong order through.
class ServerSync {
  ServerSync({
    required this.settings,
    required this.catalog,
    Stream<bool>? connectivity,
    this.backoff = defaultBackoff,
    this.maxAttempts = 6,
  }) {
    _connection = connectivity?.listen((online) {
      if (online) retryNow();
    });
    _lifecycle = AppLifecycleListener(onResume: retryNow);
  }

  /// Waits between failed attempts; the last one repeats.
  static const defaultBackoff = [
    Duration(seconds: 3),
    Duration(seconds: 8),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  final SettingsController settings;
  final CatalogController catalog;
  final List<Duration> backoff;
  final int maxAttempts;

  StreamSubscription<bool>? _connection;
  AppLifecycleListener? _lifecycle;
  Timer? _retry;
  Future<void>? _settingsRead;
  bool _running = false;
  bool _disposed = false;
  int _failures = 0;

  /// Whether both the settings and the menu were read from the server in
  /// this run.
  bool get isUpToDate =>
      settings.source == DataSource.fresh && catalog.source == DataSource.fresh;

  /// Reads the restaurant's settings and tables from the server; callers
  /// arriving while a read is under way share it. Throws [ApiException]
  /// when the server cannot be reached.
  Future<void> ensureSettings() => _settingsRead ??= settings
      .load()
      .whenComplete(() => _settingsRead = null);

  /// Starts bringing the data up to date (does nothing once it is).
  void start() => unawaited(_attempt());

  /// Tries again now (connection back, app resumed, or the guest asked),
  /// with the retry budget restored.
  void retryNow() {
    if (_disposed || isUpToDate) return;
    _failures = 0;
    _retry?.cancel();
    unawaited(_attempt());
  }

  Future<void> _attempt() async {
    if (_disposed || _running || isUpToDate) return;
    _running = true;
    _retry?.cancel();
    try {
      if (settings.source != DataSource.fresh) await ensureSettings();
    } on Object catch (error) {
      debugPrint('Restaurant settings not refreshed yet: $error');
    }
    try {
      // Never throws: a failure keeps the menu on screen (or its error).
      if (catalog.source != DataSource.fresh) await catalog.load(force: true);
    } finally {
      _running = false;
    }
    if (_disposed || isUpToDate) {
      _failures = 0;
      return;
    }
    if (_failures >= maxAttempts) return; // until connection/resume
    final wait = backoff[math.min(_failures, backoff.length - 1)];
    _failures++;
    _retry = Timer(wait, () => unawaited(_attempt()));
  }

  /// Safe to call more than once.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _retry?.cancel();
    unawaited(_connection?.cancel());
    _lifecycle?.dispose();
  }
}
