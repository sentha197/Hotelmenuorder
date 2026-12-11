/**
 * Home delivery: the wire shapes the server sends for delivery orders,
 * their tracking and the delivery partner, parsed defensively (servers from
 * before delivery send none of it).
 */

type Json = Record<string, unknown>;

export type DeliveryStatus =
  | 'pending'
  | 'offered'
  | 'assigned'
  | 'arrivedAtRestaurant'
  | 'pickedUp'
  | 'onTheWay'
  | 'arrivingSoon'
  | 'arrivedAtCustomer'
  | 'delivered'
  | 'cancelled';

const statusLabels: Record<DeliveryStatus, string> = {
  pending: 'Waiting for a delivery partner',
  offered: 'Finding a delivery partner',
  assigned: 'Delivery partner assigned',
  arrivedAtRestaurant: 'Delivery partner arrived at restaurant',
  pickedUp: 'Picked up',
  onTheWay: 'On the way',
  arrivingSoon: 'Arriving soon',
  arrivedAtCustomer: 'Delivery partner has arrived',
  delivered: 'Delivered',
  cancelled: 'Cancelled',
};

export const DeliveryStatuses = {
  parse(value: unknown): DeliveryStatus {
    return typeof value === 'string' && value in statusLabels ? (value as DeliveryStatus) : 'pending';
  },
  label: (status: DeliveryStatus) => statusLabels[status],
  /** The customer sees the partner on the map. */
  isTracked: (s: DeliveryStatus) =>
    s === 'assigned' || s === 'arrivedAtRestaurant' || s === 'pickedUp' || s === 'onTheWay' || s === 'arrivingSoon' || s === 'arrivedAtCustomer',
  isPickedUp: (s: DeliveryStatus) =>
    s === 'pickedUp' || s === 'onTheWay' || s === 'arrivingSoon' || s === 'arrivedAtCustomer' || s === 'delivered',
  isFinished: (s: DeliveryStatus) => s === 'delivered' || s === 'cancelled',
};

export type VehicleType = 'bicycle' | 'motorbike' | 'scooter' | 'car' | 'onFoot';

export const vehicleLabels: Record<VehicleType, string> = {
  bicycle: 'Bicycle',
  motorbike: 'Motorbike',
  scooter: 'Scooter',
  car: 'Car',
  onFoot: 'On foot',
};

export const parseVehicle = (value: unknown): VehicleType =>
  typeof value === 'string' && value in vehicleLabels ? (value as VehicleType) : 'motorbike';

/** Needs a registration number. */
export const isMotorised = (v: VehicleType) => v === 'motorbike' || v === 'scooter' || v === 'car';

export interface LatLng {
  latitude: number;
  longitude: number;
}

const num = (value: unknown): number | null => (typeof value === 'number' && Number.isFinite(value) ? value : null);
const int = (value: unknown): number => Math.round(num(value) ?? 0);
const str = (value: unknown, fallback = ''): string => (typeof value === 'string' ? value : fallback);
const time = (value: unknown): Date | null => {
  if (typeof value !== 'string') return null;
  const d = new Date(value);
  return Number.isNaN(d.getTime()) ? null : d;
};
const obj = (value: unknown): Json | null => (value && typeof value === 'object' && !Array.isArray(value) ? (value as Json) : null);
const list = (value: unknown): Json[] => (Array.isArray(value) ? value.filter((v): v is Json => !!obj(v)) : []);

/** Great-circle distance in metres. */
export function distanceBetween(a: LatLng, b: LatLng): number {
  const rad = (d: number) => (d * Math.PI) / 180;
  const dLat = rad(b.latitude - a.latitude);
  const dLng = rad(b.longitude - a.longitude);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.latitude)) * Math.cos(rad(b.latitude)) * Math.sin(dLng / 2) ** 2;
  return 2 * 6371008.8 * Math.asin(Math.min(1, Math.sqrt(h)));
}

export const isValidPoint = (p: Partial<LatLng> | null | undefined): p is LatLng =>
  !!p &&
  typeof p.latitude === 'number' &&
  typeof p.longitude === 'number' &&
  Math.abs(p.latitude) <= 90 &&
  Math.abs(p.longitude) <= 180 &&
  !(p.latitude === 0 && p.longitude === 0);

/** Google's encoded polyline format. */
export function decodePolyline(encoded: string): LatLng[] {
  const points: LatLng[] = [];
  let index = 0;
  let lat = 0;
  let lng = 0;
  const next = () => {
    let result = 0;
    let shift = 0;
    let b: number;
    do {
      b = encoded.charCodeAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20 && index < encoded.length);
    return result & 1 ? ~(result >> 1) : result >> 1;
  };
  while (index < encoded.length) {
    lat += next();
    if (index >= encoded.length) break;
    lng += next();
    points.push({ latitude: lat / 1e5, longitude: lng / 1e5 });
  }
  return points;
}

