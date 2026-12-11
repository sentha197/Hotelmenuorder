import 'dart:math' as math;

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';

/// What a pin on a delivery map stands for.
enum MapPinKind {
  restaurant,
  destination,

  /// The partner of the delivery on screen.
  partner,

  /// A partner on the staff map: free, on a delivery, or offline.
  partnerFree,
  partnerBusy,
  partnerOffline,

  /// The point being chosen (address picker).
  chosen,
}

class MapPin {
  const MapPin({
    required this.id,
    required this.point,
    required this.kind,
    this.label,
    this.heading,
    this.stale = false,
    this.onTap,
  });

  final String id;
  final LatLngPoint point;
  final MapPinKind kind;
  final String? label;

  /// Degrees clockwise from north (partners).
  final double? heading;

  /// No recent position: drawn faded.
  final bool stale;
  final VoidCallback? onTap;

  bool get isPartner =>
      kind == MapPinKind.partner ||
      kind == MapPinKind.partnerFree ||
      kind == MapPinKind.partnerBusy ||
      kind == MapPinKind.partnerOffline;

  MapPin at(LatLngPoint value, {double? heading}) => MapPin(
    id: id,
    point: value,
    kind: kind,
    label: label,
    heading: heading ?? this.heading,
    stale: stale,
    onTap: onTap,
  );

  IconData get icon => switch (kind) {
    MapPinKind.restaurant => Icons.storefront_rounded,
    MapPinKind.destination => Icons.home_rounded,
    MapPinKind.chosen => Icons.location_on_rounded,
    _ => Icons.two_wheeler_rounded,
  };

  Color get color => switch (kind) {
    MapPinKind.restaurant => AppColors.primary,
    MapPinKind.destination => AppColors.info,
    MapPinKind.chosen => AppColors.primary,
    MapPinKind.partner || MapPinKind.partnerFree => AppColors.success,
    MapPinKind.partnerBusy => AppColors.vibrantOrange,
    MapPinKind.partnerOffline => AppColors.textMuted,
  };
}

/// The delivery drawn without a map: the same live positions and route on
/// a plain canvas, scaled to fit. Used when no Google Maps key is set (and
/// in tests). Streets are not drawn, so a distance bar says the scale.
class SchematicMap extends StatelessWidget {
  const SchematicMap({
    super.key,
    required this.pins,
    this.route = const [],
    this.straightLine,
    this.padding = const EdgeInsets.all(48),
    this.onTapPoint,
    this.minSpanMeters = 600,
  });

  final List<MapPin> pins;

  /// The road route (decoded polyline), drawn solid.
  final List<LatLngPoint> route;

  /// Drawn dashed when there is no road route: an estimate between two
  /// points, not the way to go.
  final (LatLngPoint, LatLngPoint)? straightLine;
  final EdgeInsets padding;

  /// Tapping the canvas picks that point (address picker without a map).
  final ValueChanged<LatLngPoint>? onTapPoint;

  /// The smallest area shown, so two close points are not drawn on top of
  /// each other at a huge scale.
  final double minSpanMeters;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 360,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 320,
        );
        final points = [
          for (final p in pins) p.point,
          ...route,
          if (straightLine != null) ...[straightLine!.$1, straightLine!.$2],
        ];
        final projection = SchematicProjection.fit(
          points,
          size,
          padding,
          minSpanMeters: minSpanMeters,
        );
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: onTapPoint == null
              ? null
              : (details) =>
                    onTapPoint!(projection.unproject(details.localPosition)),
          child: ClipRect(
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _SchematicPainter(
                      projection: projection,
                      route: route,
                      straightLine: straightLine,
                    ),
                  ),
                ),
                for (final pin in pins)
                  _positioned(projection.project(pin.point), pin),
                Positioned(
                  left: AppSpacing.md,
                  bottom: AppSpacing.md,
                  child: _ScaleBar(metersPerPixel: projection.metersPerPixel),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _positioned(Offset at, MapPin pin) {
    const size = 40.0;
    return Positioned(
      left: at.dx - size / 2,
      top: at.dy - size / 2,
      width: size,
      height: size,
      child: Semantics(
        label: pin.label ?? pin.kind.name,
        child: GestureDetector(
          onTap: pin.onTap,
          child: MapPinBadge(pin: pin, size: size),
        ),
      ),
    );
  }
}

/// A round badge for a pin (also painted into Google Maps markers).
class MapPinBadge extends StatelessWidget {
  const MapPinBadge({super.key, required this.pin, this.size = 40});

  final MapPin pin;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = pin.color;
    Widget icon = Icon(pin.icon, color: Colors.white, size: size * 0.55);
    final heading = pin.heading;
    return Opacity(
      opacity: pin.stale ? 0.5 : 1,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (pin.isPartner && heading != null)
            Transform.rotate(
              angle: heading * math.pi / 180,
              child: CustomPaint(
                size: Size.square(size * 1.3),
                painter: _HeadingPainter(color),
              ),
            ),
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.35),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: icon,
          ),
        ],
      ),
    );
  }
}

class _HeadingPainter extends CustomPainter {
  _HeadingPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final path = Path()
      ..moveTo(c.dx, 0)
      ..lineTo(c.dx - size.width * 0.14, size.height * 0.2)
      ..lineTo(c.dx + size.width * 0.14, size.height * 0.2)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_HeadingPainter old) => old.color != color;
}

/// Equirectangular projection of a small area onto a canvas (accurate to a
/// fraction of a percent over a city).
class SchematicProjection {
  SchematicProjection._(
    this.center,
    this.metersPerPixel,
    this.size,
    this._cosLat,
  );

