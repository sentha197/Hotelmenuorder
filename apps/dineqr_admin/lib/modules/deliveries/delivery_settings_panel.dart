import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../state/delivery_board_controller.dart';
import '../../widgets/admin_widgets.dart';

/// Delivery settings: on or off, the pickup point, how far the restaurant
/// delivers, automatic assignment and what partners earn per delivery.
class DeliverySettingsPanel extends StatefulWidget {
  const DeliverySettingsPanel({super.key, required this.board});

  final DeliveryBoardController board;

  @override
  State<DeliverySettingsPanel> createState() => _DeliverySettingsPanelState();
}

class _DeliverySettingsPanelState extends State<DeliverySettingsPanel> {
  late DeliverySettings _value =
      widget.board.settings ?? const DeliverySettings();
  late final _maxKm = TextEditingController(text: _km(_value.maxDistance));
  late final _radiusKm = TextEditingController(
    text: _km(_value.assignmentRadius),
  );
  late final _timeout = TextEditingController(text: '${_value.offerTimeout}');
  late final _basePay = TextEditingController(
    text: _rupees(_value.partnerBasePay),
  );
  late final _perKm = TextEditingController(text: _rupees(_value.partnerPerKm));
  bool _saving = false;

  static String _km(int metres) =>
      (metres / 1000).toStringAsFixed(metres % 1000 == 0 ? 0 : 1);

  static String _rupees(int paise) =>
      (paise / 100).toStringAsFixed(paise % 100 == 0 ? 0 : 2);

  @override
  void dispose() {
    for (final c in [_maxKm, _radiusKm, _timeout, _basePay, _perKm]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    int? metres(TextEditingController c) {
      final v = double.tryParse(c.text.trim());
      return v == null ? null : (v * 1000).round();
    }

    int? paise(TextEditingController c) {
      final v = double.tryParse(c.text.trim());
      return v == null ? null : (v * 100).round();
    }

    final max = metres(_maxKm);
    final radius = metres(_radiusKm);
    final timeout = int.tryParse(_timeout.text.trim());
    final base = paise(_basePay);
    final perKm = paise(_perKm);
    if ([max, radius, timeout, base, perKm].contains(null)) {
      showAppSnackBar(context, 'Enter a number in every field.');
      return;
    }
    if (_value.enabled && _value.pickup == null) {
      showAppSnackBar(
        context,
        'Set the pickup point before turning delivery on.',
      );
      return;
    }
    setState(() => _saving = true);
    await runAdminAction(
      context,
      () => widget.board.saveSettings(
        _value.copyWith(
          maxDistance: max,
          assignmentRadius: radius,
          offerTimeout: timeout,
          partnerBasePay: base,
          partnerPerKm: perKm,
        ),
      ),
      success: 'Delivery settings saved.',
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _value = widget.board.settings ?? _value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.board.settings;
    final numbers = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: 'Delivery orders',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Take delivery orders'),
                subtitle: const Text(
                  'Guests order for delivery from the delivery link or QR '
                  '(Tables & QR). Partners collect cash or UPI at the door.',
                ),
                value: _value.enabled,
                onChanged: (v) =>
                    setState(() => _value = _value.copyWith(enabled: v)),
              ),
              const Divider(),
              Text('Pickup point', style: AppTypography.cardTitle),
              Text(
                'Where partners collect orders. Distances, routes and the '
                'delivery area are measured from here.',
                style: AppTypography.caption,
              ),
              const SizedBox(height: AppSpacing.sm),
              DeliveryLocationPicker(
                initial: _value.pickup,
                locations: context.read<LocationProvider>(),
                hint: DeliveryMaps.supported
                    ? 'Move the map to put the pin on the restaurant, or use '
                          "this device's location while at the restaurant."
                    : "Use this device's location while at the restaurant.",
                pointLabel: 'Pickup point',
                onChanged: (point) {
                  if (point != null) {
                    setState(() => _value = _value.copyWith(pickup: point));
                  }
                },
              ),
              const SizedBox(height: AppSpacing.md),
              _NumberField(
                controller: _maxKm,
                label: 'Delivers up to (km)',
                formatters: numbers,
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        SectionCard(
          title: 'Assignment',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Assign automatically'),
                subtitle: const Text(
                  'Once the kitchen confirms an order, offer it to the online '
                  'partner who can reach the restaurant soonest. If they '
                  'decline or do not answer in time, the next one is asked.',
                ),
                value: _value.autoAssign,
                onChanged: (v) =>
                    setState(() => _value = _value.copyWith(autoAssign: v)),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Expanded(
                    child: _NumberField(
                      controller: _radiusKm,
                      label: 'Look for partners within (km)',
                      formatters: numbers,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: _NumberField(
                      controller: _timeout,
                      label: 'Time to accept (seconds)',
                      formatters: [FilteringTextInputFormatter.digitsOnly],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        SectionCard(
          title: 'Partner earnings',
          subtitle:
              'What the partner app shows they earned per delivery: base pay '
              'plus a rate per km of the delivery distance. Paying partners '
              'happens outside DineQR.',
          child: Row(
            children: [
              Expanded(
                child: _NumberField(
                  controller: _basePay,
                  label: 'Base pay (₹)',
                  formatters: numbers,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: _NumberField(
                  controller: _perKm,
                  label: 'Per km (₹)',
                  formatters: numbers,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        SectionCard(
          title: 'Server services',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Configured(
                ok: current?.routesConfigured ?? false,
                yes: 'Road routes and ETAs from Google Routes.',
                no:
                    'No Google Routes key on the server: ETAs are estimated '
                    'from straight-line distance and shown as estimates.',
              ),
              const SizedBox(height: AppSpacing.xs),
              _Configured(
                ok: current?.smsConfigured ?? false,
                yes: 'Partner sign-in codes are sent by SMS.',
                no:
                    'No SMS provider on the server: partners cannot sign in '
                    'to the delivery app until one is set.',
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Align(
          alignment: Alignment.centerRight,
          child: PrimaryButton(
            label: 'Save Delivery Settings',
            expand: false,
            isLoading: _saving,
            onPressed: _saving ? null : _save,
          ),
        ),
        if (current?.updatedBy != null && current?.updatedAt != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              'Last changed by ${current!.updatedBy} on '
              '${AppFormat.dateTime(current.updatedAt!)}',
              textAlign: TextAlign.right,
              style: AppTypography.caption,
            ),
          ),
      ],
    );
  }
}

class _NumberField extends StatelessWidget {
  const _NumberField({
    required this.controller,
    required this.label,
    required this.formatters,
  });

  final TextEditingController controller;
  final String label;
  final List<TextInputFormatter> formatters;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: formatters,
      decoration: InputDecoration(labelText: label),
    );
  }
}

class _Configured extends StatelessWidget {
  const _Configured({required this.ok, required this.yes, required this.no});

  final bool ok;
  final String yes;
  final String no;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          ok ? Icons.check_circle_rounded : Icons.info_outline_rounded,
          size: 18,
          color: ok ? AppColors.success : AppColors.warning,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(ok ? yes : no, style: AppTypography.bodySecondary),
        ),
      ],
    );
  }
}
