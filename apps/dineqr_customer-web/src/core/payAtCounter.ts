/**
 * DineQR takes no payment in the app: guests order here and pay at the
 * restaurant's billing counter.
 */
export const PAY_AT_COUNTER = {
  /** Shown once the order is placed. */
  placedMessage: 'Your order has been placed successfully! Please visit the billing counter to complete your payment.',
  /** Shown wherever an order's total is shown afterwards. */
  reminder: 'Pay at the billing counter.',
  /** Shown before the order is placed (checkout). */
  beforeOrdering: 'No payment is needed now. Place your order and pay at the billing counter.',
} as const;

/** Home delivery: paid to the delivery partner (cash or UPI) at the door. */
export const PAY_ON_DELIVERY = {
  placedMessage: 'Your order has been placed! Pay the delivery partner by cash or UPI when it arrives.',
  reminder: 'Pay the delivery partner by cash or UPI.',
  beforeOrdering: 'Pay by cash or UPI to the delivery partner when your order arrives.',
} as const;

/** The payment wording for [order]: at the counter, or on delivery. */
export const paymentWordsFor = (order: { isDelivery: boolean }) => (order.isDelivery ? PAY_ON_DELIVERY : PAY_AT_COUNTER);
