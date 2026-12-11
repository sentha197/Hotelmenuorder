import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'delivery_map.dart';
import 'schematic_map.dart';

/// Where the order goes, as a point: the phone's current location, moved
/// on the map when there is one (drag the map under the pin). Without a
/// Google Maps key only the current location can be used, since a plain
/// drawing has no streets to aim at.
class DeliveryLocationPicker extends StatefulWidget {
  const DeliveryLocationPicker({
    super.key,
    required this.onChanged,
    this.initial,
    this.restaurant,
    this.maxDistance,
    this.locations = const GeolocatorLocationProvider(),
    this.height = 260,
    this.hint,
    this.pointLabel = 'Delivery location',
  });

  final ValueChanged<LatLngPoint?> onChanged;
  final LatLngPoint? initial;

  /// Shown on the map, and used to warn about addresses out of range (the
  /// server checks it again).
  final LatLngPoint? restaurant;
  final int? maxDistance;
  final LocationProvider locations;
  final double height;

  /// Shown before a point is chosen (the default speaks of a delivery
  /// address).
  final String? hint;

  /// The chosen point's name on the map.
  final String pointLabel;

  @override
  State<DeliveryLocationPicker> createState() => _DeliveryLocationPickerState();
}

class _DeliveryLocationPickerState extends State<DeliveryLocationPicker> {
  LatLngPoint? _point;
  LatLngPoint? _moving;
  GoogleMapController? _map;
  bool _locating = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _point = widget.initial;
  }

  Future<void> _useCurrent() async {
    setState(() {
      _locating = true;
      _problem = null;
    });
    final reading = await widget.locations.current();
    if (!mounted) return;
    final position = reading.position;
    if (position == null) {
      setState(() {
        _locating = false;
        _problem = switch (reading.failure) {
          LocationFailure.permissionDenied =>
            'Allow location access to use your current location.',
          LocationFailure.permissionDeniedForever =>
            'Location access is off for this app. Turn it on in the phone '
                'settings.',
          LocationFailure.serviceDisabled => 'Turn on location (GPS) first.',
          _ => 'Your location could not be found. Try again outdoors.',
        };
      });
      return;
    }
    if (position.mocked) {
      setState(() {
        _locating = false;
        _problem = 'A mock location app is on. Turn it off to continue.';
      });
      return;
    }
    final point = LatLngPoint(position.latitude, position.longitude);
    setState(() => _locating = false);
    _set(point);
    await _map?.animateCamera(
      CameraUpdate.newLatLngZoom(LatLng(point.latitude, point.longitude), 17),
    );
  }

  void _set(LatLngPoint point) {
    setState(() {
      _point = point;
      _moving = null;
    });
    widget.onChanged(point);
  }

  @override
  Widget build(BuildContext context) {
    final point = _moving ?? _point;
    final restaurant = widget.restaurant;
    final distance = point == null || restaurant == null
        ? null
        : point.distanceTo(restaurant);
    final outside =
        distance != null &&
        widget.maxDistance != null &&
        widget.maxDistance! > 0 &&
        distance > widget.maxDistance!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: AppRadii.card,
          child: SizedBox(
            height: widget.height,
            child: DeliveryMaps.supported ? _googleMap() : _plainMap(point),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: Text(
                point == null
                    ? widget.hint != null
                          ? widget.hint!
                          : DeliveryMaps.supported
                          ? 'Move the map to put the pin on your door, or use '
                                'your current location.'
                          : 'Use your current location to set where we '
                                'deliver.'
                    : [
                        if (distance != null)
                          '${formatDistance(distance)} from the restaurant',
                        '${point.latitude.toStringAsFixed(5)}, '
                            '${point.longitude.toStringAsFixed(5)}',
                      ].join(' · '),
                style: AppTypography.caption.copyWith(
                  color: outside ? AppColors.error : AppColors.textSecondary,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _locating ? null : _useCurrent,
              icon: _locating
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.my_location_rounded, size: 18),
              label: const Text('Use current location'),
            ),
          ],
        ),
        if (outside)
          Text(
            'This is outside the delivery area (up to '
            '${formatDistance(widget.maxDistance!)} from the restaurant).',
            style: AppTypography.caption.copyWith(color: AppColors.error),
          ),
        if (_problem != null)
          Text(
            _problem!,
            style: AppTypography.caption.copyWith(color: AppColors.error),
          ),
      ],
    );
  }

  Widget _plainMap(LatLngPoint? point) {
    final restaurant = widget.restaurant;
    if (point == null && restaurant == null) {
      return const ColoredBox(
        color: AppColors.softWhite,
        child: Center(child: Icon(Icons.map_outlined, size: 48)),
      );
    }
    return SchematicMap(
      pins: [
        if (restaurant != null)
          MapPin(
            id: 'restaurant',
            point: restaurant,
            kind: MapPinKind.restaurant,
            label: 'Restaurant',
          ),
        if (point != null)
          MapPin(
            id: 'chosen',
            point: point,
            kind: MapPinKind.chosen,
            label: widget.pointLabel,
          ),
      ],
      straightLine: point != null && restaurant != null
          ? (restaurant, point)
          : null,
    );
  }

  Widget _googleMap() {
    final start =
        _point ?? widget.restaurant ?? const LatLngPoint(20.5937, 78.9629);
    return Stack(
      alignment: Alignment.center,
      children: [
        GoogleMap(
          initialCameraPosition: CameraPosition(
            target: LatLng(start.latitude, start.longitude),
            zoom: _point != null
                ? 17
                : widget.restaurant != null
                ? 14
                : 4,
          ),
          onMapCreated: (controller) => _map = controller,
          onCameraMove: (camera) => setState(
            () => _moving = LatLngPoint(
              camera.target.latitude,
              camera.target.longitude,
            ),
          ),
          onCameraIdle: () {
            final moving = _moving;
            if (moving != null) _set(moving);
          },
          myLocationButtonEnabled: false,
          zoomControlsEnabled: false,
          mapToolbarEnabled: false,
          gestureRecognizers: {
            Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
          },
          markers: {
            if (widget.restaurant != null)
              Marker(
                markerId: const MarkerId('restaurant'),
                position: LatLng(
                  widget.restaurant!.latitude,
                  widget.restaurant!.longitude,
                ),
                icon: BitmapDescriptor.defaultMarkerWithHue(
                  BitmapDescriptor.hueRed,
                ),
                infoWindow: const InfoWindow(title: 'Restaurant'),
              ),
          },
        ),
        // The pin stays in the middle; the map moves under it.
        const IgnorePointer(
          child: Padding(
            padding: EdgeInsets.only(bottom: 36),
            child: Icon(
              Icons.location_on_rounded,
              size: 44,
              color: AppColors.primary,
            ),
          ),
        ),
      ],
    );
  }
}
