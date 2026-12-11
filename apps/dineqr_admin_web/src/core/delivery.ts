/**
 * Home delivery for staff: the live board, delivery partners and the
 * delivery settings, as the server sends them (`/api/v1/admin/delivery`).
 * Parsed defensively: unknown values fall back rather than throw.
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
  pending: 'Needs a partner',
  offered: 'Offered to a partner',
  assigned: 'Partner on the way to pick up',
  arrivedAtRestaurant: 'Partner at the restaurant',
  pickedUp: 'Picked up',
  onTheWay: 'On the way',
  arrivingSoon: 'Arriving soon',
  arrivedAtCustomer: 'At the customer',
  delivered: 'Delivered',
  cancelled: 'Cancelled',
};

export const DeliveryStatuses = {
  parse: (v: unknown): DeliveryStatus => (typeof v === 'string' && v in statusLabels ? (v as DeliveryStatus) : 'pending'),
  label: (s: DeliveryStatus) => statusLabels[s],
  /** A partner can still be changed (not yet picked up). */
  canReassign: (s: DeliveryStatus) => s === 'pending' || s === 'offered' || s === 'assigned' || s === 'arrivedAtRestaurant',
  needsPartner: (s: DeliveryStatus) => s === 'pending' || s === 'offered',
  isPickedUp: (s: DeliveryStatus) => s === 'pickedUp' || s === 'onTheWay' || s === 'arrivingSoon' || s === 'arrivedAtCustomer' || s === 'delivered',
};

export type VehicleType = 'bicycle' | 'motorbike' | 'scooter' | 'car' | 'onFoot';

export const vehicleLabels: Record<VehicleType, string> = {
  bicycle: 'Bicycle',
  motorbike: 'Motorbike',
  scooter: 'Scooter',
  car: 'Car',
  onFoot: 'On foot',
};

export const parseVehicle = (v: unknown): VehicleType => (typeof v === 'string' && v in vehicleLabels ? (v as VehicleType) : 'motorbike');

export interface LatLng {
  latitude: number;
  longitude: number;
}

const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const int = (v: unknown): number => Math.round(num(v) ?? 0);
const str = (v: unknown, fallback = ''): string => (typeof v === 'string' ? v : fallback);
const time = (v: unknown): Date | null => {
  if (typeof v !== 'string') return null;
  const d = new Date(v);
  return Number.isNaN(d.getTime()) ? null : d;
};
const obj = (v: unknown): Json | null => (v && typeof v === 'object' && !Array.isArray(v) ? (v as Json) : null);
const list = (v: unknown): Json[] => (Array.isArray(v) ? v.filter((x): x is Json => !!obj(x)) : []);

export const isValidPoint = (p: Partial<LatLng> | null | undefined): p is LatLng =>
  !!p && typeof p.latitude === 'number' && typeof p.longitude === 'number' && Math.abs(p.latitude) <= 90 && Math.abs(p.longitude) <= 180 && !(p.latitude === 0 && p.longitude === 0);

/** Great-circle distance in metres. */
export function distanceBetween(a: LatLng, b: LatLng): number {
  const rad = (d: number) => (d * Math.PI) / 180;
  const h = Math.sin(rad(b.latitude - a.latitude) / 2) ** 2 + Math.cos(rad(a.latitude)) * Math.cos(rad(b.latitude)) * Math.sin(rad(b.longitude - a.longitude) / 2) ** 2;
  return 2 * 6371008.8 * Math.asin(Math.min(1, Math.sqrt(h)));
}

export const formatDistance = (m: number) => (m < 1000 ? `${Math.round(m)} m` : `${(m / 1000).toFixed(m < 10_000 ? 1 : 0)} km`);

export const formatEta = (seconds: number) => {
  const minutes = Math.max(1, Math.ceil(seconds / 60));
  return minutes < 60 ? `${minutes} min` : `${Math.floor(minutes / 60)} h ${String(minutes % 60).padStart(2, '0')} min`;
};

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

export interface LiveLocation extends LatLng {
  accuracy: number | null;
  speed: number | null;
  heading: number | null;
  recordedAt: Date;
  /** No new position for a while (the server's judgement). */
  stale: boolean;
}