  factory SchematicProjection.fit(
    List<LatLngPoint> points,
    Size size,
    EdgeInsets padding, {
    double minSpanMeters = 600,
  }) {
    if (points.isEmpty) {
      return SchematicProjection._(
        const LatLngPoint(0, 0),
        minSpanMeters / math.max(1, size.shortestSide),
        size,
        1,
      );
    }
    var minLat = points.first.latitude, maxLat = minLat;
    var minLng = points.first.longitude, maxLng = minLng;
    for (final p in points) {
      minLat = math.min(minLat, p.latitude);
      maxLat = math.max(maxLat, p.latitude);
      minLng = math.min(minLng, p.longitude);
      maxLng = math.max(maxLng, p.longitude);
    }
    final center = LatLngPoint((minLat + maxLat) / 2, (minLng + maxLng) / 2);
    final cosLat = math.cos(center.latitude * math.pi / 180);
    final heightM = (maxLat - minLat) * _metersPerDegree;
    final widthM = (maxLng - minLng) * _metersPerDegree * cosLat;
    final usableW = math.max(1.0, size.width - padding.horizontal);
    final usableH = math.max(1.0, size.height - padding.vertical);
    final mpp = math.max(
      math.max(widthM / usableW, heightM / usableH),
      minSpanMeters / math.max(1.0, math.min(usableW, usableH)),
    );
    return SchematicProjection._(center, mpp, size, cosLat);
  }

  static const _metersPerDegree = 111320.0;

  final LatLngPoint center;
  final double metersPerPixel;
  final Size size;
  final double _cosLat;

  Offset project(LatLngPoint p) {
    final dx = (p.longitude - center.longitude) * _metersPerDegree * _cosLat;
    final dy = (p.latitude - center.latitude) * _metersPerDegree;
    return Offset(
      size.width / 2 + dx / metersPerPixel,
      size.height / 2 - dy / metersPerPixel,
    );
  }

  LatLngPoint unproject(Offset o) {
    final dx = (o.dx - size.width / 2) * metersPerPixel;
    final dy = (size.height / 2 - o.dy) * metersPerPixel;
    return LatLngPoint(
      center.latitude + dy / _metersPerDegree,
      center.longitude + dx / (_metersPerDegree * _cosLat),
    );
  }
}

class _SchematicPainter extends CustomPainter {
  _SchematicPainter({
    required this.projection,
    required this.route,
    required this.straightLine,
  });

  final SchematicProjection projection;
  final List<LatLngPoint> route;
  final (LatLngPoint, LatLngPoint)? straightLine;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.softWhite);
    // A light grid every ~100 m-ish, rounded to a tidy step.
    final grid = Paint()
      ..color = AppColors.border
      ..strokeWidth = 1;
    final step = _niceStep(projection.metersPerPixel * 80);
    final stepPx = step / projection.metersPerPixel;
    if (stepPx > 12) {
      for (var x = (size.width / 2) % stepPx; x < size.width; x += stepPx) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
      }
      for (var y = (size.height / 2) % stepPx; y < size.height; y += stepPx) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
      }
    }
    if (route.length >= 2) {
      final path = Path();
      final first = projection.project(route.first);
      path.moveTo(first.dx, first.dy);
      for (final p in route.skip(1)) {
        final o = projection.project(p);
        path.lineTo(o.dx, o.dy);
      }
      canvas
        ..drawPath(
          path,
          Paint()
            ..color = AppColors.primary.withValues(alpha: 0.25)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 9
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        )
        ..drawPath(
          path,
          Paint()
            ..color = AppColors.primary
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
    } else if (straightLine != null) {
      _dashed(
        canvas,
        projection.project(straightLine!.$1),
        projection.project(straightLine!.$2),
      );
    }
  }

  void _dashed(Canvas canvas, Offset a, Offset b) {
    final paint = Paint()
      ..color = AppColors.textSecondary
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final length = (b - a).distance;
    if (length < 1) return;
    final dir = (b - a) / length;
    for (var d = 0.0; d < length; d += 14) {
      canvas.drawLine(a + dir * d, a + dir * math.min(length, d + 7), paint);
    }
  }

  @override
  bool shouldRepaint(_SchematicPainter old) =>
      old.projection.center != projection.center ||
      old.projection.metersPerPixel != projection.metersPerPixel ||
      old.projection.size != projection.size ||
      old.route != route ||
      old.straightLine != straightLine;
}

double _niceStep(double meters) {
  if (meters <= 0) return 100;
  final exp = math.pow(10, (math.log(meters) / math.ln10).floor()).toDouble();
  final f = meters / exp;
  final nice = f < 1.5
      ? 1
      : f < 3.5
      ? 2
      : f < 7.5
      ? 5
      : 10;
  return nice * exp;
}

class _ScaleBar extends StatelessWidget {
  const _ScaleBar({required this.metersPerPixel});

  final double metersPerPixel;

  @override
  Widget build(BuildContext context) {
    final meters = _niceStep(metersPerPixel * 70);
    final width = meters / metersPerPixel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          formatDistance(meters),
          style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
        ),
        Container(
          width: width,
          height: 4,
          decoration: const BoxDecoration(
            border: Border(
              left: BorderSide(color: AppColors.textSecondary, width: 1.5),
              right: BorderSide(color: AppColors.textSecondary, width: 1.5),
              bottom: BorderSide(color: AppColors.textSecondary, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }
}
