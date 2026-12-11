import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_delivery_ui/dineqr_delivery_ui.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/dependencies.dart';
import '../order_success/pay_at_counter.dart';
import 'delivery_tracking_controller.dart';

/// Live tracking of a delivery order: the partner on the map with the road
/// route and ETA from the server, their details, the delivery code, the
/// timeline and ways to reach the partner or the restaurant.
///
/// Everything shown comes from the server: positions are the partner's
/// phone GPS as the server accepted it, the ETA is the server's (Google
/// Routes, or a straight-line estimate it labels as such).
class DeliveryTrackingScreen extends StatefulWidget {
  const DeliveryTrackingScreen({
    super.key,
    required this.order,
    this.controller,
  });

  final RestaurantOrder order;

  /// For tests; otherwise made from the app's backend.
  final DeliveryTrackingController? controller;

  @override
  State<DeliveryTrackingScreen> createState() => _DeliveryTrackingScreenState();
}

class _DeliveryTrackingScreenState extends State<DeliveryTrackingScreen> {
  late final DeliveryTrackingController _controller =
      widget.controller ?? _create();
  StreamSubscription<String>? _changes;

  DeliveryTrackingController _create() {
    final backend = context.read<CustomerDependencies>().backend!;
    return DeliveryTrackingController(
      orderId: widget.order.id,
      api: backend.delivery!,
      realtime: backend.deliveryRealtime,
    );
  }

  @override
  void initState() {
    super.initState();
    _changes = _controller.statusChanges.listen((title) {
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      showAppSnackBar(context, title, icon: Icons.delivery_dining_rounded);
    });
    unawaited(_controller.start());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final tracking = _controller.tracking;
        if (tracking == null) {
          return Scaffold(
            appBar: AppBar(
              leading: const AppBackButton(),
              title: const Text('Track Delivery'),
            ),
            body: _controller.error != null && !_controller.isLoading
                ? EmptyState(
                    icon: Icons.cloud_off_rounded,
                    title: 'Tracking unavailable',
                    message: _controller.error is ApiException
                        ? (_controller.error! as ApiException).message
                        : 'The delivery could not be loaded.',
                    actionLabel: 'Try Again',
                    onAction: _controller.refresh,
                  )
                : const Center(
                    child: QrPulseLoader(
                      size: 34,
                      color: AppColors.primary,
                      semanticLabel: 'Loading your delivery',
                    ),
                  ),
          );
        }
        return _TrackingView(
          order: widget.order,
          tracking: tracking,
          controller: _controller,
        );
      },
    );
  }
}

class _TrackingView extends StatelessWidget {
  const _TrackingView({
    required this.order,
    required this.tracking,
    required this.controller,
  });

  final RestaurantOrder order;
  final DeliveryTracking tracking;
  final DeliveryTrackingController controller;