export function locationFromJson(v: unknown): LiveLocation | null {
  const j = obj(v);
  const latitude = num(j?.latitude);
  const longitude = num(j?.longitude);
  if (!j || latitude == null || longitude == null) return null;
  return { latitude, longitude, accuracy: num(j.accuracy), speed: num(j.speed), heading: num(j.heading), recordedAt: time(j.recordedAt) ?? new Date(), stale: j.stale === true };
}

/** Two minutes without a position counts as lost signal. */
export const isStale = (l: LiveLocation, now = Date.now()) => l.stale || now - l.recordedAt.getTime() > 120_000;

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
  createdAt: Date | null;
}

export const partnerFromJson = (j: Json): DeliveryPartner => ({
  id: str(j.id),
  name: str(j.name),
  phone: str(j.phone),
  vehicleType: parseVehicle(j.vehicleType),
  vehicleNumber: str(j.vehicleNumber),
  online: j.online === true,
  verified: j.verified === true,
  active: j.active !== false,
  rating: num(j.rating),
  ratingCount: int(j.ratingCount),
  createdAt: time(j.createdAt),
});

/** A partner on the board: where they were last seen and what they are doing. */
export interface StaffPartner {
  partner: DeliveryPartner;
  location: LiveLocation | null;
  activeOrderId: string | null;
  activeStatus: DeliveryStatus | null;
  deliveredToday: number;
}

export const staffPartnerFromJson = (j: Json): StaffPartner => ({
  partner: partnerFromJson(obj(j.partner) ?? {}),
  location: locationFromJson(j.location),
  activeOrderId: typeof j.activeOrderId === 'string' ? j.activeOrderId : null,
  activeStatus: typeof j.activeStatus === 'string' ? DeliveryStatuses.parse(j.activeStatus) : null,
  deliveredToday: int(j.deliveredToday),
});

export interface Assignment {
  id: string;
  partnerId: string;
  partnerName: string;
  /** `offered`, `accepted`, `rejected`, `expired`, `withdrawn`, `completed`, `cancelled`. */
  status: string;
  automatic: boolean;
  assignedBy: string;
  assignedAt: Date | null;
}

export interface DeliveryHistoryStep {
  status: string;
  label: string;
  by: string;
  at: Date | null;
  remarks: string;
}

export interface StaffDelivery {
  orderId: string;
  status: DeliveryStatus;
  statusLabel: string;
  orderStatus: string;
  placedAt: Date;
  total: number;
  amountDue: number;
  destination: { name: string; address: string; landmark: string } & LatLng;
  customerPhone: string;
  distanceMeters: number;
  partner: DeliveryPartner | null;
  partnerLocation: LiveLocation | null;
  route: { points: LatLng[]; distanceMeters: number; etaSeconds: number; source: string } | null;
  assignments: Assignment[];
  history: DeliveryHistoryStep[];
  issues: number;
  deliveredAt: Date | null;
  collected: number | null;
  collectedMethod: string | null;
  /** Nobody accepted within the offer rounds: staff must assign by hand. */
  noPartner: boolean;
}

export function staffDeliveryFromJson(j: Json): StaffDelivery {
  const d = obj(j.destination) ?? {};
  const route = obj(j.route);
  const partner = obj(j.partner);
  return {
    orderId: str(j.orderId),
    status: DeliveryStatuses.parse(j.status),
    statusLabel: str(j.statusLabel),
    orderStatus: str(j.orderStatus, 'placed'),
    placedAt: time(j.placedAt) ?? new Date(),
    total: int(j.total),
    amountDue: int(j.amountDue),
    destination: { name: str(d.name), address: str(d.address), landmark: str(d.landmark), latitude: num(d.latitude) ?? 0, longitude: num(d.longitude) ?? 0 },
    customerPhone: str(j.customerPhone),
    distanceMeters: int(j.distanceMeters),
    partner: partner ? partnerFromJson(partner) : null,
    partnerLocation: locationFromJson(j.partnerLocation),
    route: route
      ? { points: typeof route.polyline === 'string' ? decodePolyline(route.polyline) : [], distanceMeters: int(route.distanceMeters), etaSeconds: int(route.etaSeconds), source: str(route.source, 'estimate') }
      : null,
    assignments: list(j.assignments).map((a) => ({
      id: str(a.id),
      partnerId: str(a.partnerId),
      partnerName: str(a.partnerName),
      status: str(a.status),
      automatic: a.automatic === true,
      assignedBy: str(a.assignedBy),
      assignedAt: time(a.assignedAt),
    })),
    history: list(j.history).map((h) => ({ status: str(h.status), label: str(h.label), by: str(h.by), at: time(h.at), remarks: str(h.remarks) })),
    issues: int(j.issues),
    deliveredAt: time(j.deliveredAt),
    collected: num(j.collected),
    collectedMethod: typeof j.collectedMethod === 'string' ? j.collectedMethod : null,
    noPartner: j.noPartner === true,
  };
}

