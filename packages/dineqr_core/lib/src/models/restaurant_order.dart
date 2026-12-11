import '../utils/currency.dart';
import 'cart_item.dart';
import 'delivery.dart';
import 'geofence.dart';
import 'offer_pricing.dart';
import 'order_feedback.dart';
import 'order_status.dart';
import 'order_type.dart';
import 'pricing.dart';

/// One dish inside an ordered combo.
class ComboPart {
  const ComboPart({
    required this.itemId,
    required this.name,
    required this.quantity,
  });

  factory ComboPart.fromJson(Map<String, dynamic> json) => ComboPart(
    itemId: json['itemId'] as String,
    name: json['name'] as String? ?? '',
    quantity: json['quantity'] as int? ?? 1,
  );

  final String itemId;
  final String name;
  final int quantity;

  Map<String, dynamic> toJson() => {
    'itemId': itemId,
    'name': name,
    'quantity': quantity,
  };
}

/// Immutable snapshot of one ordered dish (or combo), frozen at checkout time
/// so later menu, offer or cart changes never alter order history.
class OrderLine {
  const OrderLine({
    required this.itemId,
    required this.name,
    required this.image,
    required this.isVeg,
    required this.unitPrice,
    required this.quantity,
    this.options = const [],
    this.categoryId = '',
    this.categoryName = '',
    this.comboId,
    this.comboItems = const [],
    this.discount = Money.zero,
    this.discountLabel,
    this.promotionId,
  });

  /// [saving]: what the line saves, from the cart's quote.
  factory OrderLine.fromCartItem(CartItem line, {LineSaving? saving}) =>
      OrderLine(
        itemId: line.item.id,
        name: line.item.name,
        image: line.item.image,
        isVeg: line.item.isVeg,
        unitPrice: line.unitPrice,
        quantity: line.quantity,
        options: List.unmodifiable(line.optionLabels),
        categoryId: line.item.category.id,
        categoryName: line.item.category.label,
        comboId: line.combo?.combo.id,
        comboItems: [
          for (final dish in line.combo?.dishes ?? const [])
            ComboPart(
              itemId: dish.item.id,
              name: dish.item.name,
              quantity: dish.quantity,
            ),
        ],
        discount: saving?.amount ?? Money.zero,
        discountLabel: saving?.label,
        promotionId: saving?.promotionId,
      );

  factory OrderLine.fromJson(Map<String, dynamic> json) => OrderLine(
    itemId: json['itemId'] as String,
    name: json['name'] as String,
    image: json['image'] as String,
    isVeg: json['isVeg'] as bool,
    unitPrice: Money(json['unitPrice'] as int),
    quantity: json['quantity'] as int,
    options: List.unmodifiable(
      (json['options'] as List? ?? const []).cast<String>(),
    ),
    categoryId: json['categoryId'] as String? ?? '',
    categoryName: json['categoryName'] as String? ?? '',
    comboId: json['comboId'] as String?,
    comboItems: List.unmodifiable([
      for (final part in json['comboItems'] as List? ?? const [])
        ComboPart.fromJson(part as Map<String, dynamic>),
    ]),
    discount: Money(json['discount'] as int? ?? 0),
    discountLabel: json['discountLabel'] as String?,
    promotionId: json['promotionId'] as String?,
  );

  final String itemId;
  final String name;
  final String image;
  final bool isVeg;

  /// The full price of one unit (a combo's dishes bought separately).
  final Money unitPrice;
  final int quantity;

  /// The chosen options, or a combo's dishes (`2 × Punjabi Samosa`).
  final List<String> options;

  /// Category at the time of ordering (empty for orders saved before
  /// categories were recorded).
  final String categoryId;
  final String categoryName;

  /// Set when the line is a combo ([itemId] is then the combo's id).
  final String? comboId;
  final List<ComboPart> comboItems;

  /// The saving on the whole line (a special offer, or the combo's), from
  /// the promotion [promotionId].
  final Money discount;
  final String? discountLabel;
  final String? promotionId;

  bool get isCombo => comboId != null;

  bool get hasDiscount => !discount.isZero;

  /// [lineTotal] before any saving.
  Money get lineTotal => unitPrice * quantity;

  /// What the line costs after its saving (before the coupon, service
  /// charge and tax).
  Money get netTotal => lineTotal - discount;

