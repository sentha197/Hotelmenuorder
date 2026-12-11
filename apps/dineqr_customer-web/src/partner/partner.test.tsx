import { screen, waitFor } from '@testing-library/react';
import { afterEach, describe, expect, it } from 'vitest';
import type { GpsReading, LocationAck } from '../core/delivery';
import { ApiException } from '../services/api';
import { pathOf, renderApp } from '../test/render';
import { partnerTesting } from './PartnerApp';
import { PartnerClient } from './partnerClient';
import { PartnerStore } from './partnerStore';
import { WebGpsTracker } from './webGps';

type Json = Record<string, unknown>;

/** The browser's GPS, driven by the test. */
class FakeGeolocation implements Geolocation {
  private success: PositionCallback | null = null;
  private failure: PositionErrorCallback | null = null;
  watching = false;

  watchPosition(success: PositionCallback, failure?: PositionErrorCallback | null): number {
    this.success = success;
    this.failure = failure ?? null;
    this.watching = true;
    return 1;
  }

  clearWatch(): void {
    this.watching = false;
  }

  getCurrentPosition(): void {}

  fix(latitude: number, longitude: number, accuracy = 6, at = Date.now()): void {
    this.success?.({
      coords: { latitude, longitude, accuracy, speed: 5, heading: 90, altitude: null, altitudeAccuracy: null, toJSON: () => ({}) },
      timestamp: at,
      toJSON: () => ({}),
    } as GeolocationPosition);
  }

  deny(): void {
    this.failure?.({ code: 1, message: 'denied', PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 } as GeolocationPositionError);
  }
}

/** The delivery partner API, in memory: same routes and shapes as the server. */
class FakePartnerServer {
  requests: { method: string; path: string; body: Json | null; auth: string | null; cookie: string | null }[] = [];
  partners = new Map<string, Json>([
    ['9876543210', { id: 'p1', name: 'Ravi Kumar', phone: '+919876543210', vehicleType: 'motorbike', vehicleNumber: 'TN 09 AB 1234', online: false, verified: true, active: true, rating: 4.8, ratingCount: 31 }],
  ]);
  offers: Json[] = [];
  active: Json[] = [];
  private signedIn: Json | null = null;

  offer(orderId = 'OD00042'): void {
    this.offers.push({
      orderId,
      assignmentStatus: 'offered',
      status: 'offered',
      orderStatus: 'readyToServe',
      expiresAt: new Date(Date.now() + 45_000).toISOString(),
      pickup: { name: 'Test Bistro', latitude: 13.0827, longitude: 80.2707, address: '1 Test Street', phone: '+914400000000' },
      drop: { name: 'Asha', latitude: 13.0935, longitude: 80.2707, address: '12 Lake Road', phone: null, landmark: 'Temple' },
      // The customer's number reaches the partner only once they accept.
      customerPhone: null,
      distanceMeters: 1200,
      pickupDistanceMeters: 300,
      estimatedMinutes: 6,
      amountDue: 25200,
      itemCount: 1,
      items: ['1 × Paneer Tikka'],
      instructions: '',
      earning: 4000,
      placedAt: new Date().toISOString(),
    });
  }

