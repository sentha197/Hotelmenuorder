import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery/services/partner_gps.dart';
import 'package:dineqr_delivery/state/location_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  late DateTime now;
  late FakeGps gps;
  late List<List<GpsReading>> live;
  late List<List<GpsReading>> rest;
  LocationAck? liveAck;
  Object? restError;

  LocationTracker tracker() => LocationTracker(
    gps: gps,
    clock: () => now,
    live: (points) async {
      live.add(points);
      return liveAck;
    },
    rest: (points) async {
      final error = restError;
      if (error != null) throw error;
      rest.add(points);
      return LocationAck(
        accepted: points.length,
        rejected: 0,
        nextInterval: 10,
      );
    },
  );

  setUp(() {
    now = DateTime.utc(2026, 12, 11, 12);
    gps = FakeGps();
    live = [];
    rest = [];
    liveAck = null;
    restError = null;
  });

  GpsReading at(int seconds, {bool mocked = false, double accuracy = 8}) =>
      reading(
        13.04 + seconds / 100000,
        80.24,
        at: now,
        mocked: mocked,
        accuracy: accuracy,
      );

  test(
    'sends the first reading at once, then as often as the server asks',
    () async {
      final t = tracker();
      await t.want(true);
      expect(t.running, isTrue);

      gps.emit(at(0));
      await pumpEventQueue();
      // Not connected live: sent over REST.
      expect(live, hasLength(1));
      expect(rest.single, hasLength(1));

      now = now.add(const Duration(seconds: 4));
      gps.emit(at(4));
      await pumpEventQueue();
      expect(rest, hasLength(1), reason: 'the server asked for every 10 s');

      now = now.add(const Duration(seconds: 7));
      gps.emit(at(11));
      await pumpEventQueue();
      expect(rest, hasLength(2));
      expect(rest.last, hasLength(2), reason: 'the held reading goes too');

      // Connected live: REST is not used.
      liveAck = const LocationAck(accepted: 1, rejected: 0, nextInterval: 4);
      now = now.add(const Duration(seconds: 11));
      gps.emit(at(22));
      await pumpEventQueue();
      expect(rest, hasLength(2));
      expect(t.lastAck!.nextInterval, 4);
      t.dispose();
    },
  );

  test('keeps readings while offline and sends them when back', () async {
    final t = tracker();
    await t.want(true);
    restError = const ApiException.network();
    gps.emit(at(0));
    await pumpEventQueue();
    expect(t.offline, isTrue);
    expect(t.pending, 1);

    now = now.add(const Duration(seconds: 15));
    gps.emit(at(15));
    await pumpEventQueue();
    expect(t.pending, 2);

    restError = null;
    now = now.add(const Duration(seconds: 15));
    gps.emit(at(30));
    await pumpEventQueue();
    expect(t.offline, isFalse);
    expect(t.pending, 0);
    expect(rest.single, hasLength(3));
    t.dispose();
  });

  test('drops readings the server would refuse', () async {
    final t = tracker();
    await t.want(true);
    restError = const ApiException.network();
    gps.emit(at(0));
    await pumpEventQueue();
    expect(t.pending, 1);

    // Mock locations and inaccurate fixes are never sent.
    gps.emit(at(1, mocked: true));
    gps.emit(at(2, accuracy: 400));
    await pumpEventQueue();
    expect(t.mocked, isFalse, reason: 'the last reading was real');
    expect(t.weakSignal, isTrue);
    expect(t.pending, 1);

    // Readings older than the server accepts are dropped before sending.
    restError = null;
    now = now.add(const Duration(minutes: 40));
    await t.flush();
    expect(rest, isEmpty);
    expect(t.pending, 0);
    t.dispose();
  });

  test('a refused permission blocks tracking until it is fixed', () async {
    gps.access = GpsAccess.denied;
    final t = tracker();
    await t.want(true);
    expect(t.running, isFalse);
    expect(t.blocked, isTrue);
    expect(t.access!.problem, contains('Allow location'));

    gps.access = GpsAccess.granted;
    await t.retry();
    expect(t.running, isTrue);
    expect(t.blocked, isFalse);

    await t.want(false);
    expect(t.running, isFalse);
    expect(gps.watching, isFalse);
    t.dispose();
  });

  test('a new notification text restarts the service with it', () async {
    final t = tracker();
    await t.want(true, title: 'You are online');
    await t.want(true, title: 'Delivering order #OD1');
    expect(gps.watchTitles, ['You are online', 'Delivering order #OD1']);
    expect(t.running, isTrue);
    t.dispose();
  });
}
