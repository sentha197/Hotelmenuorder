import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'schematic_map.dart';

/// Whether Google Maps can be shown. The key comes from
/// `--dart-define=GOOGLE_MAPS_API_KEY=...`, which the Android build also
/// writes into the manifest (see each app's build.gradle.kts). iOS needs it
/// in the native project as well, and the web its script, so those use the
/// plain drawing ([SchematicMap]) unless [overrideSupported] says otherwise.
abstract final class DeliveryMaps {
  static const apiKey = String.fromEnvironment('GOOGLE_MAPS_API_KEY');

  /// Tests and apps that load the Maps script themselves set this.
  static bool? overrideSupported;

  static bool get supported =>
      overrideSupported ??
      (apiKey.isNotEmpty &&
          !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android);
}

LatLng _ll(LatLngPoint p) => LatLng(p.latitude, p.longitude);

/// A live delivery map: pins (restaurant, destination, partners) and the
/// route. Partner pins glide to each new position instead of jumping, and
/// the camera keeps every pin in view until the person moves the map
/// themself (then a button brings it back).
class DeliveryMap extends StatefulWidget {
  const DeliveryMap({
    super.key,
    required this.pins,
    this.route = const [],
    this.straightLine,
    this.padding = const EdgeInsets.fromLTRB(48, 48, 48, 48),
    this.followPinId,
    this.onTapPoint,
  });

  final List<MapPin> pins;
  final List<LatLngPoint> route;

  /// Dashed when there is no road route (an estimate).
  final (LatLngPoint, LatLngPoint)? straightLine;

  /// Room kept clear around the pins (e.g. under a bottom sheet).
  final EdgeInsets padding;

  /// Keep this pin in view as it moves (the partner).
  final String? followPinId;
  final ValueChanged<LatLngPoint>? onTapPoint;

  @override
  State<DeliveryMap> createState() => _DeliveryMapState();
}

