import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/dependencies.dart';
import '../../app/routes.dart';
import '../../state/session_controller.dart';
import '../../state/shell_controller.dart';
import '../delivery/delivery_address_form.dart';
import '../legal/legal_widgets.dart';
import '../order_success/pay_at_counter.dart';

/// Screen 8: review before placing the order.
class OrderSummaryScreen extends StatefulWidget {
  const OrderSummaryScreen({super.key});

  @override
  State<OrderSummaryScreen> createState() => _OrderSummaryScreenState();
}

class _OrderSummaryScreenState extends State<OrderSummaryScreen> {
  /// Set once the order went through, so the emptied cart is not shown as an
  /// empty state while the success screen opens.
  bool _submitted = false;

  /// The documents the guest ticked (never ticked in advance).
  final Set<LegalDocumentKind> _ticked = {};

  /// Where a delivery order goes (delivery sessions only); null until the
  /// form is complete.
  DeliveryAddress? _address;

  /// The address used last time on this device, to start from.
  late final DeliveryAddress? _lastAddress = DeliveryAddressForm.restore(
    context.read<CustomerDependencies>().services.store,
  );

  @override
  void initState() {
    super.initState();
    // What this guest session still has to accept. The server checks it
    // again when the order is placed, so a failure here only means the
    // guest is asked after trying.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<LegalController>().refreshStatus().ignore();
    });
  }

  Future<void> _placeOrder() async {
    final navigator = Navigator.of(context);
    final orders = context.read<OrderController>();
    final legal = context.read<LegalController>();
    // The GPS ordering area: a fresh position, checked again right before
    // the order and sent with it (the server measures it once more).
    GuestPosition? location;
    try {
      location = await context
          .read<LocationAccessController>()
          .positionForOrder();
    } on LocationRefusedException catch (error) {
      if (!mounted) return;
      showAppSnackBar(context, error.message, icon: Icons.location_off_rounded);
      return;
    }
    if (!mounted) return;
    final pending = legal.status?.pending ?? const <LegalRequirement>[];
    if (pending.isNotEmpty) {
      try {
        await legal.accept(pending);
      } on LegalAcceptanceException catch (error) {
        if (!mounted) return;
        if (error.versionChanged) setState(_ticked.clear);
        showAppSnackBar(
          context,
          error.versionChanged
              ? '${error.message} Tick the box again once you have read it.'
              : error.message,
          icon: Icons.error_outline_rounded,
        );
        return;
      }
      if (!mounted) return;
    }
    final store = context.read<CustomerDependencies>().services.store;
    final delivery = context.read<SessionController>().isDelivery
        ? _address
        : null;
    try {
      final order = await orders.placeOrder(
        cart: context.read<CartController>(),
        tableNumber: context.read<SessionController>().tableNumber,
        location: location,
        delivery: delivery,
      );
      if (delivery != null) {
        await DeliveryAddressForm.remember(store, delivery);
      }
      _submitted = true;
      HapticFeedback.heavyImpact();
      navigator.pushNamedAndRemoveUntil(
        Routes.orderPlaced,
        (route) => route.settings.name == Routes.home,
        arguments: order.id,
      );
    } on CheckoutException catch (error) {
      if (error.error == CheckoutError.alreadyPlacing || !mounted) return;
      showAppSnackBar(
        context,
        // The server's reason when it gave one (e.g. prices changed).
        error.message,
        icon: Icons.error_outline_rounded,
      );
      final settings = context.read<SettingsController>();
      if (error.detail != null) {
        // The menu or prices changed on the server: show the current ones.
        context.read<CatalogController>().refresh().ignore();
        settings.load().ignore();
      }
      switch (error.error) {
        case CheckoutError.tableUnavailable ||
            CheckoutError.takeawayUnavailable ||
            CheckoutError.deliveryUnavailable:
          // Pick up the restaurant's current tables and takeaway setting,
          // then let the guest scan where they can order.
          settings.load().ignore();
          navigator.pushNamed(Routes.scan);
        case CheckoutError.missingTable || CheckoutError.sessionExpired:
          navigator.pushNamed(Routes.scan);
        case CheckoutError.legalAcceptanceRequired:
          // A version the guest has not accepted (perhaps just published):
          // show it with its checkbox.
          setState(_ticked.clear);
          legal.refreshStatus().ignore();
        case CheckoutError.itemsUnavailable || CheckoutError.offerUnavailable:
          // Back to the cart, where sold-out dishes and ended offers show
          // once the menu and coupons reload.
          navigator.maybePop();
        default:
          break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = context.watch<CartController>();
    final isPlacing = context.select<OrderController, bool>((o) => o.isPlacing);
    final table = context.select<SessionController, int?>((s) => s.tableNumber);
    final legal = context.watch<LegalController>();
    final pending = legal.status?.pending ?? const <LegalRequirement>[];
    final accepting = legal.isAccepting;
    final consented = pending.every((d) => _ticked.contains(d.kind));
    final isDelivery = table != null && OrderTables.isDelivery(table);
    final addressReady = !isDelivery || _address != null;
    final busy = isPlacing || accepting;

    if (cart.isEmpty) {
      return Scaffold(
        appBar: AppBar(
          leading: const AppBackButton(),
          title: const Text('Order Summary'),
        ),
        body: _submitted || isPlacing
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const QrPulseLoader(
                      size: 34,
                      color: AppColors.primary,
                      semanticLabel: 'Placing your order',
                    ),
                    const SizedBox(height: AppSpacing.md),
                    Text('Placing your order…', style: AppTypography.label),
                  ],
                ),
              )
            : EmptyState(
                icon: Icons.receipt_long_outlined,
                title: 'Nothing to review',
                message:
                    'Your cart is empty. Add a few dishes to place an order.',
                actionLabel: 'Browse Menu',
                onAction: () => AppNav.goToTab(context, ShellTab.menu),
              ),
      );
    }

    final bill = cart.bill;
    final instructions = cart.specialInstructions.trim();
    final demo = context.read<AppConfig>().demoMode;
    final offer = cart.appliedOffer;
    final offerNote = switch (cart.offerProblem) {
      null => null,
      OfferError.belowMinimum when offer != null =>
        '${offer.code} is not applied: add '
            '${CurrencyFormatter.format(offer.shortfall(cart.subtotal))} more '
            'to get ${offer.benefit}.',
      final OfferError problem => '${cart.offerCode}: ${problem.message}',
    };
    return PopScope(
      // Leaving mid-submission could hide the result of the order.
      canPop: !isPlacing,
      child: Scaffold(
        appBar: AppBar(
          leading: AppBackButton(onPressed: isPlacing ? () {} : null),
          title: const Text('Order Summary'),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.sm,
            AppSpacing.page,
            AppSpacing.xxl,
          ),
          children: [
            FadeSlideIn(child: _TableCard(table: table)),
            if (isDelivery) ...[
              const SizedBox(height: AppSpacing.lg),
              FadeSlideIn(
                index: 1,
                child: DeliveryAddressForm(
                  initial: _lastAddress,
                  enabled: !busy,
                  delivery: context.select<SettingsController, PublicDelivery>(
                    (s) => s.settings.delivery,
                  ),
                  onChanged: (value) {
                    if (value?.toJson().toString() !=
                        _address?.toJson().toString()) {
                      setState(() => _address = value);
                    }
                  },
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.xl),
            FadeSlideIn(
              index: 1,
              child: Text(
                'Your Items (${cart.totalQuantity})',
                style: AppTypography.sectionTitle,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            FadeSlideIn(
              index: 2,
              child: AppCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.xs,
                ),
                child: Column(
                  children: [
                    for (final (index, line) in cart.lines.indexed) ...[
                      if (index > 0) const Divider(),
                      _SummaryLine(line: line, saving: cart.savingFor(line.id)),
                    ],
                  ],
                ),
              ),
            ),
            if (instructions.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              FadeSlideIn(
                index: 3,
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.edit_note_rounded,
                            size: 20,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Flexible(
                            child: Text(
                              'Special Instructions',
                              style: AppTypography.cardTitle,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(instructions, style: AppTypography.bodySecondary),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
            FadeSlideIn(
              index: 4,
              child: AppCard(child: BillSummary(bill: bill)),
            ),
            if (offerNote != null) ...[
              const SizedBox(height: AppSpacing.md),
              _Note(icon: Icons.local_offer_outlined, text: offerNote),
            ],
            if (pending.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              FadeSlideIn(
                index: 5,
                child: LegalConsent(
                  pending: pending,
                  ticked: _ticked,
                  enabled: !busy,
                  onChanged: (kind, ticked) => setState(
                    () => ticked ? _ticked.add(kind) : _ticked.remove(kind),
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            FadeSlideIn(
              index: 5,
              child: _Note(
                icon: Icons.storefront_rounded,
                text: demo
                    ? 'Demo checkout: the order is saved on this device only '
                          'and no real restaurant is contacted. '
                          '${PayAtCounter.beforeOrdering}'
                    : isDelivery
                    ? PayAtCounter.deliveryBeforeOrdering
                    : PayAtCounter.beforeOrdering,
              ),
            ),
            if (legal.isAvailable && pending.isEmpty) ...[
              const SizedBox(height: AppSpacing.md),
              const LegalLinks(intro: 'Your order is placed under our'),
            ],
          ],
        ),
        bottomNavigationBar: DecoratedBox(
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(top: BorderSide(color: AppColors.border)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.page,
                AppSpacing.md,
                AppSpacing.page,
                AppSpacing.md,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (consented && !addressReady)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Text(
                        'Add the delivery address above to place your order.',
                        textAlign: TextAlign.center,
                        style: AppTypography.caption,
                      ),
                    ),
                  if (!consented)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Text(
                        pending.length == 1
                            ? 'Tick the box above to place your order.'
                            : 'Tick both boxes above to place your order.',
                        textAlign: TextAlign.center,
                        style: AppTypography.caption,
                      ),
                    ),
                  PrimaryButton(
                    label:
                        'Place Order · ${CurrencyFormatter.format(bill.total)}',
                    isLoading: busy,
                    onPressed: busy || !consented || !addressReady
                        ? null
                        : _placeOrder,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Where the order goes: the table it is served to, or takeaway to collect
/// at the counter.
class _TableCard extends StatelessWidget {
  const _TableCard({required this.table});

  final int? table;

  @override
  Widget build(BuildContext context) {
    final takeaway = table != null && OrderTables.isTakeaway(table!);
    final delivery = table != null && OrderTables.isDelivery(table!);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadii.xl),
        boxShadow: [
          BoxShadow(
            color: AppColors.deepRed.withValues(alpha: 0.28),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: BrandPanel(
        watermark: true,
        borderRadius: BorderRadius.circular(AppRadii.xl),
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Row(
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppRadii.lg),
                border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
              ),
              child: Icon(
                delivery
                    ? Icons.delivery_dining_rounded
                    : takeaway
                    ? Icons.shopping_bag_rounded
                    : Icons.table_restaurant_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
            const SizedBox(width: AppSpacing.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    delivery
                        ? 'Home delivery'
                        : takeaway
                        ? 'Takeaway'
                        : 'Serving to table',
                    style: AppTypography.caption.copyWith(
                      color: Colors.white.withValues(alpha: 0.8),
                    ),
                  ),
                  if (takeaway || delivery)
                    Text(
                      delivery
                          ? 'To the address below'
                          : 'Collect at the counter',
                      style: AppTypography.sectionTitle.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    )
                  else if (table == null)
                    Text(
                      'Not selected',
                      style: AppTypography.sectionTitle.copyWith(
                        color: Colors.white,
                      ),
                    )
                  else
                    LayeredGradientText(
                      AppFormat.table(table!),
                      style: AppTypography.headline.copyWith(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                      ),
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.white, AppColors.peach],
                      ),
                      baseColor: AppColors.depthOnRed,
                    ),
                ],
              ),
            ),
            if (table != null)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: AppRadii.pill,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.verified_rounded,
                      color: AppColors.success,
                      size: 16,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Confirmed',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.success,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.xs),
        Expanded(child: Text(text, style: AppTypography.caption)),
      ],
    );
  }
}

class _SummaryLine extends StatelessWidget {
  const _SummaryLine({required this.line, this.saving});

  final CartItem line;

  /// A special offer on the dish, or the combo's saving.
  final LineSaving? saving;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FoodImage(
            line.item.image,
            width: 42,
            height: 42,
            borderRadius: BorderRadius.circular(AppRadii.sm + 2),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    VegIndicator(isVeg: line.item.isVeg, size: 11),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        line.item.name,
                        style: AppTypography.label.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (line.optionLabels.isNotEmpty)
                  Text(
                    line.optionLabels.join(' · '),
                    style: AppTypography.caption.copyWith(fontSize: 11),
                  ),
                Text(
                  '${CurrencyFormatter.format(line.unitPrice)} each',
                  style: AppTypography.caption.copyWith(fontSize: 11),
                ),
                if (saving case final saving?)
                  Text(
                    '${saving.label}: '
                    '−${CurrencyFormatter.format(saving.amount)}',
                    style: AppTypography.caption.copyWith(
                      fontSize: 11,
                      color: AppColors.success,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: 36,
            child: Text(
              'x${line.quantity}',
              style: AppTypography.label.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ),
          SizedBox(
            width: 72,
            child: Text(
              CurrencyFormatter.format(line.lineTotal),
              textAlign: TextAlign.right,
              style: AppTypography.label.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
