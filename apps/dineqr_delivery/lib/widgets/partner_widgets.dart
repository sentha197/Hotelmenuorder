import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/partner_gps.dart';
import '../state/location_tracker.dart';

String money(int paise) => CurrencyFormatter.format(Money(paise));

/// A delivery's status in the partner's words.
String partnerStatus(DeliveryStatus status) => switch (status) {
  DeliveryStatus.pending || DeliveryStatus.offered => 'New offer',
  DeliveryStatus.assigned => 'Going to restaurant',
  DeliveryStatus.arrivedAtRestaurant => 'At restaurant',
  DeliveryStatus.pickedUp => 'Picked up',
  DeliveryStatus.onTheWay => 'On the way',
  DeliveryStatus.arrivingSoon => 'Almost there',
  DeliveryStatus.arrivedAtCustomer => 'At customer',
  DeliveryStatus.delivered => 'Delivered',
  DeliveryStatus.cancelled => 'Cancelled',
};

/// [DeliveryStatusPill] with the partner's wording.
class PartnerStatusPill extends StatelessWidget {
  const PartnerStatusPill({required this.status, super.key});

  final DeliveryStatus status;

  @override
  Widget build(BuildContext context) =>
      DeliveryStatusPill(status: status, label: partnerStatus(status));
}

/// A white card with the app's border.
class PanelCard extends StatelessWidget {
  const PanelCard({
    required this.child,
    super.key,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.color = Colors.white,
    this.borderColor = const Color(0xFFE7E1DF),
    this.onTap,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color color;
  final Color borderColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadii.card,
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// A coloured notice with an optional action.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({
    required this.icon,
    required this.text,
    super.key,
    this.color = AppColors.warning,
    this.background = AppColors.warningSoft,
    this.action,
    this.onAction,
  });

  final IconData icon;
  final String text;
  final Color color;
  final Color background;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(color: background, borderRadius: AppRadii.card),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: AppTypography.bodySecondary.copyWith(
                color: AppColors.textPrimary,
              ),
            ),
          ),
          if (action != null)
            TextButton(onPressed: onAction, child: Text(action!)),
        ],
      ),
    );
  }
}

/// What is wrong with location sharing, if anything.
class GpsStatusBanner extends StatelessWidget {
  const GpsStatusBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final tracker = context.watch<LocationTracker>();
    if (!tracker.wanted) return const SizedBox.shrink();
    final access = tracker.access;
    final Widget banner;
    if (tracker.blocked && access != null) {
      final settings =
          access == GpsAccess.deniedForever || access == GpsAccess.serviceOff;
      banner = NoticeBanner(
        icon: Icons.location_off_rounded,
        text: access.problem,
        color: AppColors.error,
        background: AppColors.primarySoft,
        action: settings ? 'Settings' : 'Allow',
        onAction: () =>
            unawaited(settings ? tracker.openSettings() : tracker.retry()),
      );
    } else if (tracker.mocked) {
      banner = const NoticeBanner(
        icon: Icons.gpp_bad_outlined,
        text:
            'This phone is using a mock-location app. Turn it off: fake '
            'positions are not shared.',
        color: AppColors.error,
        background: AppColors.primarySoft,
      );
    } else if (tracker.offline && tracker.pending > 0) {
      banner = NoticeBanner(
        icon: Icons.cloud_off_rounded,
        text:
            'No connection. ${tracker.pending} position'
            '${tracker.pending == 1 ? '' : 's'} will be sent when you are '
            'back online.',
      );
    } else if (tracker.weakSignal) {
      banner = const NoticeBanner(
        icon: Icons.gps_not_fixed_rounded,
        text: 'Weak GPS signal. Move to an open area if you can.',
        color: AppColors.info,
        background: AppColors.infoSoft,
      );
    } else if (tracker.running && tracker.lastFix == null) {
      banner = const NoticeBanner(
        icon: Icons.gps_not_fixed_rounded,
        text: 'Finding your location…',
        color: AppColors.info,
        background: AppColors.infoSoft,
      );
    } else {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: banner,
    );
  }
}

/// A small figure with its label.
class StatTile extends StatelessWidget {
  const StatTile({
    required this.label,
    required this.value,
    required this.icon,
    super.key,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return PanelCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: AppColors.primary),
          const SizedBox(height: AppSpacing.xs),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: AppTypography.sectionTitle),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.caption.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Seconds left on an offer, ticking.
class OfferCountdown extends StatefulWidget {
  const OfferCountdown({
    required this.expiresAt,
    required this.onExpired,
    super.key,
    this.clock = DateTime.now,
  });

  final DateTime expiresAt;
  final VoidCallback onExpired;
  final DateTime Function() clock;