  readonly fetch: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const method = (init?.method ?? 'GET').toUpperCase();
    const body = init?.body ? (JSON.parse(String(init.body)) as Json) : null;
    const headers = new Headers(init?.headers);
    const path = url.pathname.replace(/^\/api\/v1/, '');
    this.requests.push({ method, path, body, auth: headers.get('Authorization'), cookie: headers.get('X-DineQR-Auth') });
    const [status, result] = this.route(method, path, body, headers.get('Authorization'));
    return new Response(JSON.stringify(result), { status, headers: { 'Content-Type': 'application/json' } });
  };

  private auth(partner: Json): Json {
    this.signedIn = partner;
    return { accessToken: `token-${partner.id}`, accessTokenExpiresAt: new Date(Date.now() + 3600_000).toISOString(), partner };
  }

  private route(method: string, path: string, body: Json | null, auth: string | null): [number, unknown] {
    const p = path.replace('/delivery-partners', '');
    if (method === 'POST' && p === '/otp') return [200, { phone: '******3210', expiresAt: new Date().toISOString(), resendAfter: 30, codeLength: 6 }];
    if (method === 'POST' && p === '/login') {
      if (body!.code !== '123456') return [400, { code: 'invalidCode', title: 'That code is not right. Check the SMS and try again.' }];
      const partner = this.partners.get(String(body!.phone).replace(/^\+91/, ''));
      return [200, partner ? { status: 'signedIn', auth: this.auth(partner) } : { status: 'registrationRequired', registrationToken: 'reg-1' }];
    }
    if (method === 'POST' && p === '/register') {
      const partner = { id: 'p2', name: body!.name, phone: '+919999999999', vehicleType: body!.vehicleType, vehicleNumber: body!.vehicleNumber, online: false, verified: false, active: true, rating: null, ratingCount: 0 };
      return [200, this.auth(partner)];
    }
    if (p === '/refresh' || p === '/logout') return [401, { code: 'unauthorized', title: 'Please sign in again.' }];
    const me = this.signedIn;
    if (!me || auth !== `Bearer token-${me.id}`) return [401, { code: 'unauthorized', title: 'Please sign in again.' }];
    if (method === 'GET' && p === '/profile') return [200, me];
    if (method === 'PUT' && p === '/availability') {
      me.online = body!.online;
      return [200, me];
    }
    if (method === 'GET' && p === '/summary') return [200, { online: me.online, verified: me.verified, deliveredToday: 2, earnedToday: 8000, cashToday: 50400, deliveredTotal: 40, earnedTotal: 160000 }];
    if (method === 'GET' && p === '/available-orders') return [200, me.online ? this.offers : []];
    if (method === 'GET' && p === '/active-orders') return [200, this.active];
    if (method === 'GET' && p === '/history') return [200, []];
    if (method === 'POST' && path === '/delivery-tracking/location') {
      const points = body!.points as Json[];
      return [200, { accepted: points.length, rejected: 0, reason: null, nextInterval: 4 }];
    }
    const action = /^\/orders\/([^/]+)\/([a-z-]+)$/.exec(p);
    if (method === 'POST' && action) {
      const [, orderId, verb] = action;
      if (verb === 'accept') {
        const offer = this.offers.find((o) => o.orderId === orderId)!;
        this.offers = this.offers.filter((o) => o !== offer);
        const accepted = { ...offer, assignmentStatus: 'accepted', status: 'assigned', customerPhone: '+919000000002' };
        this.active.push(accepted);
        return [200, accepted];
      }
      const delivery = this.active.find((d) => d.orderId === orderId)!;
      const next: Record<string, string> = { arrived: 'arrivedAtRestaurant', pickup: 'pickedUp', 'arrived-at-customer': 'arrivedAtCustomer' };
      if (next[verb!]) {
        delivery.status = next[verb!];
        return [200, delivery];
      }
      if (verb === 'complete') {
        if (body!.code !== '4821') return [400, { code: 'wrongCode', title: 'That is not the customer’s code.' }];
        if (body!.method == null || body!.amount !== delivery.amountDue) return [400, { code: 'paymentRequired', title: 'Record the payment you collected.' }];
        this.active = this.active.filter((d) => d !== delivery);
        return [200, { ...delivery, status: 'delivered', assignmentStatus: 'completed', deliveredAt: new Date().toISOString() }];
      }
    }
    return [404, { code: 'notFound', title: `No route ${method} ${path}` }];
  }
}

function setup() {
  const server = new FakePartnerServer();
  const geo = new FakeGeolocation();
  partnerTesting.create = (config) => {
    const client = new PartnerClient(config, server.fetch);
    // No live connection in tests: readings go by REST.
    const tracker = new WebGpsTracker(async () => null, (points) => client.sendLocations(points), geo);
    return new PartnerStore(client, { tracker });
  };
  return { server, geo, ...renderApp('/partner') };
}

afterEach(() => {
  partnerTesting.create = null;
  window.sessionStorage.clear();
  window.localStorage.clear();
});

