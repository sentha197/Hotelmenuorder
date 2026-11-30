import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'key_value_store.dart';

/// Where the data a controller holds came from.
enum DataSource {
  /// Nothing yet.
  none,

  /// A copy kept on the device from an earlier start ([SnapshotCache]).
  /// Shown so the app opens at once, and replaced as soon as the server
  /// answers. The server still checks every order against its own data.
  cached,

  /// Read from the server (or the offline demo's local data) in this run.
  fresh,
}

/// The last copy of some server data, kept on the device so the next start
/// can show it at once instead of waiting for the server (a hosted server
/// that was idle can take a minute to wake).
///
/// A copy is only used when it is from the same [scope] (the server's
/// address), no older than [maxAge] and in this [formatVersion]; anything
/// else (or anything unreadable) reads as null and is removed, so a bad copy
/// can never stop the app from starting.
class SnapshotCache {
  SnapshotCache(
    this._store,
    this.key, {
    required this.scope,
    required this.maxAge,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Bump when the stored shape changes; older copies are then ignored.
  static const formatVersion = 1;

  final KeyValueStore _store;
  final String key;

  /// Which server the data belongs to.
  final String scope;
  final Duration maxAge;
  final DateTime Function() _clock;

  /// The stored data and when it was saved, or null.
  ({Object? data, DateTime savedAt})? read() {
    final raw = _store.read(key);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = DateTime.parse(json['savedAt'] as String);
      final age = _clock().difference(savedAt);
      // A clock that moved backwards (or a copy from the future) proves
      // nothing about its age.
      final current =
          json['v'] == formatVersion &&
          json['scope'] == scope &&
          age >= const Duration(minutes: -5) &&
          age <= maxAge;
      if (current) return (data: json['data'], savedAt: savedAt);
    } on Object catch (error) {
      debugPrint('Ignoring an unreadable copy of $key: $error');
    }
    unawaited(clear());
    return null;
  }

  /// The same data is saved again at most this often (only to renew its
  /// age): apps re-read the server every 30 seconds while they have no live
  /// connection, and rewriting unchanged data each time is wasted storage
  /// work.
  static const unchangedRewriteAfter = Duration(hours: 1);

  String? _lastJson;
  DateTime? _lastSavedAt;

  /// Saves [data] (JSON-encodable). A failed write is only logged: the copy
  /// is a convenience, never needed for correctness.
  Future<void> write(Object? data) async {
    try {
      final json = jsonEncode(data);
      final now = _clock();
      final last = _lastSavedAt;
      if (json == _lastJson &&
          last != null &&
          now.difference(last) < unchangedRewriteAfter) {
        return;
      }
      await _store.write(
        key,
        jsonEncode({
          'v': formatVersion,
          'scope': scope,
          'savedAt': now.toUtc().toIso8601String(),
          'data': jsonDecode(json),
        }),
      );
      _lastJson = json;
      _lastSavedAt = now;
    } on Object catch (error) {
      debugPrint('Could not keep a copy of $key: $error');
    }
  }

  Future<void> clear() async {
    _lastJson = null;
    _lastSavedAt = null;
    try {
      await _store.delete(key);
    } on Object {
      // Nothing to do: the next write replaces it.
    }
  }
}
