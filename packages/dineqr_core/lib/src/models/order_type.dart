/// How an order is collected.
///
/// Every mode is the same order with the same pricing and kitchen flow; the
/// difference is whether a table is involved, or a delivery address. An
/// order carries its type in its table number rather than a separate field,
/// so one list of orders serves all of them (see [OrderTables]).
enum OrderType {
  dineIn('Dine-in', 'Eating in at a table'),
  takeaway('Takeaway', 'Collected at the counter'),
  delivery('Delivery', 'Delivered to your door');

  const OrderType(this.label, this.description);

  final String label;
  final String description;

  bool get isTakeaway => this == OrderType.takeaway;

  bool get isDelivery => this == OrderType.delivery;
}

abstract final class OrderTables {
  /// Table number of a takeaway order. Real tables start at 1, so zero is
  /// free to mean "no table". Kept in step with `OrderTables.Takeaway` on
  /// the server.
  static const takeaway = 0;

  /// Table number of a delivery order (`OrderTables.Delivery` on the
  /// server).
  static const delivery = -1;

  static bool isTakeaway(int table) => table == takeaway;

  static bool isDelivery(int table) => table == delivery;

  /// Whether [table] is a real table (not takeaway or delivery).
  static bool isTable(int table) => table > 0;

  static OrderType typeOf(int table) => isDelivery(table)
      ? OrderType.delivery
      : isTakeaway(table)
      ? OrderType.takeaway
      : OrderType.dineIn;

  /// How the table is shown on tickets, bills and order lists: `Table 07`,
  /// `Takeaway` or `Delivery`.
  static String label(int table) => isDelivery(table)
      ? 'Delivery'
      : isTakeaway(table)
      ? 'Takeaway'
      : 'Table ${table.toString().padLeft(2, '0')}';

  /// For places already headed "Table" (report columns, badges): `07`,
  /// `Takeaway` or `Delivery`.
  static String shortLabel(int table) => isDelivery(table)
      ? 'Delivery'
      : isTakeaway(table)
      ? 'Takeaway'
      : table.toString().padLeft(2, '0');
}