/** `850 m` or `3.4 km`. */
export const formatDistance = (metres: number) =>
  metres < 1000 ? `${Math.round(metres)} m` : `${(metres / 1000).toFixed(metres < 10_000 ? 1 : 0)} km`;

/** `4 min` or `1 h 05 min`. */
export function formatEta(seconds: number): string {
  const minutes = Math.max(1, Math.ceil(seconds / 60));
  if (minutes < 60) return `${minutes} min`;
  return `${Math.floor(minutes / 60)} h ${(minutes % 60).toString().padStart(2, '0')} min`;
}

export interface LiveLocation extends LatLng {
  accuracy: number | null;
  speed: number | null;
  heading: number | null;
  recordedAt: Date;
  stale: boolean;
}

export function liveLocationFromJson(json: Json | null): LiveLocation | null {
  if (!json) return null;
  const latitude = num(json.latitude);
  const longitude = num(json.longitude);
  if (latitude == null || longitude == null) return null;
  return {
    latitude,
    longitude,
    accuracy: num(json.accuracy),
    speed: num(json.speed),
    heading: num(json.heading),
    recordedAt: time(json.recordedAt) ?? new Date(),
    stale: json.stale === true,
  };
}

/** No position for two minutes: the signal was lost. */
export const isStale = (l: LiveLocation, now = new Date()) => l.stale || now.getTime() - l.recordedAt.getTime() > 120_000;

export interface DeliveryRoute {
  /** Empty for an estimate (no road route): draw a straight dashed line. */
  points: LatLng[];
  distanceMeters: number;
  etaSeconds: number;
  /** `google` or `estimate`. */
  source: string;
  /** `toRestaurant` or `toCustomer`. */
  leg: string;
}

export function routeFromJson(json: Json | null): DeliveryRoute | null {
  if (!json) return null;
  return {
    points: typeof json.polyline === 'string' ? decodePolyline(json.polyline) : [],
    distanceMeters: int(json.distanceMeters),
    etaSeconds: int(json.etaSeconds),
    source: str(json.source, 'estimate'),
    leg: str(json.leg, 'toCustomer'),
  };
}

export const isEstimate = (r: DeliveryRoute) => r.source !== 'google';

export interface TimelineStep {
  key: string;
  label: string;
  at: Date | null;
  /** `done`, `current`, `upcoming` or `cancelled`. */
  state: string;
}

export interface CustomerPartner {
  name: string;
  profileImage: string;
  vehicleType: VehicleType;
  vehicleNumber: string;
  rating: number | null;
  ratingCount: number;
  /** Only while the delivery is on its way. */
  phone: string | null;
}

export interface DeliveryPlace extends LatLng {
  name: string;
  address: string;
  phone: string | null;
  landmark: string;
}

export function placeFromJson(json: Json | null): DeliveryPlace {
  const j = json ?? {};
  return {
    name: str(j.name),
    latitude: num(j.latitude) ?? 0,
    longitude: num(j.longitude) ?? 0,
    address: str(j.address),
    phone: typeof j.phone === 'string' ? j.phone : null,
    landmark: str(j.landmark),
  };
}

export const initials = (name: string) =>
  name
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((p) => p[0]!.toUpperCase())
    .join('');

/** Everything the customer's tracking screen shows. */
export interface DeliveryTracking {
  orderId: string;
  status: DeliveryStatus;
  statusLabel: string;
  orderStatus: string;
  tracking: boolean;
  timeline: TimelineStep[];
  partner: CustomerPartner | null;
  partnerLocation: LiveLocation | null;
  route: DeliveryRoute | null;
  restaurant: DeliveryPlace;
  destination: DeliveryPlace;
  handoverCode: string | null;
  amountDue: number;
  /** `cashOnDelivery` or `paid`. */
  paymentMethod: string;
  rating: number | null;
  canRate: boolean;
  cancelReason: string | null;
  deliveredAt: Date | null;
}