class _DeliveryMapState extends State<DeliveryMap>
    with SingleTickerProviderStateMixin {
  late final AnimationController _glide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..addListener(_onGlide);

  /// Where each moving pin starts and ends its glide.
  final _from = <String, LatLngPoint>{};
  final _to = <String, LatLngPoint>{};
  double _lastTick = 0;

  GoogleMapController? _map;
  bool _userMoved = false;
  bool _programmatic = false;

  @override
  void initState() {
    super.initState();
    for (final pin in widget.pins) {
      _from[pin.id] = pin.point;
      _to[pin.id] = pin.point;
    }
  }

  @override
  void didUpdateWidget(DeliveryMap old) {
    super.didUpdateWidget(old);
    var moved = false;
    final ids = <String>{};
    for (final pin in widget.pins) {
      ids.add(pin.id);
      final target = _to[pin.id];
      if (target == null) {
        _from[pin.id] = pin.point;
        _to[pin.id] = pin.point;
      } else if (target != pin.point) {
        // Start from wherever the marker is drawn right now.
        _from[pin.id] = _current(pin.id) ?? target;
        _to[pin.id] = pin.point;
        // A jump of kilometres (first fix after a gap) is not animated.
        if (_from[pin.id]!.distanceTo(pin.point) > 2000) {
          _from[pin.id] = pin.point;
        }
        moved = true;
      }
    }
    _from.removeWhere((id, _) => !ids.contains(id));
    _to.removeWhere((id, _) => !ids.contains(id));
    if (moved) {
      _lastTick = 0;
      _glide.forward(from: 0);
    }
    if (!_userMoved) unawaited(_fit());
  }

  LatLngPoint? _current(String id) {
    final from = _from[id], to = _to[id];
    if (from == null || to == null) return null;
    final t = Curves.easeInOut.transform(_glide.value);
    return from.lerp(to, _glide.isAnimating ? t : 1);
  }

  void _onGlide() {
    // The platform map needs no more than ~20 updates a second.
    if (DeliveryMaps.supported &&
        _glide.value - _lastTick < 0.05 &&
        _glide.value < 1) {
      return;
    }
    _lastTick = _glide.value;
    setState(() {});
    final follow = widget.followPinId;
    if (follow != null && !_userMoved && _glide.value >= 1) unawaited(_fit());
  }

  List<MapPin> get _drawnPins => [
    for (final pin in widget.pins) pin.at(_current(pin.id) ?? pin.point),
  ];

  Future<void> _fit() async {
    final map = _map;
    if (map == null) return;
    final points = [for (final p in widget.pins) p.point, ...widget.route];
    if (points.isEmpty) return;
    _programmatic = true;
    try {
      if (points.length == 1) {
        await map.animateCamera(
          CameraUpdate.newLatLngZoom(_ll(points.first), 16),
        );
      } else {
        var s = points.first.latitude, n = s;
        var w = points.first.longitude, e = w;
        for (final p in points) {
          s = math.min(s, p.latitude);
          n = math.max(n, p.latitude);
          w = math.min(w, p.longitude);
          e = math.max(e, p.longitude);
        }
        // Keep at least ~300 m in view so the map does not zoom to street
        // level when the partner is at the door.
        const minSpan = 0.003;
        if (n - s < minSpan) {
          final mid = (n + s) / 2;
          s = mid - minSpan / 2;
          n = mid + minSpan / 2;
        }
        if (e - w < minSpan) {
          final mid = (e + w) / 2;
          w = mid - minSpan / 2;
          e = mid + minSpan / 2;
        }
        await map.animateCamera(
          CameraUpdate.newLatLngBounds(
            LatLngBounds(southwest: LatLng(s, w), northeast: LatLng(n, e)),
            widget.padding.horizontal / 2 + 16,
          ),
        );
      }
    } on Object {
      // The map was disposed or not laid out yet; the next update retries.
    } finally {
      _programmatic = false;
    }
  }

  @override
  void dispose() {
    _glide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pins = _drawnPins;
    if (!DeliveryMaps.supported) {
      return SchematicMap(
        pins: pins,
        route: widget.route,
        straightLine: widget.straightLine,
        padding: widget.padding,
        onTapPoint: widget.onTapPoint,
      );
    }
    return Stack(
      children: [
        FutureBuilder<Set<Marker>>(
          future: _markers(pins),
          builder: (context, snapshot) {
            final first = widget.pins.isEmpty
                ? const LatLngPoint(20.5937, 78.9629)
                : widget.pins.first.point;
            return GoogleMap(
              initialCameraPosition: CameraPosition(
                target: _ll(first),
                zoom: widget.pins.isEmpty ? 4 : 15,
              ),
              padding: widget.padding,
              onMapCreated: (controller) {
                _map = controller;
                unawaited(_fit());
              },
              onCameraMoveStarted: () {
                if (!_programmatic) setState(() => _userMoved = true);
              },
              onTap: widget.onTapPoint == null
                  ? null
                  : (p) => widget.onTapPoint!(
                      LatLngPoint(p.latitude, p.longitude),
                    ),
              myLocationButtonEnabled: false,
              zoomControlsEnabled: false,
              mapToolbarEnabled: false,
              compassEnabled: false,
              gestureRecognizers: {
                Factory<OneSequenceGestureRecognizer>(
                  EagerGestureRecognizer.new,
                ),
              },
              markers: snapshot.data ?? const {},
              polylines: {
                if (widget.route.length >= 2) ...{
                  Polyline(
                    polylineId: const PolylineId('route-casing'),
                    points: [for (final p in widget.route) _ll(p)],
                    color: AppColors.primary.withValues(alpha: 0.25),
                    width: 10,
                    zIndex: 1,
                  ),
                  Polyline(
                    polylineId: const PolylineId('route'),
                    points: [for (final p in widget.route) _ll(p)],
                    color: AppColors.primary,
                    width: 5,
                    zIndex: 2,
                  ),
                } else if (widget.straightLine != null)
                  Polyline(
                    polylineId: const PolylineId('estimate'),
                    points: [
                      _ll(widget.straightLine!.$1),
                      _ll(widget.straightLine!.$2),
                    ],
                    color: AppColors.textSecondary,
                    width: 3,
                    patterns: [PatternItem.dash(18), PatternItem.gap(12)],
                  ),
              },
            );
          },
        ),
        if (_userMoved)
          Positioned(
            right: AppSpacing.md,
            top: widget.padding.top / 2 + AppSpacing.md,
            child: Material(
              color: Colors.white,
              shape: const CircleBorder(),
              elevation: 3,
              child: IconButton(
                tooltip: 'Show the whole delivery',
                icon: const Icon(Icons.center_focus_strong_rounded),
                color: AppColors.primary,
                onPressed: () {
                  setState(() => _userMoved = false);
                  unawaited(_fit());
                },
              ),
            ),
          ),
      ],
    );
  }

  Future<Set<Marker>> _markers(List<MapPin> pins) async => {
    for (final pin in pins)
      Marker(
        markerId: MarkerId(pin.id),
        position: _ll(pin.point),
        icon: await _MarkerIcons.of(pin),
        anchor: const Offset(0.5, 0.5),
        flat: pin.isPartner,
        rotation: 0,
        alpha: pin.stale ? 0.5 : 1,
        zIndexInt: pin.isPartner ? 3 : 2,
        infoWindow: pin.label == null
            ? InfoWindow.noText
            : InfoWindow(title: pin.label),
        onTap: pin.onTap,
      ),
  };
}

/// Marker bitmaps drawn from the same badge colours and icons as the plain
/// map, made once per kind.
abstract final class _MarkerIcons {
  static final _cache = <MapPinKind, Future<BitmapDescriptor>>{};

  static Future<BitmapDescriptor> of(MapPin pin) =>
      _cache[pin.kind] ??= _draw(pin);

  static Future<BitmapDescriptor> _draw(MapPin pin) async {
    try {
      const logical = 40.0;
      const ratio = 3.0;
      const px = logical * ratio;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final center = const Offset(px / 2, px / 2);
      canvas
        ..drawCircle(
          center + const Offset(0, 4),
          px / 2 - 6,
          Paint()
            ..color = Colors.black26
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        )
        ..drawCircle(center, px / 2 - 6, Paint()..color = Colors.white)
        ..drawCircle(center, px / 2 - 15, Paint()..color = pin.color);
      final icon = pin.icon;
      final text = TextPainter(
        text: TextSpan(
          text: String.fromCharCode(icon.codePoint),
          style: TextStyle(
            fontSize: px * 0.48,
            fontFamily: icon.fontFamily,
            package: icon.fontPackage,
            color: Colors.white,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, center - Offset(text.width / 2, text.height / 2));
      final image = await recorder.endRecording().toImage(
        px.toInt(),
        px.toInt(),
      );
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      return BitmapDescriptor.bytes(
        bytes!.buffer.asUint8List(),
        imagePixelRatio: ratio,
      );
    } on Object {
      return BitmapDescriptor.defaultMarker;
    }
  }
}
