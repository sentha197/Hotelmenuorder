import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/partner_controller.dart';
import '../widgets/partner_widgets.dart';
import 'sign_in_screen.dart';

/// Who the partner is, their vehicle, rating and totals; sign out.
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  Future<void> _edit(BuildContext context, DeliveryPartner partner) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _EditProfileDialog(partner: partner),
    );
    if (changed == true && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Profile saved.')));
    }
  }

  Future<void> _signOut(BuildContext context) async {
    final controller = context.read<PartnerController>();
    if (controller.active.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Finish your delivery before signing out.'),
        ),
      );
      return;
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'You go offline and stop receiving delivery offers.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (sure == true) await controller.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<PartnerController>();
    final partner = c.partner;
    final summary = c.summary;
    if (partner == null) return const SizedBox.shrink();
    final rating = partner.rating;
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          PanelCard(
            child: Row(
              children: [
                PartnerAvatar(
                  name: partner.name,
                  image: partner.profileImage,
                  size: 64,
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(partner.name, style: AppTypography.sectionTitle),
                      Text(partner.phone, style: AppTypography.bodySecondary),
                      const SizedBox(height: AppSpacing.xxs),
                      Row(
                        children: [
                          Icon(
                            VehiclePicker.iconOf(partner.vehicleType),
                            size: 16,
                            color: AppColors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              [
                                partner.vehicleType.label,
                                if (partner.vehicleNumber.isNotEmpty)
                                  partner.vehicleNumber,
                              ].join(' · '),
                              style: AppTypography.caption,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Edit profile',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => unawaited(_edit(context, partner)),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          if (!partner.verified)
            const Padding(
              padding: EdgeInsets.only(bottom: AppSpacing.md),
              child: NoticeBanner(
                icon: Icons.hourglass_top_rounded,
                text: 'Waiting for the restaurant to verify your account.',
                color: AppColors.info,
                background: AppColors.infoSoft,
              ),
            ),
          Row(
            children: [
              Expanded(
                child: StatTile(
                  label: rating == null
                      ? 'No ratings yet'
                      : '${partner.ratingCount} rating'
                            '${partner.ratingCount == 1 ? '' : 's'}',
                  value: rating == null ? '—' : rating.toStringAsFixed(1),
                  icon: Icons.star_rounded,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: StatTile(
                  label: 'Deliveries',
                  value: '${summary?.deliveredTotal ?? 0}',
                  icon: Icons.delivery_dining_rounded,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: StatTile(
                  label: 'Total earned',
                  value: money(summary?.earnedTotal ?? 0),
                  icon: Icons.account_balance_wallet_outlined,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          OutlinedButton.icon(
            onPressed: () => unawaited(_signOut(context)),
            icon: const Icon(Icons.logout_rounded),
            label: const Text('Sign out'),
          ),
        ],
      ),
    );
  }
}

class _EditProfileDialog extends StatefulWidget {
  const _EditProfileDialog({required this.partner});

  final DeliveryPartner partner;

  @override
  State<_EditProfileDialog> createState() => _EditProfileDialogState();
}

class _EditProfileDialogState extends State<_EditProfileDialog> {
  late final _name = TextEditingController(text: widget.partner.name);
  late final _number = TextEditingController(
    text: widget.partner.vehicleNumber,
  );
  late var _vehicle = widget.partner.vehicleType;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _number.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().length < 2) {
      setState(() => _error = 'Enter your full name.');
      return;
    }
    if (_vehicle.isMotorised && _number.text.trim().isEmpty) {
      setState(() => _error = 'Enter your vehicle number.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await context.read<PartnerController>().updateProfile(
        name: _name.text,
        vehicleType: _vehicle,
        vehicleNumber: _vehicle.isMotorised ? _number.text : '',
      );
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit profile'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Full name'),
            ),
            const SizedBox(height: AppSpacing.lg),
            VehiclePicker(
              value: _vehicle,
              onChanged: (v) => setState(() => _vehicle = v),
            ),
            if (_vehicle.isMotorised) ...[
              const SizedBox(height: AppSpacing.lg),
              TextField(
                controller: _number,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Vehicle number'),
              ),
            ],
            if (_error case final error?) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                error,
                style: AppTypography.bodySecondary.copyWith(
                  color: AppColors.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save'),
        ),
      ],
    );
  }
}