export function trackingFromJson(json: Json): DeliveryTracking {
  const partner = obj(json.partner);
  return {
    orderId: str(json.orderId),
    status: DeliveryStatuses.parse(json.status),
    statusLabel: str(json.statusLabel),
    orderStatus: str(json.orderStatus, 'placed'),
    tracking: json.tracking === true,
    timeline: list(json.timeline).map((s) => ({
      key: str(s.key),
      label: str(s.label),
      at: time(s.at),
      state: str(s.state, 'upcoming'),
    })),
    partner: partner
      ? {
          name: str(partner.name),
          profileImage: str(partner.profileImage),
          vehicleType: parseVehicle(partner.vehicleType),
          vehicleNumber: str(partner.vehicleNumber),
          rating: num(partner.rating),
          ratingCount: int(partner.ratingCount),
          phone: typeof partner.phone === 'string' ? partner.phone : null,
        }
      : null,
    partnerLocation: liveLocationFromJson(obj(json.partnerLocation)),
    route: routeFromJson(obj(json.route)),
    restaurant: placeFromJson(obj(json.restaurant)),
    destination: placeFromJson(obj(json.destination)),
    handoverCode: typeof json.handoverCode === 'string' ? json.handoverCode : null,
    amountDue: int(json.amountDue),
    paymentMethod: str(json.paymentMethod, 'cashOnDelivery'),
    rating: num(json.rating),
    canRate: json.canRate === true,
    cancelReason: typeof json.cancelReason === 'string' ? json.cancelReason : null,
    deliveredAt: time(json.deliveredAt),
  };
}

/** A live position (and route, when it changed) applied to [tracking]. */
export const withLocation = (tracking: DeliveryTracking, location: LiveLocation, route: DeliveryRoute | null): DeliveryTracking =>
  tracking.tracking ? { ...tracking, partnerLocation: location, route: route ?? tracking.route } : tracking;

/** "Your order is on the way!" and friends. */
export function headline(t: Pick<DeliveryTracking, 'status' | 'orderStatus'>): string {
  switch (t.status) {
    case 'pending':
    case 'offered':
      return t.orderStatus === 'placed' ? 'Waiting for the restaurant to confirm' : 'Preparing your order';
    case 'assigned':
      return 'Your delivery partner is on the way to the restaurant';
    case 'arrivedAtRestaurant':
      return 'Your delivery partner is at the restaurant';
    case 'pickedUp':
    case 'onTheWay':
      return 'Your order is on the way!';
    case 'arrivingSoon':
      return 'Arriving soon';
    case 'arrivedAtCustomer':
      return 'Your delivery partner has arrived';
    case 'delivered':
      return 'Delivered. Enjoy your meal!';
    case 'cancelled':
      return 'This delivery was cancelled';
  }
}

/** Where a delivery goes, sent with the order. */
export interface DeliveryAddress extends LatLng {
  name: string;
  phone: string;
  address: string;
  landmark: string;
}

export const PHONE_PATTERN = /^(\+\d{8,15}|0?\d{10})$/;

/** What is missing or wrong in [a], or null when it can be sent. */
export function addressProblem(a: Partial<DeliveryAddress>, area?: { pickup: LatLng | null; maxDistance: number }): string | null {
  if ((a.name ?? '').trim().length < 2) return 'Enter your name.';
  if (!PHONE_PATTERN.test((a.phone ?? '').replace(/[\s-]/g, ''))) return 'Enter a 10-digit phone number the delivery partner can call.';
  if ((a.address ?? '').trim().length < 8) return 'Enter the full delivery address (house, street, area).';
  if (!isValidPoint(a as LatLng)) return 'Pin your location: use your current location or tap the map.';
  if (area?.pickup && area.maxDistance > 0) {
    const away = distanceBetween(area.pickup, a as LatLng);
    if (away > area.maxDistance) {
      return `This location is ${formatDistance(away)} away. The restaurant delivers up to ${formatDistance(area.maxDistance)}.`;
    }
  }
  return null;
}

export const addressToJson = (a: DeliveryAddress) => ({
  name: a.name.trim(),
  phone: a.phone.replace(/[\s-]/g, ''),
  address: a.address.trim(),
  landmark: a.landmark.trim(),
  latitude: a.latitude,
  longitude: a.longitude,
});

/** The delivery summary on an order. */
export interface OrderDeliverySummary {
  status: DeliveryStatus;
  label: string;
  name: string;
  address: string;
  partner: string | null;
}

export function deliverySummaryFromJson(value: unknown): OrderDeliverySummary | null {
  const json = obj(value);
  if (!json) return null;
  return {
    status: DeliveryStatuses.parse(json.status),
    label: str(json.label),
    name: str(json.name),
    address: str(json.address),
    partner: typeof json.partner === 'string' ? json.partner : null,
  };
}

/** Delivery in the public settings. */
export interface PublicDelivery {
  enabled: boolean;
  maxDistance: number;
  pickup: LatLng | null;
}

export function publicDeliveryFromJson(value: unknown): PublicDelivery {
  const json = obj(value) ?? {};
  const latitude = num(json.pickupLatitude);
  const longitude = num(json.pickupLongitude);
  return {
    enabled: json.enabled === true,
    maxDistance: int(json.maxDistance),
    pickup: latitude == null || longitude == null ? null : { latitude, longitude },
  };
}

export interface DeliveryMessage {
  id: string;
  /** `customer`, `partner` or `staff`. */
  sender: string;
  senderName: string;
  /** `chat` or `issue`. */
  kind: string;
  body: string;
  at: Date;
}

