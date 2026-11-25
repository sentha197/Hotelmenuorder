import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/admin_session_controller.dart';
import '../../widgets/admin_widgets.dart';
import 'admin_order_detail_screen.dart';
import 'new_order_screen.dart';
import 'order_actions.dart';

enum _StatusFilter {
  active('Active'),
  all('All'),
  placed('New'),
  accepted('Accepted'),
  preparing('Preparing'),
  ready('Ready'),
  served('Served'),
  cancelled('Cancelled');

  const _StatusFilter(this.label);

  final String label;

  bool matches(RestaurantOrder o) => switch (this) {
    _StatusFilter.active => o.isActive,
    _StatusFilter.all => true,
    _StatusFilter.placed => o.status == OrderStatus.placed,
    _StatusFilter.accepted => o.status == OrderStatus.accepted,
    _StatusFilter.preparing => o.status == OrderStatus.preparing,
    _StatusFilter.ready => o.status == OrderStatus.readyToServe,
    _StatusFilter.served => o.status == OrderStatus.served,
    _StatusFilter.cancelled => o.status == OrderStatus.cancelled,
  };
}

enum _Period {
  today('Today'),
  week('Last 7 days'),
  all('All time');

  const _Period(this.label);

  final String label;
}

enum _TypeFilter {
  all('Dine-in & takeaway'),
  dineIn('Dine-in'),
  takeaway('Takeaway');

  const _TypeFilter(this.label);

  final String label;

  bool matches(RestaurantOrder o) => switch (this) {
    _TypeFilter.all => true,
    _TypeFilter.dineIn => !o.isTakeaway,
    _TypeFilter.takeaway => o.isTakeaway,
  };
}

/// "Showing 25–48 of 130 orders" with Previous / Next and the page number.
class _OrderPager extends StatelessWidget {
  const _OrderPager({
    required this.first,
    required this.last,
    required this.total,
    required this.page,
    required this.pages,
    required this.onPage,
  });

  final int first;
  final int last;
  final int total;
  final int page;
  final int pages;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: 'Order list pages',
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.sm,
        children: [
          Text(
            'Showing $first–$last of ${AppFormat.count(total, 'order')}',
            style: AppTypography.caption,
          ),
          if (pages > 1)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  onPressed: page > 1 ? () => onPage(page - 1) : null,
                  icon: const Icon(Icons.chevron_left_rounded),
                  label: const Text('Previous'),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    'Page $page of $pages',
                    style: AppTypography.label,
                  ),
                ),
                TextButton.icon(
                  onPressed: page < pages ? () => onPage(page + 1) : null,
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.chevron_right_rounded),
                  label: const Text('Next'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Live order management for staff.
class AdminOrdersScreen extends StatefulWidget {
  const AdminOrdersScreen({super.key});

  @override
  State<AdminOrdersScreen> createState() => _AdminOrdersScreenState();
}

class _AdminOrdersScreenState extends State<AdminOrdersScreen> {
  final _search = TextEditingController();
  _StatusFilter _status = _StatusFilter.active;
  _Period _period = _Period.all;
  _TypeFilter _type = _TypeFilter.all;
  String _query = '';

  /// The page of the list being shown (1-based); every new search or
  /// filter starts again at page 1.
  int _page = 1;

  /// Orders per page.
  static const pageSize = 24;

  void _filter(VoidCallback change) => setState(() {
    change();
    _page = 1;
  });

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _inPeriod(RestaurantOrder order, DateTime now) => switch (_period) {
    _Period.today => DateRange.preset(
      RangePreset.today,
      now,
    ).contains(order.createdAt),
    _Period.week => DateRange.preset(
      RangePreset.last7,
      now,
    ).contains(order.createdAt),
    _Period.all => true,
  };

  bool _matchesQuery(RestaurantOrder order) {
    final q = _query.trim().toLowerCase().replaceAll('#', '');
    if (q.isEmpty) return true;
    if (order.id.toLowerCase().contains(q)) return true;
    if ('takeaway'.startsWith(q.replaceAll(' ', '')) && q.length >= 3) {
      return order.isTakeaway;
    }
    final table = int.tryParse(q.replaceAll(RegExp(r'^t(able)?\s*'), ''));
    // Table 0 is how takeaway is stored, not a table anyone searches for.
    return table != null && table > 0 && order.tableNumber == table;
  }

  @override
  Widget build(BuildContext context) {
    final admin = context.watch<AdminSessionController>();
    final orders = context.watch<OrderController>().orders;
    final now = DateTime.now();
    final inScope = orders
        .where((o) => _inPeriod(o, now) && _matchesQuery(o))
        .toList();
    final scoped = inScope.where(_type.matches).toList();
    final shown = scoped.where(_status.matches).toList()
      ..sort((a, b) {
        // Active orders oldest first (queue), others newest first.
        if (_status == _StatusFilter.active) {
          return a.createdAt.compareTo(b.createdAt);
        }
        return b.createdAt.compareTo(a.createdAt);
      });
    final pages = shown.isEmpty ? 1 : (shown.length + pageSize - 1) ~/ pageSize;
    // A page past the end (orders served or filtered away meanwhile) shows
    // the last page instead.
    final page = _page.clamp(1, pages);
    final first = (page - 1) * pageSize;
    final rows = shown.skip(first).take(pageSize).toList();
    return AdminPage(
      title: 'Orders',
      subtitle:
          '${AppFormat.count(orders.where((o) => o.isActive).length, 'order')} '
          'in progress',
      actions: [
        if (admin.can(Permission.createOrders))
          PrimaryButton(
            label: 'New order',
            icon: Icons.add_rounded,
            expand: false,
            height: 44,
            onPressed: () => pushAdminPage<void>(
              context,
              const NewOrderScreen(),
              permission: Permission.createOrders,
            ),
          ),
      ],
      children: [
        AdminSearchField(
          controller: _search,
          hint: 'Search order id, table number or "takeaway"',
          onChanged: (value) => _filter(() => _query = value),
        ),
        const SizedBox(height: AppSpacing.md),
        FilterChipBar<_Period>(
          values: _Period.values,
          selected: _period,
          labelOf: (p) => p.label,
          onSelected: (p) => _filter(() => _period = p),
        ),
        const SizedBox(height: AppSpacing.sm),
        FilterChipBar<_TypeFilter>(
          values: _TypeFilter.values,
          selected: _type,
          labelOf: (t) => t.label,
          countOf: (t) => inScope.where(t.matches).length,
          onSelected: (t) => _filter(() => _type = t),
        ),
        const SizedBox(height: AppSpacing.sm),
        FilterChipBar<_StatusFilter>(
          values: _StatusFilter.values,
          selected: _status,
          labelOf: (s) => s.label,
          countOf: (s) => scoped.where(s.matches).length,
          onSelected: (s) => _filter(() => _status = s),
        ),
        const SizedBox(height: AppSpacing.lg),
        if (shown.isEmpty)
          const AdminEmpty(
            icon: Icons.receipt_long_outlined,
            title: 'No orders here',
            message: 'Try another filter or period.',
          )
        else
          for (final (index, order) in rows.indexed)
            FadeSlideIn(
              key: ValueKey(order.id),
              index: index,
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: AdminOrderCard(order: order),
              ),
            ),
        if (shown.isNotEmpty)
          _OrderPager(
            first: first + 1,
            last: first + rows.length,
            total: shown.length,
            page: page,
            pages: pages,
            onPage: (next) => setState(() => _page = next),
          ),
      ],
    );
  }
}