  List<MapPin> get _pins {
    final location = tracking.partnerLocation;
    return [
      MapPin(
        id: 'restaurant',
        point: tracking.restaurant.point,
        kind: MapPinKind.restaurant,
        label: tracking.restaurant.name,
      ),
      MapPin(
        id: 'home',
        point: tracking.destination.point,
        kind: MapPinKind.destination,
        label: 'Delivery location',
      ),
      if (location != null)
        MapPin(
          id: 'partner',
          point: location.point,
          kind: MapPinKind.partner,
          label: tracking.partner?.name ?? 'Delivery partner',
          heading: location.heading,
          stale: location.isStaleAt(DateTime.now()),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final route = tracking.route;
    final location = tracking.partnerLocation;
    final target = route?.leg == 'toRestaurant'
        ? tracking.restaurant.point
        : tracking.destination.point;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: Scaffold(
        body: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: height * 0.62,
              child: DeliveryMap(
                pins: _pins,
                route: route?.points ?? const [],
                straightLine:
                    location != null && (route == null || route.isEstimate)
                    ? (location.point, target)
                    : null,
                followPinId: location == null ? null : 'partner',
                padding: const EdgeInsets.fromLTRB(40, 90, 40, 60),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Row(
                  children: [
                    const _FloatingBack(),
                    const Spacer(),
                    _LiveBadge(
                      live: controller.isLive,
                      stale: location?.isStaleAt(DateTime.now()) ?? false,
                      tracking: tracking.tracking,
                    ),
                  ],
                ),
              ),
            ),
            DraggableScrollableSheet(
              initialChildSize: 0.45,
              minChildSize: 0.38,
              maxChildSize: 0.92,
              builder: (context, scroll) => DecoratedBox(
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(AppRadii.xxl),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black26,
                      blurRadius: 18,
                      offset: Offset(0, -4),
                    ),
                  ],
                ),
                child: RefreshIndicator(
                  onRefresh: controller.refresh,
                  child: ListView(
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.page,
                      AppSpacing.sm,
                      AppSpacing.page,
                      AppSpacing.xxl,
                    ),
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: AppSpacing.md),
                          decoration: const BoxDecoration(
                            color: AppColors.inactive,
                            borderRadius: AppRadii.pill,
                          ),
                        ),
                      ),
                      _Headline(tracking: tracking),
                      if (tracking.partner != null) ...[
                        const SizedBox(height: AppSpacing.lg),
                        PartnerCard(
                          partner: tracking.partner!,
                          onCall:
                              tracking.partner!.phone == null ||
                                  tracking.status.isFinished
                              ? null
                              : () => _call(context, tracking.partner!.phone!),
                          onChat: tracking.status.isFinished
                              ? null
                              : () => _chat(context),
                        ),
                      ],
                      if (tracking.handoverCode != null &&
                          !tracking.status.isFinished) ...[
                        const SizedBox(height: AppSpacing.lg),
                        HandoverCodeCard(code: tracking.handoverCode!),
                      ],
                      if (tracking.canRate) ...[
                        const SizedBox(height: AppSpacing.lg),
                        _RateDelivery(controller: controller),
                      ] else if (tracking.rating != null) ...[
                        const SizedBox(height: AppSpacing.lg),
                        _Rated(rating: tracking.rating!),
                      ],
                      if (tracking.status == DeliveryStatus.cancelled &&
                          (tracking.cancelReason ?? '').isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.lg),
                        Text(
                          'Reason: ${tracking.cancelReason}',
                          style: AppTypography.bodySecondary,
                        ),
                      ],
                      const SizedBox(height: AppSpacing.xl),
                      Text(
                        'Delivery status',
                        style: AppTypography.sectionTitle,
                      ),
                      const SizedBox(height: AppSpacing.md),
                      DeliveryTimelineView(steps: tracking.timeline),
                      const SizedBox(height: AppSpacing.xl),
                      _Destination(tracking: tracking),
                      const SizedBox(height: AppSpacing.lg),
                      if (tracking.status != DeliveryStatus.cancelled)
                        PayAtCounterNotice(
                          total: Money(
                            tracking.amountDue > 0
                                ? tracking.amountDue
                                : order.bill.total.paise,
                          ),
                          message: tracking.amountDue > 0
                              ? PayAtCounter.deliveryReminder
                              : 'This order is paid.',
                        ),
                      const SizedBox(height: AppSpacing.lg),
                      _HelpActions(tracking: tracking, controller: controller),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _call(BuildContext context, String phone) async {
    if (!await DeliveryActions.call(phone) && context.mounted) {
      showAppSnackBar(context, 'Calling is not available on this device.');
    }
  }

  void _chat(BuildContext context) => DeliveryChatSheet.show(
    context,
    title: 'Chat with ${tracking.partner?.name ?? 'your delivery partner'}',
    me: 'customer',
    load: controller.loadMessages,
    send: controller.sendMessage,
    updates: controller.messages,
  );
}

class _FloatingBack extends StatelessWidget {
  const _FloatingBack();

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      elevation: 3,
      child: IconButton(
        tooltip: 'Back',
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: () => Navigator.of(context).maybePop(),
      ),
    );
  }
}

/// Whether the map is live: connected and receiving fresh positions.
class _LiveBadge extends StatelessWidget {
  const _LiveBadge({
    required this.live,
    required this.stale,
    required this.tracking,
  });

  final bool live;
  final bool stale;
  final bool tracking;

  @override
  Widget build(BuildContext context) {
    if (!tracking) return const SizedBox.shrink();
    final (color, text) = !live
        ? (AppColors.warning, 'Reconnecting…')
        : stale
        ? (AppColors.warning, 'Waiting for GPS signal')
        : (AppColors.success, 'Live');
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: AppRadii.pill,
        boxShadow: AppShadows.soft,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(text, style: AppTypography.caption.copyWith(color: color)),
        ],
      ),
    );
  }
}

class _Headline extends StatelessWidget {
  const _Headline({required this.tracking});

  final DeliveryTracking tracking;

