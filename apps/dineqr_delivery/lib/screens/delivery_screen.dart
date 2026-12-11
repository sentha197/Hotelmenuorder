import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../state/location_tracker.dart';
import '../state/partner_controller.dart';
import '../widgets/partner_widgets.dart';

/// One delivery, step by step: to the restaurant, pick up, to the
/// customer, hand over with the customer's code (and take payment when
/// something is due). The map shows where the partner is, as sent to the
/// customer.
class DeliveryScreen extends StatefulWidget {
  const DeliveryScreen({required this.orderId, super.key});

  final String orderId;

  @override
  State<DeliveryScreen> createState() => _DeliveryScreenState();
}

class _DeliveryScreenState extends State<DeliveryScreen> {
  PartnerDelivery? _last;
  PartnerDelivery? _delivered;

  Future<void> _run(
    Future<String?> Function(PartnerController c) action,
  ) async {
    final controller = context.read<PartnerController>();
    final messenger = ScaffoldMessenger.of(context);
    final problem = await action(controller);
    if (problem != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  Future<void> _complete(PartnerDelivery delivery) async {
    final result = await showModalBottomSheet<_Handover>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _HandoverSheet(delivery: delivery),
    );
    if (result == null || !mounted) return;
    final controller = context.read<PartnerController>();
    final messenger = ScaffoldMessenger.of(context);
    final problem = await controller.complete(
      delivery.orderId,
      code: result.code,
      method: result.method,
      amount: result.amount,
    );
    if (!mounted) return;
    if (problem != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    setState(() => _delivered = delivery);
  }

  void _chat(PartnerDelivery delivery) {
    final controller = context.read<PartnerController>();
    unawaited(
      DeliveryChatSheet.show(
        context,
        title: 'Order #${delivery.orderId}',
        me: 'partner',
        load: () => controller.loadMessages(delivery.orderId),
        send: (body) => controller.sendMessage(delivery.orderId, body),
        updates: controller.messagesFor(delivery.orderId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final delivered = _delivered;
    if (delivered != null) return _DeliveredView(delivery: delivered);
    final controller = context.watch<PartnerController>();
    final current = controller.activeOrder(widget.orderId);
    if (current != null) _last = current;
    final delivery = current;
    if (delivery == null) {
      return Scaffold(
        appBar: AppBar(title: Text('Order #${widget.orderId}')),
        body: EmptyState(
          icon: Icons.assignment_late_outlined,
          title: _last == null ? 'Loading…' : 'No longer your delivery',
          message: _last == null
              ? 'Getting this delivery from the server.'
              : 'The restaurant cancelled or reassigned this order.',
          actionLabel: 'Back',
          onAction: () => Navigator.of(context).maybePop(),
        ),
      );
    }
    final busy = controller.isBusy(delivery.orderId);
    return Scaffold(
      body: Column(
        children: [
          Expanded(flex: 5, child: _DeliveryMapView(delivery: delivery)),
          Expanded(
            flex: 6,
            child: Material(
              color: Colors.white,
              elevation: 8,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.sm,
                ),
                children: [
                  _Header(delivery: delivery),
                  const SizedBox(height: AppSpacing.md),
                  const GpsStatusBanner(),
                  _TargetCard(
                    delivery: delivery,
                    onChat: () => _chat(delivery),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _PaymentNote(delivery: delivery),
                  const SizedBox(height: AppSpacing.md),
                  _OrderItems(delivery: delivery),
                ],
              ),
            ),
          ),
        ],
      ),
      // In the bottom bar, so snackbars appear above it, never over it.
      bottomNavigationBar: Material(
        color: Colors.white,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xs,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: _NextStepButton(
              delivery: delivery,
              busy: busy,
              onArrived: () =>
                  _run((c) => c.arrivedAtRestaurant(delivery.orderId)),
              onPickUp: () => _run((c) => c.pickUp(delivery.orderId)),
              onArrivedAtCustomer: () =>
                  _run((c) => c.arrivedAtCustomer(delivery.orderId)),
              onComplete: () => unawaited(_complete(delivery)),
            ),
          ),
        ),
      ),
    );
  }
}

class _DeliveryMapView extends StatelessWidget {
  const _DeliveryMapView({required this.delivery});

  final PartnerDelivery delivery;

  @override
  Widget build(BuildContext context) {
    final fix = context.select<LocationTracker, GpsReading?>((t) => t.lastFix);
    final target = delivery.target;
    final route = delivery.route;
    final roadRoute = route != null && !route.isEstimate
        ? route.points
        : const <LatLngPoint>[];
    final from = fix?.point ?? delivery.pickup.point;
    return Stack(
      children: [
        Positioned.fill(
          child: DeliveryMap(
            pins: [
              MapPin(
                id: 'pickup',
                point: delivery.pickup.point,
                kind: MapPinKind.restaurant,
                label: delivery.pickup.name,
              ),
              MapPin(
                id: 'drop',
                point: delivery.drop.point,
                kind: MapPinKind.destination,
                label: 'Customer',
              ),
              if (fix != null)
                MapPin(
                  id: 'me',
                  point: fix.point,
                  kind: MapPinKind.partner,
                  heading: fix.heading,
                  label: 'You',
                ),
            ],
            route: roadRoute,
            straightLine: roadRoute.isEmpty && from != target.point
                ? (from, target.point)
                : null,
            followPinId: fix == null ? null : 'me',
          ),
        ),
        Positioned(
          left: AppSpacing.md,
          top: MediaQuery.paddingOf(context).top + AppSpacing.sm,
          child: Material(
            color: Colors.white,
            shape: const CircleBorder(),
            elevation: 3,
            child: IconButton(
              tooltip: 'Back',
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
        ),
        Positioned(
          right: AppSpacing.md,
          bottom: AppSpacing.md,
          child: FloatingActionButton.extended(
            heroTag: 'navigate',
            onPressed: () => unawaited(DeliveryActions.navigate(target.point)),
            icon: const Icon(Icons.navigation_rounded),
            label: Text(
              delivery.status.isPickedUp ? 'To customer' : 'To restaurant',
            ),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.delivery});

  final PartnerDelivery delivery;

  @override
  Widget build(BuildContext context) {
    final fix = context.select<LocationTracker, GpsReading?>((t) => t.lastFix);
    final away = fix?.point.distanceTo(delivery.target.point);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Order #${delivery.orderId}',
                style: AppTypography.sectionTitle,
              ),
              if (away != null)
                Text(
                  '${formatDistance(away)} to '
                  '${delivery.status.isPickedUp ? 'the customer' : 'the restaurant'}',
                  style: AppTypography.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(child: PartnerStatusPill(status: delivery.status)),
      ],
    );
  }
}

class _TargetCard extends StatelessWidget {
  const _TargetCard({required this.delivery, required this.onChat});

  final PartnerDelivery delivery;
  final VoidCallback onChat;

  @override
  Widget build(BuildContext context) {
    final toCustomer = delivery.status.isPickedUp;
    final place = delivery.target;
    final phone = toCustomer ? delivery.customerPhone : place.phone;
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            toCustomer ? 'DELIVER TO' : 'PICK UP FROM',
            style: AppTypography.overline.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            toCustomer
                ? (place.name.isEmpty ? 'Customer' : place.name)
                : place.name,
            style: AppTypography.cardTitle,
          ),
          if (place.address.isNotEmpty)
            Text(place.address, style: AppTypography.bodySecondary),
          if (place.landmark.isNotEmpty)
            Text(
              'Landmark: ${place.landmark}',
              style: AppTypography.caption.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          if (toCustomer && delivery.instructions.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            NoticeBanner(
              icon: Icons.sticky_note_2_outlined,
              text: delivery.instructions,
              color: AppColors.info,
              background: AppColors.infoSoft,
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              if (phone != null && phone.isNotEmpty) ...[
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => unawaited(DeliveryActions.call(phone)),
                    icon: const Icon(Icons.call_rounded, size: 18),
                    label: const Text('Call'),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onChat,
                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
                  label: const Text('Chat'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PaymentNote extends StatelessWidget {
  const _PaymentNote({required this.delivery});

  final PartnerDelivery delivery;

  @override
  Widget build(BuildContext context) {
    if (delivery.isCashOnDelivery) {
      return NoticeBanner(
        icon: Icons.payments_outlined,
        text:
            'Collect ${money(delivery.amountDue)} from the customer '
            '(cash or UPI) before handing over.',
      );
    }
    return const NoticeBanner(
      icon: Icons.verified_rounded,
      text: 'Paid online. Do not collect any money.',
      color: AppColors.success,
      background: AppColors.successSoft,
    );
  }
}

class _OrderItems extends StatelessWidget {
  const _OrderItems({required this.delivery});

  final PartnerDelivery delivery;

  @override
  Widget build(BuildContext context) {
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${delivery.itemCount} item${delivery.itemCount == 1 ? '' : 's'}',
            style: AppTypography.cardTitle,
          ),
          const SizedBox(height: AppSpacing.xs),
          for (final item in delivery.items)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text('• $item', style: AppTypography.bodySecondary),
            ),
          if (delivery.earning > 0) ...[
            const Divider(height: AppSpacing.xl),
            Row(
              children: [
                const Expanded(
                  child: Text('Your earning', style: AppTypography.body),
                ),
                Text(money(delivery.earning), style: AppTypography.cardTitle),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _NextStepButton extends StatelessWidget {
  const _NextStepButton({
    required this.delivery,
    required this.busy,
    required this.onArrived,
    required this.onPickUp,
    required this.onArrivedAtCustomer,
    required this.onComplete,
  });

  final PartnerDelivery delivery;
  final bool busy;
  final VoidCallback onArrived;
  final VoidCallback onPickUp;
  final VoidCallback onArrivedAtCustomer;
  final VoidCallback onComplete;

  @override
  Widget build(BuildContext context) {
    final (label, icon, action) = switch (delivery.status) {
      DeliveryStatus.assigned => (
        'Arrived at restaurant',
        Icons.storefront_rounded,
        onArrived,
      ),
      DeliveryStatus.arrivedAtRestaurant when !delivery.isReady => (
        'Waiting for the kitchen…',
        Icons.hourglass_top_rounded,
        null,
      ),
      DeliveryStatus.arrivedAtRestaurant => (
        'Picked up the order',
        Icons.shopping_bag_rounded,
        onPickUp,
      ),
      DeliveryStatus.pickedUp ||
      DeliveryStatus.onTheWay ||
      DeliveryStatus.arrivingSoon => (
        'Arrived at customer',
        Icons.location_on_rounded,
        onArrivedAtCustomer,
      ),
      DeliveryStatus.arrivedAtCustomer => (
        'Complete delivery',
        Icons.check_circle_rounded,
        onComplete,
      ),
      _ => (delivery.status.label, Icons.info_outline_rounded, null),
    };
    return PrimaryButton(
      key: const ValueKey('next-step'),
      label: label,
      icon: icon,
      isLoading: busy,
      color: delivery.status == DeliveryStatus.arrivedAtCustomer
          ? AppColors.success
          : null,
      onPressed: busy ? null : action,
    );
  }
}

class _Handover {
  const _Handover(this.code, this.method, this.amount);

  final String code;
  final String? method;
  final int? amount;
}

/// The customer's code, and what they paid at the door when something was
/// due. The server records the payment under the partner's name.
class _HandoverSheet extends StatefulWidget {
  const _HandoverSheet({required this.delivery});

  final PartnerDelivery delivery;

  @override
  State<_HandoverSheet> createState() => _HandoverSheetState();
}

class _HandoverSheetState extends State<_HandoverSheet> {
  final _code = TextEditingController();
  String _method = 'cash';
  bool _collected = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _submit() {
    final due = widget.delivery.amountDue;
    if (_code.text.trim().length != 4) {
      setState(() => _error = 'Ask the customer for the 4-digit code.');
      return;
    }
    if (due > 0 && !_collected) {
      setState(() => _error = 'Confirm you collected ${money(due)}.');
      return;
    }
    Navigator.of(context).pop(
      _Handover(
        _code.text.trim(),
        due > 0 ? _method : null,
        due > 0 ? due : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final due = widget.delivery.amountDue;
    return Padding(
      padding: EdgeInsets.only(
        left: AppSpacing.xl,
        right: AppSpacing.xl,
        top: AppSpacing.xl,
        bottom: MediaQuery.viewInsetsOf(context).bottom + AppSpacing.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Hand over the order', style: AppTypography.sectionTitle),
          const SizedBox(height: AppSpacing.xxs),
          const Text(
            'The customer sees a 4-digit code in their app. Ask for it.',
            style: AppTypography.bodySecondary,
          ),
          const SizedBox(height: AppSpacing.lg),
          TextField(
            key: const ValueKey('handover-code'),
            controller: _code,
            autofocus: true,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            style: AppTypography.headline.copyWith(letterSpacing: 12),
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(4),
            ],
            decoration: const InputDecoration(labelText: 'Customer code'),
          ),
          if (due > 0) ...[
            const SizedBox(height: AppSpacing.lg),
            Text('Collect ${money(due)}', style: AppTypography.cardTitle),
            const SizedBox(height: AppSpacing.sm),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'cash',
                  label: Text('Cash'),
                  icon: Icon(Icons.payments_outlined),
                ),
                ButtonSegment(
                  value: 'upi',
                  label: Text('UPI'),
                  icon: Icon(Icons.qr_code_2_rounded),
                ),
              ],
              selected: {_method},
              onSelectionChanged: (s) => setState(() => _method = s.first),
            ),
            CheckboxListTile(
              key: const ValueKey('collected'),
              contentPadding: EdgeInsets.zero,
              value: _collected,
              onChanged: (v) => setState(() => _collected = v ?? false),
              title: Text(
                _method == 'cash'
                    ? 'I collected ${money(due)} in cash'
                    : 'I saw ${money(due)} arrive by UPI',
              ),
              subtitle: _method == 'upi'
                  ? const Text(
                      'Check the payment reached the restaurant\'s account '
                      'before you confirm.',
                    )
                  : null,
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
          const SizedBox(height: AppSpacing.lg),
          PrimaryButton(
            label: 'Complete delivery',
            icon: Icons.check_rounded,
            color: AppColors.success,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }
}

class _DeliveredView extends StatelessWidget {
  const _DeliveredView({required this.delivery});

  final PartnerDelivery delivery;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xxl),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.check_circle_rounded,
                size: 88,
                color: AppColors.success,
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                'Order #${delivery.orderId} delivered',
                textAlign: TextAlign.center,
                style: AppTypography.headline,
              ),
              const SizedBox(height: AppSpacing.sm),
              if (delivery.isCashOnDelivery)
                Text(
                  'You collected ${money(delivery.amountDue)}. Hand it to the '
                  'restaurant.',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodySecondary,
                ),
              if (delivery.earning > 0)
                Text(
                  'You earned ${money(delivery.earning)}.',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodySecondary,
                ),
              const SizedBox(height: AppSpacing.xxl),
              PrimaryButton(
                label: 'Done',
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