export const messageFromJson = (json: Json): DeliveryMessage => ({
  id: str(json.id),
  sender: str(json.sender),
  senderName: str(json.senderName),
  kind: str(json.kind, 'chat'),
  body: str(json.body),
  at: time(json.at) ?? new Date(),
});

// ------------------------------------------------------------- partners

export interface DeliveryPartner {
  id: string;
  name: string;
  phone: string;
  vehicleType: VehicleType;
  vehicleNumber: string;
  online: boolean;
  verified: boolean;
  active: boolean;
  rating: number | null;
  ratingCount: number;
}

export const partnerFromJson = (json: Json): DeliveryPartner => ({
  id: str(json.id),
  name: str(json.name),
  phone: str(json.phone),
  vehicleType: parseVehicle(json.vehicleType),
  vehicleNumber: str(json.vehicleNumber),
  online: json.online === true,
  verified: json.verified === true,
  active: json.active !== false,
  rating: num(json.rating),
  ratingCount: int(json.ratingCount),
});

/** A delivery as its partner sees it: an offer or one they accepted. */
export interface PartnerDelivery {
  orderId: string;
  /** `offered`, `accepted`, `completed`… */
  assignmentStatus: string;
  status: DeliveryStatus;
  orderStatus: string;
  expiresAt: Date | null;
  pickup: DeliveryPlace;
  drop: DeliveryPlace;
  customerPhone: string | null;
  distanceMeters: number;
  pickupDistanceMeters: number | null;
  estimatedMinutes: number;
  amountDue: number;
  itemCount: number;
  items: string[];
  instructions: string;
  earning: number;
  placedAt: Date;
  deliveredAt: Date | null;
  route: DeliveryRoute | null;
}

export const partnerDeliveryFromJson = (json: Json): PartnerDelivery => ({
  orderId: str(json.orderId),
  assignmentStatus: str(json.assignmentStatus, 'offered'),
  status: DeliveryStatuses.parse(json.status),
  orderStatus: str(json.orderStatus, 'placed'),
  expiresAt: time(json.expiresAt),
  pickup: placeFromJson(obj(json.pickup)),
  drop: placeFromJson(obj(json.drop)),
  customerPhone: typeof json.customerPhone === 'string' ? json.customerPhone : null,
  distanceMeters: int(json.distanceMeters),
  pickupDistanceMeters: num(json.pickupDistanceMeters),
  estimatedMinutes: int(json.estimatedMinutes),
  amountDue: int(json.amountDue),
  itemCount: int(json.itemCount),
  items: Array.isArray(json.items) ? json.items.map((i) => `${i}`) : [],
  instructions: str(json.instructions),
  earning: int(json.earning),
  placedAt: time(json.placedAt) ?? new Date(),
  deliveredAt: time(json.deliveredAt),
  route: routeFromJson(obj(json.route)),
});

/** Where the partner is heading now. */
export const targetOf = (d: PartnerDelivery) => (DeliveryStatuses.isPickedUp(d.status) ? d.drop : d.pickup);

export const isReady = (d: PartnerDelivery) => d.orderStatus === 'readyToServe';

export interface PartnerSummary {
  online: boolean;
  verified: boolean;
  deliveredToday: number;
  earnedToday: number;
  cashToday: number;
  deliveredTotal: number;
  earnedTotal: number;
}

export const summaryFromJson = (json: Json): PartnerSummary => ({
  online: json.online === true,
  verified: json.verified === true,
  deliveredToday: int(json.deliveredToday),
  earnedToday: int(json.earnedToday),
  cashToday: int(json.cashToday),
  deliveredTotal: int(json.deliveredTotal),
  earnedTotal: int(json.earnedTotal),
});

export interface LocationAck {
  accepted: number;
  rejected: number;
  reason: string | null;
  nextInterval: number;
}

export const ackFromJson = (json: Json): LocationAck => ({
  accepted: int(json.accepted),
  rejected: int(json.rejected),
  reason: typeof json.reason === 'string' ? json.reason : null,
  nextInterval: num(json.nextInterval) ?? 10,
});

/** One GPS reading, as the server takes it. */
export interface GpsReading extends LatLng {
  accuracy: number;
  speed: number | null;
  heading: number | null;
  recordedAt: Date;
}

export const readingToJson = (r: GpsReading) => ({
  latitude: r.latitude,
  longitude: r.longitude,
  accuracy: r.accuracy,
  ...(r.speed != null ? { speed: r.speed } : {}),
  ...(r.heading != null ? { heading: r.heading } : {}),
  recordedAt: r.recordedAt.toISOString(),
  // Browsers cannot tell; the server's plausibility checks still apply.
  mocked: false,
});