  Map<String, dynamic> toJson() => {
    'itemId': itemId,
    'name': name,
    'image': image,
    'isVeg': isVeg,
    'unitPrice': unitPrice.paise,
    'quantity': quantity,
    'options': options,
    if (categoryId.isNotEmpty) 'categoryId': categoryId,
    if (categoryName.isNotEmpty) 'categoryName': categoryName,
    if (comboId != null) 'comboId': comboId,
    if (comboItems.isNotEmpty)
      'comboItems': [for (final part in comboItems) part.toJson()],
    if (hasDiscount) 'discount': discount.paise,
    if (hasDiscount && discountLabel != null) 'discountLabel': discountLabel,
    if (hasDiscount && promotionId != null) 'promotionId': promotionId,
  };
}

/// Where an order came from.
enum OrderSource {
  /// Placed by the guest in the customer app on this device.
  guest,

  /// Entered by staff in the admin dashboard.
  staff,

  /// Seed data for the demo dashboard and reports.
  demoSeed;

  static OrderSource parse(String? name) => OrderSource.values.firstWhere(
    (source) => source.name == name,
    orElse: () => OrderSource.guest,
  );
}

/// What a server needs to price an order itself: dish ids, quantities and
/// options as chosen (never prices), the offer code and an idempotency key
/// so a retried submission cannot create a second order.
class OrderRequest {
  const OrderRequest({
    required this.lines,
    required this.idempotencyKey,
    this.offerCode,
    this.location,
    this.delivery,
  });

  /// `{itemId, quantity, options}` per cart line (CartItem.toJson).
  final List<Map<String, dynamic>> lines;
  final String idempotencyKey;
  final String? offerCode;

  /// The guest's position, for the GPS ordering area (checked by the
  /// server).
  final GuestPosition? location;

  /// Where a delivery order goes (delivery sessions only).
  final DeliveryAddress? delivery;
}

/// Everything needed to submit a new order.
class OrderDraft {
  OrderDraft({
    required this.tableNumber,
    required Iterable<OrderLine> lines,
    required this.bill,
    required this.specialInstructions,
    required this.estimatedPrepMinutes,
    this.source = OrderSource.guest,
    this.request,
  }) : lines = List.unmodifiable(lines);

  /// The table, [OrderTables.takeaway] or [OrderTables.delivery].
  final int tableNumber;

  OrderType get type => OrderTables.typeOf(tableNumber);

  /// The lines and [bill] as the guest saw them. A server prices the order
  /// again from [request] and refuses it if the total changed.
  final List<OrderLine> lines;
  final BillBreakdown bill;
  final String specialInstructions;
  final int estimatedPrepMinutes;
  final OrderSource source;
  final OrderRequest? request;
}

class RestaurantOrder {
  RestaurantOrder({
    required this.id,
    required this.tableNumber,
    required this.createdAt,
    required Iterable<OrderLine> lines,
    required this.bill,
    required this.specialInstructions,
    required this.status,
    required Map<OrderStatus, DateTime> statusTimes,
    required this.estimatedReadyAt,
    this.feedback,
    this.isDemoSample = false,
    this.source = OrderSource.guest,
    this.cancelReason = '',
    this.delivery,
  }) : lines = List.unmodifiable(lines),
       statusTimes = Map.unmodifiable(statusTimes);

  factory RestaurantOrder.fromJson(Map<String, dynamic> json) {
    final times = <OrderStatus, DateTime>{};
    (json['statusTimes'] as Map<String, dynamic>? ?? const {}).forEach((
      key,
      value,
    ) {
      times[OrderStatus.parse(key)] = DateTime.parse(value as String);
    });
    return RestaurantOrder(
      id: json['id'] as String,
      tableNumber: json['table'] as int,
      createdAt: DateTime.parse(json['createdAt'] as String),
      lines: (json['lines'] as List).map(
        (line) => OrderLine.fromJson(line as Map<String, dynamic>),
      ),
      // Pricing keys sit at the top level of the order (as before).
      bill: BillBreakdown.fromJson(json),
      specialInstructions: json['instructions'] as String? ?? '',
      status: OrderStatus.parse(json['status'] as String?),
      statusTimes: times,
      estimatedReadyAt: DateTime.parse(json['readyAt'] as String),
      feedback: json['feedback'] == null
          ? null
          : OrderFeedback.fromJson(json['feedback'] as Map<String, dynamic>),
      isDemoSample: json['demo'] as bool? ?? false,
      source: OrderSource.parse(json['source'] as String?),
      cancelReason: json['cancelReason'] as String? ?? '',
      delivery: json['delivery'] is Map
          ? OrderDeliverySummary.fromJson(
              Map<String, dynamic>.from(json['delivery'] as Map),
            )
          : null,
    );
  }

