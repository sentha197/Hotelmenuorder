import { describe, expect, it } from 'vitest';
import {
  addressProblem,
  addressToJson,
  decodePolyline,
  distanceBetween,
  formatDistance,
  formatEta,
  headline,
  isStale,
  readingToJson,
  targetOf,
  trackingFromJson,
  withLocation,
  partnerDeliveryFromJson,
} from './delivery';
import { DELIVERY_TABLE } from './orders';
import { linkFor, parseTableQr, payloadFor, routeFromPath, toPayload } from './qr';

const site = 'https://order.example.com';

describe('the delivery link and QR', () => {
  it('reads DINEQR:DELIVERY and /delivery only while delivery is on', () => {
    expect(parseTableQr('DINEQR:DELIVERY', { allowedOrigins: [site], deliveryEnabled: true })).toEqual({ kind: 'delivery' });
    expect(parseTableQr(`${site}/delivery`, { allowedOrigins: [site], deliveryEnabled: true })).toEqual({ kind: 'delivery' });
    expect(parseTableQr('DINEQR:DELIVERY', { allowedOrigins: [site] })).toEqual({ kind: 'invalid', error: 'deliveryUnavailable' });
  });

  it('writes the payload and link the server and printed codes use', () => {
    expect(payloadFor(DELIVERY_TABLE)).toBe('DINEQR:DELIVERY');
    expect(linkFor(DELIVERY_TABLE, site)).toBe(`${site}/delivery`);
    expect(routeFromPath('/delivery')).toEqual({ kind: 'delivery' });
    expect(toPayload(`${site}/delivery`, { allowedOrigins: [site] })).toEqual({ payload: 'DINEQR:DELIVERY' });
  });

  it('never follows a delivery link to another site', () => {
    expect(toPayload('https://evil.example/delivery', { allowedOrigins: [site] })).toEqual({ error: 'foreignLink' });
  });
});

describe('the delivery address', () => {
  const full = { name: 'Asha', phone: '98765 43210', address: '12 Lake Road, Mylapore', landmark: ' Temple ', latitude: 13.09, longitude: 80.27 };

  it('names what is missing, in order', () => {
    expect(addressProblem({ ...full, name: ' ' })).toBe('Enter your name.');
    expect(addressProblem({ ...full, phone: '12345' })).toMatch(/10-digit phone/);
    expect(addressProblem({ ...full, address: 'Home' })).toMatch(/full delivery address/);
    expect(addressProblem({ ...full, latitude: 0, longitude: 0 })).toMatch(/Pin your location/);
    expect(addressProblem(full)).toBeNull();
  });

  it('refuses a pin beyond the delivery distance, with the distances', () => {
    const area = { pickup: { latitude: 13.0827, longitude: 80.2707 }, maxDistance: 1000 };
    expect(addressProblem({ ...full, latitude: 13.0835 }, area)).toBeNull();
    expect(addressProblem({ ...full, latitude: 13.2 }, area)).toBe('This location is 13 km away. The restaurant delivers up to 1.0 km.');
  });

  it('sends a trimmed address with the phone number without spaces', () => {
    expect(addressToJson(full)).toEqual({ name: 'Asha', phone: '9876543210', address: '12 Lake Road, Mylapore', landmark: 'Temple', latitude: 13.09, longitude: 80.27 });
  });
});

describe('distances, routes and times', () => {
  it('measures great-circle distance', () => {
    // 0.01° of latitude is about 1.11 km.
    expect(distanceBetween({ latitude: 13, longitude: 80 }, { latitude: 13.01, longitude: 80 })).toBeCloseTo(1112, -1);
    expect(formatDistance(850)).toBe('850 m');
    expect(formatDistance(3420)).toBe('3.4 km');
    expect(formatDistance(12_600)).toBe('13 km');
  });

  it("decodes Google's encoded polylines", () => {
    // The example from Google's documentation.
    expect(decodePolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@')).toEqual([
      { latitude: 38.5, longitude: -120.2 },
      { latitude: 40.7, longitude: -120.95 },
      { latitude: 43.252, longitude: -126.453 },
    ]);
  });

  it('rounds times up to whole minutes', () => {
    expect(formatEta(20)).toBe('1 min');
    expect(formatEta(181)).toBe('4 min');
    expect(formatEta(3900)).toBe('1 h 05 min');
  });
});

describe('tracking', () => {
  const json = {
    orderId: 'OD00001',
    status: 'onTheWay',
    orderStatus: 'readyToServe',
    tracking: true,
    partner: { name: 'Ravi', vehicleType: 'scooter', vehicleNumber: 'TN09', rating: 4.5, ratingCount: 3, phone: '+91900' },
    partnerLocation: { latitude: 13.08, longitude: 80.27, accuracy: 5, recordedAt: '2026-12-11T10:00:00Z' },
    route: { polyline: '_p~iF~ps|U_ulLnnqC', distanceMeters: 900, etaSeconds: 200, source: 'google', leg: 'toCustomer' },
    restaurant: { name: 'R', latitude: 13.0827, longitude: 80.2707, address: 'a' },
    destination: { name: 'Asha', latitude: 13.09, longitude: 80.27, address: 'b' },
    handoverCode: '1234',
    amountDue: 25200,
    status_unknown_field: true,
  };

  it('parses what the server sends, tolerating unknown values', () => {
    const t = trackingFromJson(json);
    expect(t.status).toBe('onTheWay');
    expect(t.partner?.vehicleType).toBe('scooter');
    expect(t.route?.points).toHaveLength(2);
    expect(t.amountDue).toBe(25200);
    expect(headline(t)).toBe('Your order is on the way!');
    expect(trackingFromJson({ status: 'teleported' }).status).toBe('pending');
  });

  it('treats a position older than two minutes as lost signal', () => {
    const t = trackingFromJson(json);
    expect(isStale(t.partnerLocation!, new Date('2026-12-11T10:01:00Z'))).toBe(false);
    expect(isStale(t.partnerLocation!, new Date('2026-12-11T10:03:00Z'))).toBe(true);
  });

  it('applies a live position only while the partner is tracked', () => {
    const live = { latitude: 13.085, longitude: 80.27, accuracy: 4, speed: null, heading: null, recordedAt: new Date(), stale: false };
    expect(withLocation(trackingFromJson(json), live, null).partnerLocation).toBe(live);
    expect(withLocation(trackingFromJson({ ...json, tracking: false }), live, null).partnerLocation?.latitude).toBe(13.08);
  });
});

describe('partner side', () => {
  it('heads for the restaurant until picked up, then the customer', () => {
    const d = partnerDeliveryFromJson({ orderId: 'OD1', status: 'assigned', pickup: { name: 'Restaurant' }, drop: { name: 'Asha' } });
    expect(targetOf(d).name).toBe('Restaurant');
    expect(targetOf({ ...d, status: 'pickedUp' }).name).toBe('Asha');
  });

  it('sends readings as the server takes them, never claiming a check it did not make', () => {
    const at = new Date('2026-12-11T10:00:00Z');
    expect(readingToJson({ latitude: 13, longitude: 80, accuracy: 5, speed: null, heading: 90, recordedAt: at })).toEqual({
      latitude: 13,
      longitude: 80,
      accuracy: 5,
      heading: 90,
      recordedAt: '2026-12-11T10:00:00.000Z',
      mocked: false,
    });
  });
});
