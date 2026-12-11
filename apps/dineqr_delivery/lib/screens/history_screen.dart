import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/partner_controller.dart';
import '../widgets/partner_widgets.dart';

enum _Range {
  today('Today', 0),
  week('7 days', 6),
  month('30 days', 29);

  const _Range(this.label, this.daysBack);

  final String label;
  final int daysBack;
}

/// Finished deliveries, with what was earned and collected.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  var _range = _Range.today;
  List<PartnerDelivery>? _items;
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final now = DateTime.now();
    final from = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: _range.daysBack));
    try {
      final items = await context.read<PartnerController>().history(from: from);
      if (mounted) setState(() => _items = items);
    } on ApiException catch (error) {
      if (mounted) {
        setState(
          () => _error = error.isOffline
              ? 'No connection. Pull down to try again.'
              : error.message,
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final delivered = [
      for (final d in items ?? const <PartnerDelivery>[])
        if (d.status == DeliveryStatus.delivered) d,
    ];
    final earned = delivered.fold<int>(0, (sum, d) => sum + d.earning);
    return Scaffold(
      appBar: AppBar(title: const Text('History')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            SegmentedButton<_Range>(
              segments: [
                for (final r in _Range.values)
                  ButtonSegment(value: r, label: Text(r.label)),
              ],
              selected: {_range},
              onSelectionChanged: (s) {
                setState(() => _range = s.first);
                unawaited(_load());
              },
            ),
            const SizedBox(height: AppSpacing.lg),
            Row(
              children: [
                Expanded(
                  child: StatTile(
                    label: 'Delivered',
                    value: '${delivered.length}',
                    icon: Icons.check_circle_outline_rounded,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: StatTile(
                    label: 'Earned',
                    value: money(earned),
                    icon: Icons.account_balance_wallet_outlined,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            if (_error case final error?)
              NoticeBanner(icon: Icons.cloud_off_rounded, text: error)
            else if (items == null)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.xxl),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
                child: Text(
                  'No deliveries in this period.',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodySecondary,
                ),
              )
            else
              for (final d in items) ...[
                _HistoryRow(delivery: d),
                const SizedBox(height: AppSpacing.sm),
              ],
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.delivery});

  final PartnerDelivery delivery;

  @override
  Widget build(BuildContext context) {
    final at = delivery.deliveredAt ?? delivery.placedAt;
    return PanelCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Order #${delivery.orderId}',
                  style: AppTypography.cardTitle,
                ),
                Text(
                  '${AppFormat.dateTime(at)} · '
                  '${formatDistance(delivery.distanceMeters)}',
                  style: AppTypography.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                if (delivery.drop.address.isNotEmpty)
                  Text(
                    delivery.drop.address,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              PartnerStatusPill(status: delivery.status),
              if (delivery.status == DeliveryStatus.delivered &&
                  delivery.earning > 0)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xxs),
                  child: Text(
                    money(delivery.earning),
                    style: AppTypography.cardTitle,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
