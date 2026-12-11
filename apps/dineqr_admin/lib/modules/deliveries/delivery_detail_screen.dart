import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';

import '../../state/delivery_board_controller.dart';
import '../../widgets/admin_widgets.dart';
import 'deliveries_screen.dart';

/// One delivery for staff: where the partner is and has been, who it was
/// offered to, every status change, messages and reported issues, and the
/// assignment actions.
class DeliveryDetailScreen extends StatefulWidget {
  const DeliveryDetailScreen({
    super.key,
    required this.board,
    required this.orderId,
  });

  final DeliveryBoardController board;
  final String orderId;

  @override
  State<DeliveryDetailScreen> createState() => _DeliveryDetailScreenState();
}

class _DeliveryDetailScreenState extends State<DeliveryDetailScreen> {
  StaffDelivery? _delivery;
  List<LiveLocation> _trail = const [];
  List<DeliveryMessage> _messages = const [];
  Object? _error;

  @override
  void initState() {
    super.initState();
    widget.board.addListener(_onBoard);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.board.removeListener(_onBoard);
    super.dispose();
  }

  /// The board changed (a live event): pick up this delivery's new state,
  /// and the partner's latest position.
  void _onBoard() {
    final fresh = widget.board.active
        .where((d) => d.orderId == widget.orderId)
        .firstOrNull;
    if (fresh != null && mounted) setState(() => _delivery = fresh);
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        widget.board.delivery(widget.orderId),
        widget.board.trail(widget.orderId),
        widget.board.messages(widget.orderId),
      ]);
      if (!mounted) return;
      setState(() {
        _delivery = results[0] as StaffDelivery;
        _trail = results[1] as List<LiveLocation>;
        _messages = results[2] as List<DeliveryMessage>;
        _error = null;
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _delivery;
    return Scaffold(
      backgroundColor: adminBackground,
      appBar: AppBar(
        leading: const AppBackButton(),
        title: Text('Delivery ${widget.orderId}'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: d == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : AdminEmpty(
                      icon: Icons.cloud_off_rounded,
                      title: 'Could not load this delivery',
                      message: _error is ApiException
                          ? (_error! as ApiException).message
                          : 'Try again.',
                    ),
            )
          : _body(context, d),
    );
  }

  Widget _body(BuildContext context, StaffDelivery d) {
    final partnerAt =
        widget.board.partners
            .where((p) => p.partner.id == d.partner?.id)
            .firstOrNull
            ?.location ??
        d.partnerLocation;
    final pickup = widget.board.settings?.pickup;
    final route = d.route;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.page),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    DeliveryStatusPill(status: d.status, label: d.statusLabel),
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      'Kitchen: ${OrderStatus.parse(d.orderStatus).labelFor(OrderType.delivery)}',
                      style: AppTypography.bodySecondary,
                    ),
                    const Spacer(),
                    if (route != null && d.status.isTracked)
                      Text(
                        '${formatDistance(route.distanceMeters)} · '
                        '${formatEta(route.etaSeconds)}'
                        '${route.isEstimate ? ' (estimate)' : ''}',
                        style: AppTypography.label,
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                ClipRRect(
                  borderRadius: AppRadii.card,
                  child: SizedBox(
                    height: 340,
                    child: DeliveryMap(
                      pins: [
                        if (pickup != null)
                          MapPin(
                            id: 'restaurant',
                            point: pickup,
                            kind: MapPinKind.restaurant,
                            label: 'Restaurant',
                          ),
                        MapPin(
                          id: 'home',
                          point: d.destination.point,
                          kind: MapPinKind.destination,
                          label: d.destination.name,
                        ),
                        if (partnerAt != null && !d.status.isFinished)
                          MapPin(
                            id: 'partner',
                            point: partnerAt.point,
                            kind: MapPinKind.partner,
                            label: d.partner?.name,
                            heading: partnerAt.heading,
                            stale: partnerAt.isStaleAt(DateTime.now()),
                          ),
                      ],
                      // Where the partner has been (staff only), else the
                      // road still to travel.
                      route: _trail.length >= 2
                          ? [for (final l in _trail) l.point]
                          : route?.points ?? const [],
                    ),
                  ),
                ),
                if (_trail.length >= 2)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(
                      'The line shows where the partner has been '
                      '(${_trail.length} recorded positions).',
                      style: AppTypography.caption,
                    ),
                  ),
                const SizedBox(height: AppSpacing.lg),
                Wrap(
                  spacing: AppSpacing.lg,
                  runSpacing: AppSpacing.lg,
                  children: [
                    SizedBox(width: 480, child: _customer(d)),
                    SizedBox(width: 480, child: _partner(context, d)),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                SectionCard(
                  title: 'Status history',
                  child: Column(
                    children: [
                      for (final h in d.history)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.circle,
                            size: 10,
                            color: DeliveryStatusPill.colorsOf(h.status).$1,
                          ),
                          title: Text(h.label),
                          subtitle: Text(
                            [
                              h.by,
                              if (h.remarks.isNotEmpty) h.remarks,
                            ].join(' · '),
                          ),
                          trailing: Text(
                            AppFormat.time(h.at),
                            style: AppTypography.caption,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                SectionCard(
                  title: 'Offers and assignments',
                  child: d.assignments.isEmpty
                      ? Text(
                          'Not offered to anyone yet.',
                          style: AppTypography.bodySecondary,
                        )
                      : Column(
                          children: [
                            for (final a in d.assignments)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  '${a.partnerName} · ${_assignmentLabel(a.status)}',
                                ),
                                subtitle: Text(
                                  [
                                    a.automatic
                                        ? 'Automatic'
                                        : 'By ${a.assignedBy}',
                                    'offered ${AppFormat.time(a.assignedAt)}',
                                    if (a.acceptedAt != null)
                                      'accepted ${AppFormat.time(a.acceptedAt!)}',
                                    if (a.remarks.isNotEmpty) a.remarks,
                                  ].join(' · '),
                                ),
                              ),
                          ],
                        ),
                ),
                const SizedBox(height: AppSpacing.lg),
                SectionCard(
                  title: 'Messages and issues',
                  subtitle:
                      'Between the customer and the partner, and problems the '
                      'customer reported.',
                  child: _messages.isEmpty
                      ? Text('No messages.', style: AppTypography.bodySecondary)
                      : Column(
                          children: [
                            for (final m in _messages)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  m.kind == 'issue'
                                      ? Icons.report_problem_rounded
                                      : Icons.chat_bubble_outline_rounded,
                                  color: m.kind == 'issue'
                                      ? AppColors.error
                                      : AppColors.textSecondary,
                                ),
                                title: Text(m.body),
                                subtitle: Text(
                                  '${m.senderName} (${m.sender}) · '
                                  '${AppFormat.dateTime(m.at)}',
                                ),
                              ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _assignmentLabel(String status) => switch (status) {
    'offered' => 'waiting for an answer',
    'accepted' => 'accepted',
    'rejected' => 'declined',
    'expired' => 'did not answer',
    'withdrawn' => 'withdrawn',
    'completed' => 'delivered',
    'cancelled' => 'cancelled',
    _ => status,
  };

  Widget _customer(StaffDelivery d) => SectionCard(
    title: 'Customer',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InfoRow('Name', d.destination.name),
        InfoRow('Phone', d.customerPhone),
        InfoRow('Address', d.destination.address),
        if (d.destination.landmark.isNotEmpty)
          InfoRow('Landmark', d.destination.landmark),
        InfoRow('Distance', formatDistance(d.distanceMeters)),
        InfoRow('Order total', CurrencyFormatter.format(Money(d.total))),
        InfoRow(
          'To collect',
          d.amountDue > 0
              ? CurrencyFormatter.format(Money(d.amountDue))
              : 'Nothing (paid)',
        ),
        if (d.collected != null)
          InfoRow(
            'Collected',
            '${CurrencyFormatter.format(Money(d.collected!))} '
                '${d.collectedMethod == 'upi' ? 'by UPI' : 'in cash'}',
          ),
        const SizedBox(height: AppSpacing.sm),
        if (d.customerPhone.isNotEmpty && !d.status.isFinished)
          OutlinedButton.icon(
            onPressed: () => DeliveryActions.call(d.customerPhone),
            icon: const Icon(Icons.call_rounded, size: 18),
            label: const Text('Call customer'),
          ),
      ],
    ),
  );

  Widget _partner(BuildContext context, StaffDelivery d) {
    final partner = d.partner;
    final offer = d.liveAssignment;
    final board = widget.board;
    return SectionCard(
      title: 'Delivery partner',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (partner != null) ...[
            Row(
              children: [
                PartnerAvatar(name: partner.name, image: partner.profileImage),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(partner.name, style: AppTypography.cardTitle),
                      Text(
                        '${partner.phone} · ${partner.vehicleType.label}'
                        '${partner.vehicleNumber.isEmpty ? '' : ' ${partner.vehicleNumber}'}',
                        style: AppTypography.caption,
                      ),
                    ],
                  ),
                ),
                if (!d.status.isFinished)
                  IconButton(
                    tooltip: 'Call ${partner.name}',
                    onPressed: () => DeliveryActions.call(partner.phone),
                    icon: const Icon(Icons.call_rounded),
                  ),
              ],
            ),
          ] else if (offer != null)
            Text(
              'Offered to ${offer.partnerName}; waiting for them to accept '
              '(until ${AppFormat.time(offer.expiresAt)}).',
              style: AppTypography.bodySecondary,
            )
          else
            Text(
              d.noPartner
                  ? 'No partner found nearby. Assign one by hand.'
                  : 'No partner yet.',
              style: AppTypography.bodySecondary.copyWith(
                color: d.noPartner ? AppColors.warning : null,
              ),
            ),
          if (board.canManage && d.canAssign) ...[
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                FilledButton.icon(
                  onPressed: () async {
                    await pickPartner(context, board, d);
                    await _load();
                  },
                  icon: const Icon(Icons.person_add_alt_rounded, size: 18),
                  label: Text(
                    partner == null && offer == null ? 'Assign' : 'Reassign',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    await runAdminAction(
                      context,
                      () => board.autoAssign(d.orderId),
                      success: 'Offered to the nearest free partner.',
                    );
                    await _load();
                  },
                  icon: const Icon(Icons.auto_mode_rounded, size: 18),
                  label: const Text('Auto-assign'),
                ),
                if (partner != null || offer != null)
                  TextButton.icon(
                    onPressed: () async {
                      final ok = await showConfirmDialog(
                        context,
                        title: 'Take the delivery back?',
                        message:
                            'The partner is told the delivery was taken back. '
                            'It then waits for someone else.',
                        confirmLabel: 'Unassign',
                        icon: Icons.person_remove_rounded,
                      );
                      if (!ok || !context.mounted) return;
                      await runAdminAction(
                        context,
                        () => board.unassign(d.orderId),
                        success: 'Unassigned.',
                      );
                      await _load();
                    },
                    icon: const Icon(Icons.person_remove_rounded, size: 18),
                    label: const Text('Unassign'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.error,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
