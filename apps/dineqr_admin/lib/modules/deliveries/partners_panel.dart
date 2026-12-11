import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../state/delivery_board_controller.dart';
import '../../widgets/admin_widgets.dart';

/// Delivery partners: who they are, whether they are verified, online or
/// on a delivery. Partners sign up themselves in the DineQR Delivery app
/// (by SMS code) and wait for verification here; the restaurant can also
/// add them, verified, by phone number.
class PartnersPanel extends StatelessWidget {
  const PartnersPanel({super.key, required this.board});

  final DeliveryBoardController board;

  @override
  Widget build(BuildContext context) {
    final waiting = board.partners
        .where((p) => !p.partner.verified && p.partner.active)
        .toList();
    final others = board.partners
        .where((p) => p.partner.verified || !p.partner.active)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (waiting.isNotEmpty) ...[
          SectionCard(
            title: 'Waiting for verification',
            subtitle:
                'Signed up in the DineQR Delivery app. Check their ID and '
                'vehicle before verifying: only verified partners can go online.',
            child: Column(
              children: [
                for (final p in waiting) _PartnerRow(board: board, partner: p),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        SectionCard(
          title: 'Partners (${others.length})',
          trailing: board.canManage
              ? FilledButton.icon(
                  onPressed: () => _editPartner(context, board),
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                  label: const Text('Add partner'),
                )
              : null,
          child: others.isEmpty
              ? const AdminEmpty(
                  icon: Icons.two_wheeler_outlined,
                  title: 'No delivery partners yet',
                  message:
                      'Add a partner by phone number, or ask them to sign up '
                      'in the DineQR Delivery app.',
                )
              : Column(
                  children: [
                    for (final p in others)
                      _PartnerRow(board: board, partner: p),
                  ],
                ),
        ),
      ],
    );
  }
}

class _PartnerRow extends StatelessWidget {
  const _PartnerRow({required this.board, required this.partner});

  final DeliveryBoardController board;
  final StaffPartner partner;

  @override
  Widget build(BuildContext context) {
    final p = partner.partner;
    final location = partner.location;
    final (statusColor, status) = !p.active
        ? (AppColors.textMuted, 'Deactivated')
        : !p.verified
        ? (AppColors.warning, 'Not verified')
        : !p.online
        ? (AppColors.textMuted, 'Offline')
        : partner.isBusy
        ? (
            AppColors.vibrantOrange,
            'On delivery ${partner.activeOrderId} '
                '(${partner.activeStatus?.label ?? ''})',
          )
        : (AppColors.success, 'Online · free');
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: PartnerAvatar(name: p.name, image: p.profileImage, size: 44),
      title: Row(
        children: [
          Flexible(child: Text(p.name, overflow: TextOverflow.ellipsis)),
          if (p.verified) ...[
            const SizedBox(width: 4),
            const Icon(Icons.verified_rounded, size: 16, color: AppColors.info),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              p.phone,
              p.vehicleType.label,
              if (p.vehicleNumber.isNotEmpty) p.vehicleNumber,
              if (p.rating != null)
                '★ ${p.rating!.toStringAsFixed(1)} (${p.ratingCount})',
              '${partner.deliveredToday} today',
            ].join(' · '),
          ),
          Text(
            [
              status,
              if (location != null)
                'seen ${_ago(location.recordedAt)}'
              else if (p.online)
                'no location yet',
            ].join(' · '),
            style: AppTypography.caption.copyWith(color: statusColor),
          ),
        ],
      ),
      isThreeLine: true,
      trailing: board.canManage
          ? PopupMenuButton<String>(
              tooltip: 'Partner actions',
              onSelected: (action) => _act(context, action),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('Edit')),
                if (p.active)
                  PopupMenuItem(
                    value: 'verify',
                    child: Text(p.verified ? 'Remove verification' : 'Verify'),
                  ),
                PopupMenuItem(
                  value: 'active',
                  child: Text(p.active ? 'Deactivate' : 'Reactivate'),
                ),
                const PopupMenuItem(value: 'copy', child: Text('Copy phone')),
              ],
            )
          : null,
    );
  }

  static String _ago(DateTime at) {
    final minutes = DateTime.now().difference(at).inMinutes;
    if (minutes < 1) return 'just now';
    if (minutes < 60) return '$minutes min ago';
    if (minutes < 60 * 24) return '${minutes ~/ 60} h ago';
    return AppFormat.dateTime(at);
  }

  Future<void> _act(BuildContext context, String action) async {
    final p = partner.partner;
    switch (action) {
      case 'edit':
        await _editPartner(context, board, existing: p);
      case 'verify':
        await runAdminAction(
          context,
          () => board.updatePartner(p.id, verified: !p.verified),
          success: p.verified
              ? '${p.name} can no longer go online.'
              : '${p.name} is verified and can go online.',
        );
      case 'active':
        if (p.active) {
          final ok = await showConfirmDialog(
            context,
            title: 'Deactivate ${p.name}?',
            message:
                'They are signed out of the delivery app and cannot take '
                'deliveries. Their past deliveries stay in the history.',
            confirmLabel: 'Deactivate',
            icon: Icons.person_off_rounded,
          );
          if (!ok || !context.mounted) return;
        }
        await runAdminAction(
          context,
          () => board.updatePartner(p.id, active: !p.active),
          success: p.active ? '${p.name} was deactivated.' : null,
        );
      case 'copy':
        await Clipboard.setData(ClipboardData(text: p.phone));
        if (context.mounted) showAppSnackBar(context, 'Phone number copied.');
    }
  }
}

/// Adds a partner (verified) or edits one.
Future<void> _editPartner(
  BuildContext context,
  DeliveryBoardController board, {
  DeliveryPartner? existing,
}) async {
  final name = TextEditingController(text: existing?.name);
  final phone = TextEditingController(text: existing?.phone);
  final number = TextEditingController(text: existing?.vehicleNumber);
  var vehicle = existing?.vehicleType ?? VehicleType.motorbike;
  final saved = await showDialog<bool>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) => AlertDialog(
        title: Text(existing == null ? 'Add delivery partner' : 'Edit partner'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                maxLength: 80,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Full name'),
              ),
              if (existing == null)
                TextField(
                  controller: phone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Mobile number',
                    helperText: 'They sign in with a code sent to it.',
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<VehicleType>(
                initialValue: vehicle,
                decoration: const InputDecoration(labelText: 'Vehicle'),
                items: [
                  for (final v in VehicleType.values)
                    DropdownMenuItem(value: v, child: Text(v.label)),
                ],
                onChanged: (v) => setState(() => vehicle = v ?? vehicle),
              ),
              if (vehicle.isMotorised)
                TextField(
                  controller: number,
                  maxLength: 20,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Registration number',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(existing == null ? 'Add' : 'Save'),
          ),
        ],
      ),
    ),
  );
  if (saved == true && context.mounted) {
    await runAdminAction(
      context,
      () => existing == null
          ? board.createPartner(
              name: name.text,
              phone: phone.text,
              vehicleType: vehicle,
              vehicleNumber: vehicle.isMotorised ? number.text : '',
            )
          : board.updatePartner(
              existing.id,
              name: name.text,
              vehicleType: vehicle,
              vehicleNumber: vehicle.isMotorised ? number.text : '',
            ),
      success: existing == null
          ? '${name.text.trim()} was added. They can sign in to the DineQR '
                'Delivery app with their phone number.'
          : 'Saved.',
    );
  }
  name.dispose();
  phone.dispose();
  number.dispose();
}
