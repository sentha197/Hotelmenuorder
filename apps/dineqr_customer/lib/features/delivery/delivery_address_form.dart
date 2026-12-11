import 'dart:convert';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Where a delivery order goes: who receives it, their phone number (the
/// partner calls it), the address and the point on the map. Reports a
/// complete address with [onChanged], or null while something is missing.
/// The server checks every field and the distance again.
class DeliveryAddressForm extends StatefulWidget {
  const DeliveryAddressForm({
    super.key,
    required this.onChanged,
    required this.delivery,
    this.initial,
    this.enabled = true,
    this.locations = const GeolocatorLocationProvider(),
  });

  final ValueChanged<DeliveryAddress?> onChanged;
  final PublicDelivery delivery;
  final DeliveryAddress? initial;
  final bool enabled;
  final LocationProvider locations;

  /// Where the last address used on this device is kept, so a returning
  /// guest does not type it again. It stays on the phone.
  static const storageKey = 'delivery.lastAddress';

  static DeliveryAddress? restore(KeyValueStore store) {
    final raw = store.read(storageKey);
    if (raw == null) return null;
    try {
      return DeliveryAddress.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  static Future<void> remember(KeyValueStore store, DeliveryAddress value) =>
      store.write(storageKey, jsonEncode(value.toJson()));

  /// Why [value] cannot be sent yet, or null when it is complete.
  static String? problemWith({
    required String name,
    required String phone,
    required String address,
    required LatLngPoint? point,
  }) {
    if (name.trim().length < 2) {
      return 'Enter the name of the person receiving.';
    }
    if (!_phone.hasMatch(phone.replaceAll(RegExp(r'[\s-]'), ''))) {
      return 'Enter a 10-digit mobile number.';
    }
    if (address.trim().length < 8) return 'Enter the full delivery address.';
    if (point == null) return 'Set the delivery location on the map.';
    return null;
  }

  static final _phone = RegExp(r'^(\+\d{8,15}|0?\d{10})$');

  @override
  State<DeliveryAddressForm> createState() => _DeliveryAddressFormState();
}

class _DeliveryAddressFormState extends State<DeliveryAddressForm> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _phone = TextEditingController(text: widget.initial?.phone);
  late final _address = TextEditingController(text: widget.initial?.address);
  late final _landmark = TextEditingController(text: widget.initial?.landmark);
  late LatLngPoint? _point = widget.initial?.point;

  @override
  void initState() {
    super.initState();
    for (final c in [_name, _phone, _address, _landmark]) {
      c.addListener(_report);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _report());
  }

  String? get _problem => DeliveryAddressForm.problemWith(
    name: _name.text,
    phone: _phone.text,
    address: _address.text,
    point: _point,
  );

  void _report() {
    if (!mounted) return;
    setState(() {});
    final point = _point;
    widget.onChanged(
      _problem != null || point == null
          ? null
          : DeliveryAddress(
              name: _name.text.trim(),
              phone: _phone.text.replaceAll(RegExp(r'[\s-]'), ''),
              address: _address.text.trim(),
              landmark: _landmark.text.trim(),
              point: point,
            ),
    );
  }

  @override
  void dispose() {
    for (final c in [_name, _phone, _address, _landmark]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.location_on_rounded, color: AppColors.primary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text('Delivery address', style: AppTypography.cardTitle),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          DeliveryLocationPicker(
            initial: _point,
            restaurant: widget.delivery.pickup,
            maxDistance: widget.delivery.maxDistance,
            locations: widget.locations,
            onChanged: (point) {
              _point = point;
              _report();
            },
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            controller: _address,
            enabled: widget.enabled,
            minLines: 2,
            maxLines: 3,
            maxLength: 300,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'House / flat, street, area',
              counterText: '',
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _landmark,
            enabled: widget.enabled,
            maxLength: 120,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Landmark (optional)',
              counterText: '',
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _name,
                  enabled: widget.enabled,
                  maxLength: 80,
                  textCapitalization: TextCapitalization.words,
                  autofillHints: const [AutofillHints.name],
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    counterText: '',
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: TextField(
                  controller: _phone,
                  enabled: widget.enabled,
                  keyboardType: TextInputType.phone,
                  autofillHints: const [AutofillHints.telephoneNumber],
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s-]')),
                    LengthLimitingTextInputFormatter(16),
                  ],
                  decoration: const InputDecoration(labelText: 'Mobile number'),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            problem ??
                'Your delivery partner will call this number if they need '
                    'directions.',
            style: AppTypography.caption.copyWith(
              color: problem == null
                  ? AppColors.textSecondary
                  : AppColors.warning,
            ),
          ),
        ],
      ),
    );
  }
}
