import { DiscountOffer, type PricingConfig } from './pricing';
import { publicDeliveryFromJson, type PublicDelivery } from './delivery';
import { DELIVERY_TABLE, TAKEAWAY_TABLE } from './orders';

type Json = Record<string, unknown>;

/** The restaurant's public settings (`GET /settings`). */
export interface RestaurantSettings {
  name: string;
  phone: string;
  email: string;
  address: string;
  taxRegistration: string;
  taxName: string;
  taxRateBasisPoints: number;
  serviceChargeBasisPoints: number;
  utcOffsetMinutes: number;
  receiptFooter: string;
  showSoldOutDishes: boolean;
  prepBufferMinutes: number;
  /** The takeaway QR code is refused while this is off. */
  takeawayOrdersEnabled: boolean;
  offers: DiscountOffer[];
  currencyCode: string;
  /** The GPS ordering area (the server keeps the coordinates). */
  location: DineInLocation;
  /** Home delivery (the delivery link or QR code), off by default. */
  delivery: PublicDelivery;
}

/** Whether guests must share their location to order, and the radius. */
export interface DineInLocation {
  enabled: boolean;
  radius: number;
  takeaway: boolean;
}

/** Whether the GPS ordering area covers a session at [table] (0: takeaway). Never home delivery: the customer is at home. */
export const locationAppliesTo = (location: DineInLocation, table: number): boolean =>
  location.enabled && table !== DELIVERY_TABLE && (table !== 0 || location.takeaway);

export const defaultSettings: RestaurantSettings = {
  name: 'DineQR Demo Restaurant',
  phone: '',
  email: '',
  address: '',
  taxRegistration: '',
  taxName: 'Taxes',
  taxRateBasisPoints: 500,
  serviceChargeBasisPoints: 0,
  utcOffsetMinutes: 330,
  receiptFooter: 'Thank you for dining with us!',
  showSoldOutDishes: true,
  prepBufferMinutes: 5,
  takeawayOrdersEnabled: false,
  offers: [],
  currencyCode: 'INR',
  location: { enabled: false, radius: 0, takeaway: false },
  delivery: { enabled: false, maxDistance: 0, pickup: null },
};

export function settingsFromJson(json: Json): RestaurantSettings {
  const d = defaultSettings;
  return {
    name: (json.name as string | undefined) ?? d.name,
    phone: (json.phone as string | undefined) ?? '',
    email: (json.email as string | undefined) ?? '',
    address: (json.address as string | undefined) ?? '',
    taxRegistration: (json.taxReg as string | undefined) ?? '',
    taxName: (json.taxName as string | undefined) ?? d.taxName,
    taxRateBasisPoints: (json.taxRate as number | undefined) ?? d.taxRateBasisPoints,
    serviceChargeBasisPoints: (json.serviceRate as number | undefined) ?? 0,
    utcOffsetMinutes: (json.utcOffset as number | undefined) ?? d.utcOffsetMinutes,
    receiptFooter: (json.footer as string | undefined) ?? d.receiptFooter,
    showSoldOutDishes: (json.showSoldOut as boolean | undefined) ?? true,
    prepBufferMinutes: (json.prepBuffer as number | undefined) ?? 5,
    // Servers from before takeaway was renamed send only `parcel`.
    takeawayOrdersEnabled: (json.takeaway as boolean | undefined) ?? (json.parcel as boolean | undefined) ?? false,
    offers: ((json.offers as Json[] | undefined) ?? []).map(DiscountOffer.fromJson),
    currencyCode: (json.currency as string | undefined) ?? 'INR',
    location: locationFromJson(json.location),
    delivery: publicDeliveryFromJson(json.delivery),
  };
}

function locationFromJson(value: unknown): DineInLocation {
  const json = value && typeof value === 'object' ? (value as Record<string, unknown>) : {};
  return {
    enabled: json.enabled === true,
    radius: typeof json.radius === 'number' ? json.radius : 0,
    takeaway: json.takeaway === true,
  };
}

export const pricingOf = (s: RestaurantSettings): PricingConfig => ({
  taxRateBasisPoints: s.taxRateBasisPoints,
  taxName: s.taxName,
  serviceChargeBasisPoints: s.serviceChargeBasisPoints,
});

export function offerByCode(s: RestaurantSettings, code: string): DiscountOffer | null {
  const normalized = DiscountOffer.normalize(code);
  return s.offers.find((o) => o.code === normalized) ?? null;
}

/** A dining table as guests see it. */
export interface RestaurantTable {
  number: number;
  isActive: boolean;
  /** Null from servers that do not send it. */
  seats: number | null;
}

export const tableFromJson = (json: Json): RestaurantTable => ({
  number: json.number as number,
  isActive: (json.active as boolean | undefined) ?? true,
  seats: typeof json.seats === 'number' && json.seats > 0 ? json.seats : null,
});

/** Whether guests can order at [table]: an active table, open takeaway, or delivery that is on. */
export function isOrderable(settings: RestaurantSettings, tables: RestaurantTable[], table: number): boolean {
  if (table === DELIVERY_TABLE) return settings.delivery.enabled;
  return table === TAKEAWAY_TABLE
    ? settings.takeawayOrdersEnabled
    : (tables.find((t) => t.number === table)?.isActive ?? false);
}