/// Order summary row used in lists and on the dashboard.
class AdminOrderCard extends StatelessWidget {
  const AdminOrderCard({super.key, required this.order, this.compact = false});

  final RestaurantOrder order;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final admin = context.watch<AdminSessionController>();
    final invoice = context.select<BillingController, Invoice?>(
      (billing) => billing.forOrder(order.id),
    );
    final busy = context.select<OrderController, bool>(
      (orders) => orders.isBusy(order.id),
    );
    final action = OrderAction.next(order.status, order.type);
    final names = order.lines.map((l) => '${l.quantity}× ${l.name}').toList();
    final age = order.ageInMinutes(DateTime.now());
    return Pressable(
      onTap: () => pushAdminPage<void>(
        context,
        AdminOrderDetailScreen(orderId: order.id),
        permission: Permission.viewOrders,
      ),
      scale: 0.99,
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: AppRadii.card,
          border: Border.all(
            color: order.status == OrderStatus.placed
                ? AppColors.accentRed.withValues(alpha: 0.5)
                : AppColors.divider,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _TableBadge(table: order.tableNumber),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              AppFormat.orderNumber(order.id),
                              style: AppTypography.cardTitle,
                            ),
                          ),
                          if (order.isDemoSample) ...[
                            const SizedBox(width: 6),
                            const DemoTag(label: 'SAMPLE'),
                          ],
                          if (order.source == OrderSource.staff) ...[
                            const SizedBox(width: 6),
                            const DemoTag(label: 'STAFF'),
                          ],
                        ],
                      ),
                      Text(
                        order.isActive
                            ? '${AppFormat.time(order.createdAt)} · ${AppFormat.minutes(age)} ago'
                            : AppFormat.dateTime(order.createdAt),
                        style: AppTypography.caption,
                      ),
                    ],
                  ),
                ),
                OrderStatusBadge(status: order.status, type: order.type),
              ],
            ),
            if (!compact) ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                names.take(3).join(', ') +
                    (names.length > 3 ? ' + ${names.length - 3} more' : ''),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodySecondary,
              ),
              if (order.specialInstructions.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(
                      Icons.sticky_note_2_outlined,
                      size: 14,
                      color: AppColors.warning,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        order.specialInstructions,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.caption.copyWith(
                          color: AppColors.warning,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                // Price and payment status wrap on narrow phones.
                Expanded(
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        CurrencyFormatter.format(order.bill.total),
                        style: AppTypography.price,
                      ),
                      if (invoice != null)
                        PaymentStatusBadge(status: invoice.status),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (action != null && action.allowedFor(admin))
                  SizedBox(
                    height: 36,
                    child: FilledButton.icon(
                      onPressed: busy
                          ? null
                          : () => advanceOrder(context, order),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        textStyle: AppTypography.label.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      icon: Icon(action.icon, size: 16),
                      label: Text(action.label),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _TableBadge extends StatelessWidget {
  const _TableBadge({required this.table});

  final int table;

  @override
  Widget build(BuildContext context) {
    final takeaway = OrderTables.isTakeaway(table);
    return Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            takeaway ? 'TAKEAWAY' : 'TABLE',
            style: AppTypography.overline.copyWith(
              color: Colors.white.withValues(alpha: 0.8),
              fontSize: takeaway ? 6 : 7.5,
              letterSpacing: takeaway ? 0.4 : 0.8,
            ),
          ),
          if (takeaway)
            const Icon(
              Icons.shopping_bag_rounded,
              color: Colors.white,
              size: 18,
              semanticLabel: 'Takeaway',
            )
          else
            Text(
              AppFormat.table(table),
              style: AppTypography.cardTitle.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                height: 1.1,
              ),
            ),
        ],
      ),
    );
  }
}
