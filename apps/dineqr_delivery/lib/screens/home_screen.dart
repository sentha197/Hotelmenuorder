import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/partner_app.dart';
import '../state/partner_controller.dart';
import '../widgets/partner_widgets.dart';
import 'delivery_screen.dart';
import 'history_screen.dart';
import 'profile_screen.dart';

/// The signed-in partner's app: today's work, past deliveries, profile.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: const [TodayTab(), HistoryScreen(), ProfileScreen()],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.delivery_dining_outlined),
            selectedIcon: Icon(Icons.delivery_dining_rounded),
            label: 'Today',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long_rounded),
            label: 'History',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline_rounded),
            selectedIcon: Icon(Icons.person_rounded),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}

/// Online switch, offers, the delivery in hand and today's figures.
class TodayTab extends StatelessWidget {
  const TodayTab({super.key});

  Future<void> _toggle(BuildContext context, bool value) async {
    final controller = context.read<PartnerController>();
    final messenger = ScaffoldMessenger.of(context);
    final problem = await controller.setOnline(value);
    if (problem != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  Future<void> _accept(BuildContext context, PartnerDelivery offer) async {
    final controller = context.read<PartnerController>();
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final problem = await controller.accept(offer.orderId);
    if (problem != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => DeliveryScreen(orderId: offer.orderId),
        ),
      ),
    );
  }

  Future<void> _reject(BuildContext context, PartnerDelivery offer) async {
    final controller = context.read<PartnerController>();
    final messenger = ScaffoldMessenger.of(context);
    final problem = await controller.reject(offer.orderId);
    if (problem != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  void _open(BuildContext context, String orderId) {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DeliveryScreen(orderId: orderId),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<PartnerController>();
    final partner = c.partner;
    final summary = c.summary;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: AppSpacing.lg,
        title: Row(
          children: [
            PartnerAvatar(name: partner?.name ?? '', size: 36),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    partner == null ? 'Hello' : 'Hi, ${partner.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.cardTitle,
                  ),
                  Text(
                    partner?.vehicleType.label ?? '',
                    style: AppTypography.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      body: RefreshIndicator(
        onRefresh: c.refresh,
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            if (partner != null && !partner.verified) ...[
              const NoticeBanner(
                icon: Icons.hourglass_top_rounded,
                text:
                    'The restaurant has not verified your account yet. You '
                    'can go online once they do.',
                color: AppColors.info,
                background: AppColors.infoSoft,
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            if (c.loadError case final error?) ...[
              NoticeBanner(icon: Icons.cloud_off_rounded, text: error),
              const SizedBox(height: AppSpacing.md),
            ],
            _OnlineCard(
              online: c.online,
              enabled: c.verified && !c.togglingOnline,
              busy: c.togglingOnline,
              onChanged: (v) => unawaited(_toggle(context, v)),
            ),
            const SizedBox(height: AppSpacing.md),
            const GpsStatusBanner(),
            for (final delivery in c.active) ...[
              const SectionHeader(
                padding: EdgeInsets.zero,
                title: 'Delivering now',
              ),
              const SizedBox(height: AppSpacing.sm),
              ActiveDeliveryCard(
                delivery: delivery,
                onOpen: () => _open(context, delivery.orderId),
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
            if (c.offers.isNotEmpty) ...[
              SectionHeader(
                padding: EdgeInsets.zero,
                title: c.offers.length == 1
                    ? 'New offer'
                    : '${c.offers.length} new offers',
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final offer in c.offers) ...[
                OfferCard(
                  key: ValueKey('offer-${offer.orderId}'),
                  offer: offer,
                  busy: c.isBusy(offer.orderId),
                  onAccept: () => unawaited(_accept(context, offer)),
                  onReject: () => unawaited(_reject(context, offer)),
                  onExpired: () => c.expire(offer.orderId),
                ),
                const SizedBox(height: AppSpacing.md),
              ],
            ] else if (c.active.isEmpty)
              _Waiting(online: c.online, verified: c.verified),
            const SizedBox(height: AppSpacing.md),
            const SectionHeader(padding: EdgeInsets.zero, title: 'Today'),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: StatTile(
                    label: 'Delivered',
                    value: '${summary?.deliveredToday ?? 0}',
                    icon: Icons.check_circle_outline_rounded,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: StatTile(
                    label: 'Earned',
                    value: money(summary?.earnedToday ?? 0),
                    icon: Icons.account_balance_wallet_outlined,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: StatTile(
                    label: 'Cash collected',
                    value: money(summary?.cashToday ?? 0),
                    icon: Icons.payments_outlined,
                  ),
                ),
              ],
            ),
            if ((summary?.cashToday ?? 0) > 0) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Hand the cash you collected to the restaurant.',
                style: AppTypography.caption.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _OnlineCard extends StatelessWidget {
  const _OnlineCard({
    required this.online,
    required this.enabled,
    required this.busy,
    required this.onChanged,
  });

  final bool online;
  final bool enabled;
  final bool busy;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final color = online ? PartnerColors.online : PartnerColors.offline;
    return PanelCard(
      color: online ? AppColors.successSoft : Colors.white,
      borderColor: color.withValues(alpha: 0.4),
      onTap: enabled ? () => onChanged(!online) : null,
      child: Row(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: 14,
            height: 14,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  online ? 'You are online' : 'You are offline',
                  style: AppTypography.cardTitle,
                ),
                Text(
                  online
                      ? 'You will get delivery offers near you.'
                      : 'Go online to receive delivery offers.',
                  style: AppTypography.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (busy)
            const SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            )
          else
            Switch(
              key: const ValueKey('online-switch'),
              value: online,
              onChanged: enabled ? onChanged : null,
            ),
        ],
      ),
    );
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting({required this.online, required this.verified});

  final bool online;
  final bool verified;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
      child: Column(
        children: [
          Icon(
            online ? Icons.radar_rounded : Icons.bedtime_outlined,
            size: 48,
            color: AppColors.textMuted,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            online ? 'Waiting for orders' : 'No offers while offline',
            style: AppTypography.cardTitle,
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            online
                ? 'New orders appear here. Keep the app open in the '
                      'background.'
                : verified
                ? 'Switch on above when you are ready to deliver.'
                : 'You can go online once the restaurant verifies you.',
            textAlign: TextAlign.center,
            style: AppTypography.bodySecondary,
          ),
        ],
      ),
    );
  }
}