  @override
  State<OfferCountdown> createState() => _OfferCountdownState();
}

class _OfferCountdownState extends State<OfferCountdown> {
  Timer? _timer;

  int get _left => widget.expiresAt.difference(widget.clock()).inSeconds;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_left <= 0) {
        _timer?.cancel();
        widget.onExpired();
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = _left.clamp(0, 3600);
    final urgent = left <= 15;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: urgent ? AppColors.primarySoft : AppColors.orangeSoft,
        borderRadius: AppRadii.pill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.timer_outlined,
            size: 14,
            color: urgent ? AppColors.primary : AppColors.orangeText,
          ),
          const SizedBox(width: 4),
          Text(
            '${left}s',
            style: AppTypography.label.copyWith(
              color: urgent ? AppColors.primary : AppColors.orangeText,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// A new order offered to the partner.
class OfferCard extends StatelessWidget {
  const OfferCard({
    required this.offer,
    required this.busy,
    required this.onAccept,
    required this.onReject,
    required this.onExpired,
    super.key,
  });

  final PartnerDelivery offer;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onReject;
  final VoidCallback onExpired;

  @override
  Widget build(BuildContext context) {
    final expires = offer.expiresAt;
    return PanelCard(
      borderColor: AppColors.primary.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.delivery_dining_rounded,
                color: AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'New order #${offer.orderId}',
                  style: AppTypography.cardTitle,
                ),
              ),
              if (expires != null)
                OfferCountdown(expiresAt: expires, onExpired: onExpired),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _Leg(
            icon: Icons.storefront_rounded,
            title: offer.pickup.name,
            subtitle: offer.pickupDistanceMeters == null
                ? offer.pickup.address
                : '${formatDistance(offer.pickupDistanceMeters!)} away · '
                      '${offer.pickup.address}',
          ),
          const SizedBox(height: AppSpacing.sm),
          _Leg(
            icon: Icons.location_on_rounded,
            title: offer.drop.address.isEmpty ? 'Customer' : offer.drop.address,
            subtitle:
                '${formatDistance(offer.distanceMeters)} · about '
                '${offer.estimatedMinutes} min',
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              _Chip(
                '${offer.itemCount} item${offer.itemCount == 1 ? '' : 's'}',
              ),
              if (offer.earning > 0) _Chip('Earn ${money(offer.earning)}'),
              if (offer.isCashOnDelivery)
                _Chip('Collect ${money(offer.amountDue)}', strong: true)
              else
                const _Chip('Paid online'),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: busy ? null : onReject,
                  child: const Text('Reject'),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                flex: 2,
                child: PrimaryButton(
                  label: 'Accept',
                  height: 46,
                  isLoading: busy,
                  onPressed: busy ? null : onAccept,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A delivery the partner holds.
class ActiveDeliveryCard extends StatelessWidget {
  const ActiveDeliveryCard({
    required this.delivery,
    required this.onOpen,
    super.key,
  });

  final PartnerDelivery delivery;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final target = delivery.target;
    final toCustomer = delivery.status.isPickedUp;
    return PanelCard(
      onTap: onOpen,
      borderColor: AppColors.success.withValues(alpha: 0.4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Order #${delivery.orderId}',
                  style: AppTypography.cardTitle,
                ),
              ),
              PartnerStatusPill(status: delivery.status),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _Leg(
            icon: toCustomer
                ? Icons.location_on_rounded
                : Icons.storefront_rounded,
            title: toCustomer ? 'Deliver to' : 'Pick up at ${target.name}',
            subtitle: target.address,
          ),
          if (!toCustomer && !delivery.isReady) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'The kitchen is still preparing this order.',
              style: AppTypography.caption.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () =>
                      unawaited(DeliveryActions.navigate(target.point)),
                  icon: const Icon(Icons.navigation_rounded, size: 18),
                  label: const Text('Navigate'),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: FilledButton.icon(
                  onPressed: onOpen,
                  icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                  label: const Text('Open'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Leg extends StatelessWidget {
  const _Leg({required this.icon, required this.title, required this.subtitle});

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: AppTypography.body),
              if (subtitle.isNotEmpty)
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {this.strong = false});

  final String text;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: strong ? AppColors.warningSoft : AppColors.softWhite,
        borderRadius: AppRadii.pill,
        border: Border.all(color: const Color(0xFFE7E1DF)),
      ),
      child: Text(
        text,
        style: AppTypography.caption.copyWith(
          color: strong ? AppColors.warning : AppColors.textPrimary,
          fontWeight: strong ? FontWeight.w600 : null,
        ),
      ),
    );
  }
}