export interface DeliverySettings {
  enabled: boolean;
  pickupLatitude: number | null;
  pickupLongitude: number | null;
  /** Metres from the restaurant the customer may be (0.5 to 50 km). */
  maxDistance: number;
  autoAssign: boolean;
  /** Metres around the restaurant within which online partners get offers. */
  assignmentRadius: number;
  /** Seconds a partner has to accept an offer. */
  offerTimeout: number;
  /** Paise per delivery, and per km of the trip (what the partner earns). */
  partnerBasePay: number;
  partnerPerKm: number;
  updatedAt: Date | null;
  updatedBy: string | null;
  /** Read only: the server can draw road routes (Google Routes key set). */
  routesConfigured: boolean;
  /** Read only: the server can send partner sign-in codes (SMS provider set). */
  smsConfigured: boolean;
}

export const settingsFromJson = (j: Json): DeliverySettings => ({
  enabled: j.enabled === true,
  pickupLatitude: num(j.pickupLatitude),
  pickupLongitude: num(j.pickupLongitude),
  maxDistance: int(j.maxDistance),
  autoAssign: j.autoAssign === true,
  assignmentRadius: int(j.assignmentRadius),
  offerTimeout: int(j.offerTimeout),
  partnerBasePay: int(j.partnerBasePay),
  partnerPerKm: int(j.partnerPerKm),
  updatedAt: time(j.updatedAt),
  updatedBy: typeof j.updatedBy === 'string' ? j.updatedBy : null,
  routesConfigured: j.routesConfigured === true,
  smsConfigured: j.smsConfigured === true,
});

export const settingsToJson = (s: DeliverySettings) => ({
  enabled: s.enabled,
  pickupLatitude: s.pickupLatitude,
  pickupLongitude: s.pickupLongitude,
  maxDistance: s.maxDistance,
  autoAssign: s.autoAssign,
  assignmentRadius: s.assignmentRadius,
  offerTimeout: s.offerTimeout,
  partnerBasePay: s.partnerBasePay,
  partnerPerKm: s.partnerPerKm,
});

/** What is wrong with [s] before saving, or null. */
export function settingsProblem(s: DeliverySettings): string | null {
  // The same limits the server checks.
  if (s.enabled && !isValidPoint({ latitude: s.pickupLatitude ?? undefined, longitude: s.pickupLongitude ?? undefined })) {
    return "Set the restaurant's pickup location before switching delivery on.";
  }
  if (s.maxDistance < 500 || s.maxDistance > 50_000) return 'The delivery distance must be between 0.5 and 50 km.';
  if (s.assignmentRadius < 500 || s.assignmentRadius > 50_000) return 'The partner search radius must be between 0.5 and 50 km.';
  if (s.offerTimeout < 20 || s.offerTimeout > 600) return 'Partners must have between 20 seconds and 10 minutes to accept.';
  if (s.partnerBasePay < 0 || s.partnerBasePay > 1_000_000 || s.partnerPerKm < 0 || s.partnerPerKm > 100_000) return 'Enter a valid partner pay.';
  return null;
}

export const PHONE_PATTERN = /^(\+\d{8,15}|0?\d{10})$/;