describe('delivery partner pages', () => {
  it('signs in with the SMS code, refusing a wrong one', async () => {
    const { server, user, router } = setup();
    await user.type(await screen.findByTestId('partner-phone'), '9876543210');
    await user.click(screen.getByRole('button', { name: 'Send code' }));
    expect(await screen.findByText(/Enter the code we sent to \*+3210/)).toBeInTheDocument();

    await user.type(screen.getByTestId('partner-code'), '000000');
    await user.click(screen.getByRole('button', { name: 'Verify' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('That code is not right');

    await user.clear(screen.getByTestId('partner-code'));
    await user.type(screen.getByTestId('partner-code'), '123456');
    await user.click(screen.getByRole('button', { name: 'Verify' }));
    expect(await screen.findByText('Ravi Kumar')).toBeInTheDocument();
    expect(screen.getByText('You are offline')).toBeInTheDocument();
    expect(pathOf(router)).toBe('/partner');
    // The refresh token is asked for as a cookie, never handed to the page.
    expect(server.requests.find((r) => r.path.endsWith('/login'))?.cookie).toBe('cookie');
  });

  it('registers a new partner, who waits for the restaurant to verify them', async () => {
    const { user } = setup();
    await user.type(await screen.findByTestId('partner-phone'), '9999999999');
    await user.click(screen.getByRole('button', { name: 'Send code' }));
    await user.type(await screen.findByTestId('partner-code'), '123456');
    await user.click(screen.getByRole('button', { name: 'Verify' }));
    await user.type(await screen.findByTestId('partner-name'), 'Meena');
    await user.click(screen.getByRole('button', { name: 'Scooter' }));
    await user.type(screen.getByLabelText('Registration number'), 'tn01x9');
    await user.click(screen.getByRole('button', { name: 'Create my account' }));
    expect(await screen.findByText(/has not verified your account yet/)).toBeInTheDocument();
    expect(screen.getByTestId('online-switch')).toBeDisabled();
  });

  it('goes online with real GPS, takes an offer and delivers it with the code and the cash', async () => {
    const { server, geo, user } = setup();
    server.offer();
    await user.type(await screen.findByTestId('partner-phone'), '9876543210');
    await user.click(screen.getByRole('button', { name: 'Send code' }));
    await user.type(await screen.findByTestId('partner-code'), '123456');
    await user.click(screen.getByRole('button', { name: 'Verify' }));

    await user.click(await screen.findByTestId('online-switch'));
    expect(await screen.findByText('You are online')).toBeInTheDocument();
    expect(geo.watching).toBe(true);
    geo.fix(13.08, 80.27);
    await waitFor(() => expect(server.requests.some((r) => r.path === '/delivery-tracking/location')).toBe(true));
    const sent = server.requests.find((r) => r.path === '/delivery-tracking/location')!.body!.points as Json[];
    expect(sent[0]).toMatchObject({ latitude: 13.08, longitude: 80.27, accuracy: 6, mocked: false });
    expect(screen.getByTestId('gps-banner')).toHaveTextContent('Sharing your location (±6 m)');

    expect(await screen.findByTestId('offer-OD00042')).toHaveTextContent('Earn ₹40');
    await user.click(screen.getByRole('button', { name: 'Accept' }));

    const next = await screen.findByTestId('next-step');
    expect(next).toHaveTextContent('Arrived at restaurant');
    expect(screen.getByText(/collect ₹252 \(cash or UPI\)/)).toBeInTheDocument();
    await user.click(next);
    await waitFor(() => expect(screen.getByTestId('next-step')).toHaveTextContent('Picked up the order'));
    await user.click(screen.getByTestId('next-step'));
    await waitFor(() => expect(screen.getByTestId('next-step')).toHaveTextContent('Arrived at customer'));
    expect(screen.getByRole('link', { name: 'Call the customer' })).toHaveAttribute('href', 'tel:+919000000002');
    await user.click(screen.getByTestId('next-step'));
    await waitFor(() => expect(screen.getByTestId('next-step')).toHaveTextContent('Complete delivery'));
    await user.click(screen.getByTestId('next-step'));

    // The code and the money are both required.
    await user.type(screen.getByTestId('handover-code-input'), '4821');
    await user.click(screen.getByTestId('complete'));
    expect(await screen.findByText('Confirm you collected ₹252.')).toBeInTheDocument();
    await user.click(screen.getByTestId('collected'));
    await user.click(screen.getByTestId('complete'));
    expect(await screen.findByText('Delivered')).toBeInTheDocument();
    expect(server.requests.find((r) => r.path.endsWith('/complete'))?.body).toEqual({ code: '4821', method: 'cash', amount: 25200 });
  });
});

describe('browser GPS', () => {
  const ack = (nextInterval = 4): LocationAck => ({ accepted: 1, rejected: 0, reason: null, nextInterval });

  it('drops readings too inaccurate for the server, and sends live before REST', async () => {
    const geo = new FakeGeolocation();
    const live: GpsReading[][] = [];
    const rest: GpsReading[][] = [];
    const tracker = new WebGpsTracker(
      async (points) => (live.push(points), live.length === 1 ? null : ack()),
      async (points) => (rest.push(points), ack()),
      geo,
    );
    tracker.start();
    geo.fix(13, 80, 400);
    expect(tracker.state.pending).toBe(0);
    geo.fix(13, 80, 10);
    await waitFor(() => expect(rest).toHaveLength(1));
    expect(live).toHaveLength(1);
    tracker.stop();
    expect(geo.watching).toBe(false);
  });

  it('keeps readings while offline and sends them when the connection is back', async () => {
    const geo = new FakeGeolocation();
    let online = false;
    const sent: GpsReading[] = [];
    const tracker = new WebGpsTracker(
      async () => null,
      async (points) => {
        if (!online) throw ApiException.network();
        sent.push(...points);
        return ack(4);
      },
      geo,
    );
    tracker.start();
    geo.fix(13, 80);
    await waitFor(() => expect(tracker.state.offline).toBe(true));
    expect(tracker.state.pending).toBe(1);
    online = true;
    await tracker.flush();
    expect(sent).toHaveLength(1);
    expect(tracker.state).toMatchObject({ offline: false, pending: 0 });
  });

  it('reports a refused permission', () => {
    const geo = new FakeGeolocation();
    const tracker = new WebGpsTracker(async () => null, async () => ack(), geo);
    tracker.start();
    geo.deny();
    expect(tracker.state.state).toBe('denied');
    expect(geo.watching).toBe(false);
  });
});
