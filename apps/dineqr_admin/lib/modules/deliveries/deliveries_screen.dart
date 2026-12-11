import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/delivery_board_controller.dart';
import '../../widgets/admin_widgets.dart';
import 'delivery_detail_screen.dart';
import 'delivery_settings_panel.dart';
import 'partners_panel.dart';

enum _Section {
  live('Live'),
  partners('Partners'),
  history('History'),
  settings('Settings');

  const _Section(this.label);

  final String label;
}

/// Deliveries: the live board (map, active deliveries, assignment),
/// partners, history and settings. Needs the DineQR server.
class DeliveriesScreen extends StatefulWidget {
  const DeliveriesScreen({super.key});

  @override
  State<DeliveriesScreen> createState() => _DeliveriesScreenState();
}

class _DeliveriesScreenState extends State<DeliveriesScreen> {
  DeliveryBoardController? _board;
  StreamSubscription<String>? _issues;
  _Section _section = _Section.live;

  @override
  void initState() {
    super.initState();
    _board = context.read<DeliveryBoardController?>();
    final board = _board;
    if (board != null) {
      // After the first frame: loading notifies listeners, which must not
      // happen while this screen is being built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(board.watch());
      });
      _issues = board.issues.listen((text) {
        if (mounted) {
          showAppSnackBar(
            context,
            text,
            icon: Icons.report_problem_rounded,
            duration: const Duration(seconds: 6),
          );
        }
      });
    }
  }

  @override
  void dispose() {
    unawaited(_issues?.cancel());
    _board?.unwatch();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final board = _board;
    if (board == null) {
      return const AdminPage(
        title: 'Deliveries',
        children: [
          AdminEmpty(
            icon: Icons.delivery_dining_outlined,
            title: 'Deliveries need the DineQR server',
            message:
                'Delivery partners, live tracking and assignment run on the '
                'server. The offline demo has no deliveries.',
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: board,
      builder: (context, _) {
        final sections = [
          _Section.live,
          _Section.partners,
          _Section.history,
          if (board.canManage) _Section.settings,
        ];
        return AdminPage(
          title: 'Deliveries',
          subtitle: board.isLive
              ? 'Live: positions and statuses update as they happen.'
              : 'Reconnecting… refreshed every 30 seconds meanwhile.',
          onRefresh: () => board.refresh(withSettings: true),
          actions: [
            if (board.openIssues > 0)
              Padding(
                padding: const EdgeInsets.only(right: AppSpacing.sm),
                child: ActionChip(
                  avatar: const Icon(
                    Icons.report_problem_rounded,
                    color: AppColors.error,
                    size: 18,
                  ),
                  label: Text('${board.openIssues} new issue(s)'),
                  onPressed: board.clearIssues,
                ),
              ),
            IconButton(
              tooltip: 'Refresh',
              onPressed: board.isLoading
                  ? null
                  : () => board.refresh(withSettings: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
          children: [
            FilterChipBar<_Section>(
              values: sections,
              selected: sections.contains(_section) ? _section : sections.first,
              labelOf: (s) => s.label,
              onSelected: (s) => setState(() => _section = s),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (board.error != null && board.active.isEmpty)
              AdminEmpty(
                icon: Icons.cloud_off_rounded,
                title: 'Deliveries could not be loaded',
                message: board.error is ApiException
                    ? (board.error! as ApiException).message
                    : 'Check the connection and try again.',
              )
            else
              switch (_section) {
                _Section.live => _LiveBoard(board: board),
                _Section.partners => PartnersPanel(board: board),
                _Section.history => _HistoryPanel(board: board),
                _Section.settings => DeliverySettingsPanel(board: board),
              },
          ],
        );
      },
    );
  }
}

class _LiveBoard extends StatelessWidget {
  const _LiveBoard({required this.board});

  final DeliveryBoardController board;

  @override
  Widget build(BuildContext context) {
    final settings = board.settings;
    final pickup = settings?.pickup;
    final pins = <MapPin>[
      if (pickup != null)
        MapPin(
          id: 'restaurant',
          point: pickup,
          kind: MapPinKind.restaurant,
          label: 'Restaurant',
        ),
      for (final d in board.active)
        MapPin(
          id: 'drop-${d.orderId}',
          point: d.destination.point,
          kind: MapPinKind.destination,
          label: '${d.orderId} · ${d.destination.name}',
          onTap: () => openDelivery(context, board, d.orderId),
        ),
      for (final p in board.partners)
        if (p.location != null && p.partner.active)
          MapPin(
            id: 'partner-${p.partner.id}',
            point: p.location!.point,
            kind: !p.partner.online
                ? MapPinKind.partnerOffline
                : p.isBusy
                ? MapPinKind.partnerBusy
                : MapPinKind.partnerFree,
            label: p.partner.name,
            heading: p.location!.heading,
            stale: p.location!.isStaleAt(DateTime.now()),
            onTap: p.activeOrderId == null
                ? null
                : () => openDelivery(context, board, p.activeOrderId!),
          ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (settings != null && !settings.enabled)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: _Banner(
              icon: Icons.pause_circle_outline_rounded,
              text: board.canManage
                  ? 'Delivery orders are switched off. Turn them on in '
                        'Settings once the pickup point is set.'
                  : 'Delivery orders are switched off.',
            ),
          ),
        MetricGrid(
          children: [
            MetricCard(
              label: 'Active deliveries',
              value: '${board.active.length}',
              icon: Icons.delivery_dining_rounded,
              highlight: true,
            ),
            MetricCard(
              label: 'Waiting for a partner',
              value: '${board.unassigned.length}',
              icon: Icons.hourglass_top_rounded,
              accent: AppColors.warning,
            ),
            MetricCard(
              label: 'Partners online',
              value: '${board.onlinePartners.length}',
              detail:
                  '${board.onlinePartners.where((p) => p.isBusy).length} on a '
                  'delivery',
              icon: Icons.two_wheeler_rounded,
              accent: AppColors.success,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        SectionCard(
          title: 'Live map',
          subtitle: DeliveryMaps.supported
              ? null
              : 'No Google Maps key in this build: positions are drawn '
                    'to scale without streets.',
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: ClipRRect(
            borderRadius: AppRadii.card,
            child: SizedBox(
              height: 380,
              child: pins.isEmpty
                  ? const AdminEmpty(
                      icon: Icons.map_outlined,
                      title: 'Nothing on the map yet',
                      message:
                          'Partners appear once they are online and their '
                          'phone sends its location.',
                    )
                  : DeliveryMap(pins: pins),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        SectionCard(
          title: 'Active deliveries',
          child: board.active.isEmpty
              ? const AdminEmpty(
                  icon: Icons.inbox_outlined,
                  title: 'No active deliveries',
                  message:
                      'Delivery orders appear here as soon as they are '
                      'placed.',
                )
              : Column(
                  children: [
                    for (final (i, d) in board.active.indexed) ...[
                      if (i > 0) const Divider(height: AppSpacing.xl),
                      _ActiveRow(board: board, delivery: d),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

/// Opens a delivery's details.
Future<void> openDelivery(
  BuildContext context,
  DeliveryBoardController board,
  String orderId,
) => pushAdminPage<void>(
  context,
  DeliveryDetailScreen(board: board, orderId: orderId),
  permission: Permission.viewDeliveries,
);

class _ActiveRow extends StatelessWidget {
  const _ActiveRow({required this.board, required this.delivery});

  final DeliveryBoardController board;
  final StaffDelivery delivery;

  @override
  Widget build(BuildContext context) {
    final d = delivery;
    final age = DateTime.now().difference(d.placedAt).inMinutes;
    final offer = d.liveAssignment;
    return InkWell(
      borderRadius: AppRadii.card,
      onTap: () => openDelivery(context, board, d.orderId),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(d.orderId, style: AppTypography.cardTitle),
                const SizedBox(width: AppSpacing.sm),
                DeliveryStatusPill(status: d.status, label: d.statusLabel),
                const Spacer(),
                Text(
                  '$age min ago',
                  style: AppTypography.caption.copyWith(
                    color: age > 45 ? AppColors.error : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              '${d.destination.name} · ${d.destination.address}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.bodySecondary,
            ),
            const SizedBox(height: AppSpacing.xxs),
            Wrap(
              spacing: AppSpacing.md,
              runSpacing: AppSpacing.xxs,
              children: [
                _Fact(Icons.route_rounded, formatDistance(d.distanceMeters)),
                _Fact(
                  Icons.restaurant_rounded,
                  'Kitchen: ${OrderStatus.parse(d.orderStatus).labelFor(OrderType.delivery)}',
                ),
                if (d.partner != null)
                  _Fact(Icons.two_wheeler_rounded, d.partner!.name)
                else if (offer != null)
                  _Fact(
                    Icons.schedule_rounded,
                    'Offered to ${offer.partnerName}',
                  ),
                if (d.amountDue > 0)
                  _Fact(
                    Icons.payments_outlined,
                    'Collect ${CurrencyFormatter.format(Money(d.amountDue))}',
                  ),
                if (d.issues > 0)
                  _Fact(
                    Icons.report_problem_rounded,
                    '${d.issues} issue(s)',
                    color: AppColors.error,
                  ),
              ],
            ),
            if (d.noPartner)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  'No partner found nearby. Assign one by hand.',
                  style: AppTypography.caption.copyWith(
                    color: AppColors.warning,
                  ),
                ),
              ),
            if (board.canManage && d.canAssign) ...[
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => pickPartner(context, board, d),
                    icon: const Icon(Icons.person_add_alt_rounded, size: 18),
                    label: Text(
                      d.partner == null && offer == null
                          ? 'Assign'
                          : 'Reassign',
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => runAdminAction(
                      context,
                      () => board.autoAssign(d.orderId),
                      success: 'Offered to the nearest free partner.',
                    ),
                    icon: const Icon(Icons.auto_mode_rounded, size: 18),
                    label: const Text('Auto-assign'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Chooses a partner for [delivery] and offers it to them.
Future<void> pickPartner(
  BuildContext context,
  DeliveryBoardController board,
  StaffDelivery delivery,
) async {
  final candidates = board.candidatesFor(delivery);
  final pickup = board.settings?.pickup;
  final chosen = await showDialog<StaffPartner>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text('Assign ${delivery.orderId}'),
      content: SizedBox(
        width: 420,
        child: candidates.isEmpty
            ? const Text(
                'No verified partner is online right now. Partners go online '
                'in the DineQR Delivery app.',
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  for (final p in candidates)
                    ListTile(
                      leading: PartnerAvatar(
                        name: p.partner.name,
                        image: p.partner.profileImage,
                        size: 40,
                      ),
                      title: Text(p.partner.name),
                      subtitle: Text(
                        [
                          p.partner.vehicleType.label,
                          if (p.isBusy) 'on a delivery',
                          if (p.location == null)
                            'location unknown'
                          else if (pickup != null)
                            '${formatDistance(p.location!.point.distanceTo(pickup))} '
                                'from the restaurant'
                          else
                            'location known',
                          if (p.location?.isStaleAt(DateTime.now()) ?? false)
                            'last seen a while ago',
                        ].join(' · '),
                      ),
                      onTap: () => Navigator.of(dialog).pop(p),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
  if (chosen == null || !context.mounted) return;
  await runAdminAction(
    context,
    () => board.assign(delivery.orderId, chosen.partner.id),
    success: 'Offered to ${chosen.partner.name}. Waiting for them to accept.',
  );
}

class _Fact extends StatelessWidget {
  const _Fact(this.icon, this.text, {this.color});

  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AppColors.textSecondary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: c),
        const SizedBox(width: 4),
        Text(text, style: AppTypography.caption.copyWith(color: c)),
      ],
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.warningSoft,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Row(
        children: [
          Icon(icon, color: AppColors.warning),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(text, style: AppTypography.bodySecondary)),
        ],
      ),
    );
  }
}

class _HistoryPanel extends StatefulWidget {
  const _HistoryPanel({required this.board});

  final DeliveryBoardController board;

  @override
  State<_HistoryPanel> createState() => _HistoryPanelState();
}

class _HistoryPanelState extends State<_HistoryPanel> {
  int _days = 1;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day - (_days - 1));
    await runAdminAction(context, () => widget.board.loadHistory(from: from));
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.board.history;
    final delivered = history.where(
      (d) => d.status == DeliveryStatus.delivered,
    );
    final collected = delivered.fold<int>(0, (s, d) => s + (d.collected ?? 0));
    return SectionCard(
      title: 'Finished deliveries',
      trailing: DropdownButton<int>(
        value: _days,
        underline: const SizedBox.shrink(),
        items: const [
          DropdownMenuItem(value: 1, child: Text('Today')),
          DropdownMenuItem(value: 7, child: Text('Last 7 days')),
          DropdownMenuItem(value: 30, child: Text('Last 30 days')),
        ],
        onChanged: (days) {
          if (days == null) return;
          setState(() => _days = days);
          _load();
        },
      ),
      child: _loading
          ? const Padding(
              padding: EdgeInsets.all(AppSpacing.xl),
              child: Center(child: CircularProgressIndicator()),
            )
          : history.isEmpty
          ? const AdminEmpty(
              icon: Icons.history_rounded,
              title: 'No finished deliveries',
              message: 'Delivered and cancelled deliveries appear here.',
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${delivered.length} delivered · '
                  '${CurrencyFormatter.format(Money(collected))} collected at '
                  'the door',
                  style: AppTypography.bodySecondary,
                ),
                const SizedBox(height: AppSpacing.sm),
                for (final d in history)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    onTap: () => openDelivery(context, widget.board, d.orderId),
                    title: Row(
                      children: [
                        Text(d.orderId, style: AppTypography.cardTitle),
                        const SizedBox(width: AppSpacing.sm),
                        DeliveryStatusPill(
                          status: d.status,
                          label: d.statusLabel,
                        ),
                      ],
                    ),
                    subtitle: Text(
                      [
                        d.destination.name,
                        if (d.partner != null) d.partner!.name,
                        if (d.collected != null && d.collected! > 0)
                          '${CurrencyFormatter.format(Money(d.collected!))} '
                              '${d.collectedMethod == 'upi' ? 'by UPI' : 'in cash'}',
                      ].join(' · '),
                    ),
                    trailing: Text(
                      AppFormat.dateTime(d.deliveredAt ?? d.placedAt),
                      style: AppTypography.caption,
                    ),
                  ),
              ],
            ),
    );
  }
}