  @override
  Widget build(BuildContext context) {
    final route = tracking.route;
    final eta = route != null && tracking.tracking ? route : null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tracking.headline, style: AppTypography.screenTitle),
              const SizedBox(height: AppSpacing.xxs),
              Row(
                children: [
                  DeliveryStatusPill(
                    status: tracking.status,
                    label: tracking.statusLabel,
                  ),
                  if (eta != null) ...[
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Text(
                        '${formatDistance(eta.distanceMeters)} away'
                        '${eta.isEstimate ? ' · estimate' : ''}',
                        style: AppTypography.caption.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        if (eta != null)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              gradient: AppColors.brandGradient,
              borderRadius: BorderRadius.circular(AppRadii.lg),
            ),
            child: Column(
              children: [
                Text(
                  '${eta.etaMinutes}',
                  style: AppTypography.headline.copyWith(
                    color: Colors.white,
                    height: 1,
                  ),
                ),
                Text(
                  eta.etaMinutes == 1 ? 'min' : 'mins',
                  style: AppTypography.caption.copyWith(color: Colors.white),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Destination extends StatelessWidget {
  const _Destination({required this.tracking});

  final DeliveryTracking tracking;

  @override
  Widget build(BuildContext context) {
    final d = tracking.destination;
    return AppCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.home_rounded, color: AppColors.info),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Delivering to ${d.name}', style: AppTypography.cardTitle),
                const SizedBox(height: 2),
                Text(d.address, style: AppTypography.bodySecondary),
                if (d.landmark.isNotEmpty)
                  Text('Landmark: ${d.landmark}', style: AppTypography.caption),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HelpActions extends StatelessWidget {
  const _HelpActions({required this.tracking, required this.controller});

  final DeliveryTracking tracking;
  final DeliveryTrackingController controller;

  @override
  Widget build(BuildContext context) {
    final phone = tracking.restaurant.phone;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (phone != null && phone.isNotEmpty)
          SecondaryButton(
            label: 'Call the Restaurant',
            icon: Icons.storefront_rounded,
            onPressed: () => DeliveryActions.call(phone),
          ),
        const SizedBox(height: AppSpacing.sm),
        TextButton.icon(
          onPressed: () => _report(context),
          icon: const Icon(Icons.report_problem_outlined),
          label: const Text('Report a problem with this delivery'),
          style: TextButton.styleFrom(foregroundColor: AppColors.error),
        ),
      ],
    );
  }

  Future<void> _report(BuildContext context) async {
    final text = TextEditingController();
    final body = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Report a problem'),
        content: TextField(
          controller: text,
          autofocus: true,
          maxLength: 500,
          minLines: 3,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: 'What went wrong? The restaurant will see this.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(text.text.trim()),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    text.dispose();
    if (body == null || body.isEmpty || !context.mounted) return;
    try {
      await controller.reportIssue(body);
      if (context.mounted) {
        showAppSnackBar(
          context,
          'Sent to the restaurant. They will contact you.',
          icon: Icons.check_circle_rounded,
        );
      }
    } on ApiException catch (error) {
      if (context.mounted) showAppSnackBar(context, error.message);
    }
  }
}

class _RateDelivery extends StatefulWidget {
  const _RateDelivery({required this.controller});

  final DeliveryTrackingController controller;

  @override
  State<_RateDelivery> createState() => _RateDeliveryState();
}

class _RateDeliveryState extends State<_RateDelivery> {
  int _rating = 0;
  final _comment = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() => _sending = true);
    try {
      await widget.controller.rate(_rating, _comment.text.trim());
      if (mounted) {
        showAppSnackBar(
          context,
          'Thanks for rating your delivery!',
          icon: Icons.star_rounded,
        );
      }
    } on ApiException catch (error) {
      if (mounted) showAppSnackBar(context, error.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('How was your delivery?', style: AppTypography.cardTitle),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              for (var star = 1; star <= 5; star++)
                IconButton(
                  tooltip: '$star star${star == 1 ? '' : 's'}',
                  onPressed: () => setState(() => _rating = star),
                  icon: Icon(
                    star <= _rating
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    color: AppColors.gold,
                    size: 32,
                  ),
                ),
            ],
          ),
          TextField(
            controller: _comment,
            maxLength: 300,
            decoration: const InputDecoration(
              hintText: 'Anything to add? (optional)',
              counterText: '',
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          PrimaryButton(
            label: 'Submit Rating',
            height: 46,
            isLoading: _sending,
            onPressed: _rating == 0 ? null : _send,
          ),
        ],
      ),
    );
  }
}

class _Rated extends StatelessWidget {
  const _Rated({required this.rating});

  final int rating;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var star = 1; star <= 5; star++)
          Icon(
            star <= rating ? Icons.star_rounded : Icons.star_outline_rounded,
            color: AppColors.gold,
          ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child: Text(
            'You rated this delivery',
            style: AppTypography.caption,
          ),
        ),
      ],
    );
  }
}