  final String id;
  final int tableNumber;
  final DateTime createdAt;
  final List<OrderLine> lines;

  /// Pricing snapshot at checkout. Menu price changes never alter it.
  final BillBreakdown bill;
  final String specialInstructions;
  final OrderStatus status;

  /// When each reached status happened.
  final Map<OrderStatus, DateTime> statusTimes;
  final DateTime estimatedReadyAt;
  final OrderFeedback? feedback;

  /// Sample data, not created by the current guest or staff.
  final bool isDemoSample;
  final OrderSource source;
  final String cancelReason;

  /// Where a delivery order is (delivery orders only).
  final OrderDeliverySummary? delivery;

  int get itemCount => lines.fold(0, (sum, line) => sum + line.quantity);

  /// Dine-in or takeaway, derived from [tableNumber].
  OrderType get type => OrderTables.typeOf(tableNumber);

  bool get isTakeaway => type.isTakeaway;

  bool get isDelivery => type.isDelivery;

  /// "Table 07" or "Takeaway", for tickets, bills and order lists.
  String get tableLabel => OrderTables.label(tableNumber);

  /// The status as this order's guest and staff read it ("Collected" for a
  /// takeaway order that was handed over).
  String get statusLabel => status.labelFor(type);

  bool get isActive => status.isActive;

  bool get isCancelled => status == OrderStatus.cancelled;

  /// Shown in the guest's "My Orders" on this device.
  bool get isGuestVisible => source == OrderSource.guest;

  /// Served orders placed by the guest can be rated once.
  bool get canRate =>
      status == OrderStatus.served && feedback == null && !isDemoSample;

  String get previewImage => lines.isEmpty ? '' : lines.first.image;

  /// Minutes since the order was placed (for kitchen screens).
  int ageInMinutes(DateTime now) => now.difference(createdAt).inMinutes;

  /// Whether the configured preparation estimate has passed.
  bool isOverdue(DateTime now) =>
      isActive &&
      status != OrderStatus.readyToServe &&
      now.isAfter(estimatedReadyAt);

  /// Returns a copy moved to the next status, stamped with [at].
  RestaurantOrder advanced(DateTime at) {
    final next = status.next;
    if (next == null) {
      throw StateError('Order $id cannot move forward from ${status.name}.');
    }
    return withStatus(next, at);
  }

  /// Returns a copy in [target], which must be a valid transition.
  RestaurantOrder withStatus(
    OrderStatus target,
    DateTime at, {
    String reason = '',
  }) {
    if (!status.canTransitionTo(target)) {
      throw StateError(
        'Order $id cannot go from ${status.name} to ${target.name}.',
      );
    }
    return _copyWith(
      status: target,
      statusTimes: {...statusTimes, target: at},
      cancelReason: target == OrderStatus.cancelled ? reason : null,
    );
  }

  RestaurantOrder withFeedback(OrderFeedback value) =>
      _copyWith(feedback: value);

  RestaurantOrder _copyWith({
    OrderStatus? status,
    Map<OrderStatus, DateTime>? statusTimes,
    OrderFeedback? feedback,
    String? cancelReason,
  }) => RestaurantOrder(
    id: id,
    tableNumber: tableNumber,
    createdAt: createdAt,
    lines: lines,
    bill: bill,
    specialInstructions: specialInstructions,
    status: status ?? this.status,
    statusTimes: statusTimes ?? this.statusTimes,
    estimatedReadyAt: estimatedReadyAt,
    feedback: feedback ?? this.feedback,
    isDemoSample: isDemoSample,
    source: source,
    cancelReason: cancelReason ?? this.cancelReason,
    delivery: delivery,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'table': tableNumber,
    'createdAt': createdAt.toIso8601String(),
    'lines': [for (final line in lines) line.toJson()],
    ...bill.toJson(),
    'instructions': specialInstructions,
    'status': status.name,
    'statusTimes': {
      for (final entry in statusTimes.entries)
        entry.key.name: entry.value.toIso8601String(),
    },
    'readyAt': estimatedReadyAt.toIso8601String(),
    if (feedback != null) 'feedback': feedback!.toJson(),
    if (isDemoSample) 'demo': true,
    if (source != OrderSource.guest) 'source': source.name,
    if (cancelReason.isNotEmpty) 'cancelReason': cancelReason,
    'delivery': ?delivery?.toJson(),
  };
}
