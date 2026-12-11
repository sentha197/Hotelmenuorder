import { BillBreakdown } from '../core/pricing';

type Json = Record<string, unknown>;

/**
 * An in-memory DineQR API for tests: the same routes, bodies and JSON
 * shapes as the backend (guest sessions, menu, orders and each order's bill).
 * Like the server it takes no payment from guests: they pay at the billing
 * counter, and no payment route exists. It prices orders itself and refuses
 * a changed total, like the server.
 */
export class FakeApi {
  requests: { method: string; path: string; body: Json | null; auth: string | null }[] = [];
  takeaway = false;
  tables = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12].map((n) => ({ number: n, active: n !== 9, seats: n <= 4 ? 2 : 4 }));
  orders: Json[] = [];
  bills: Json[] = [];
  /** Makes the next POST /orders fail with this problem. */
  failNextOrder: { status: number; code: string; title: string } | null = null;
  /** Delays answers (ms), to observe loading states. */
  delay = 0;
  /**
   * Published Terms & Conditions / Privacy Policy versions (none by
   * default) and, per kind, the version from which guests must accept again.
   */
  legal: Partial<Record<'terms' | 'privacy', { version: number; mustAcceptFrom?: number; changeSummary?: string }>> = {};
  /** Special offers live today (none by default), priced into orders like the server. */
  specials: { id: string; title: string; discountType: 'percent' | 'flat'; value: number; items: { itemId: string; quantity: number }[]; sort: number }[] = [];
  /** The GPS ordering area, off by default: centre and radius (metres). */
  geofence: { enabled: boolean; latitude: number; longitude: number; radius: number } = {
    enabled: false,
    latitude: 13.0827,
    longitude: 80.2707,
    radius: 20,
  };
  /** Home delivery, off by default: like the server's delivery settings. */
  deliverySettings = { enabled: false, maxDistance: 5000, pickupLatitude: 13.0827, pickupLongitude: 80.2707 };
  /** Each delivery order's tracking, as GET /orders/{id}/tracking answers it; tests move it on. */
  readonly tracking = new Map<string, Json>();
  readonly deliveryMessages = new Map<string, Json[]>();
  readonly issues: { orderId: string; body: string }[] = [];
  /** What each guest token accepted, per kind (the highest version). */
  readonly accepted = new Map<string, Partial<Record<'terms' | 'privacy', number>>>();
  private sessions = new Map<string, number>();
  private nextOrder = 1;

  readonly items = [
    { id: 'paneer_tikka', name: 'Paneer Tikka', category: 'starters', short: 'Smoky cottage cheese', description: 'Char-grilled paneer.', price: 24000, image: 'assets/images/paneer_tikka.jpg', veg: true, rating: 4.6, reviews: 120, popular: true, featured: true, spicy: true, defaultSpice: 'medium', addOns: [{ id: 'cheese', name: 'Extra Cheese', price: 3000 }], prep: 15 },
    { id: 'butter_chicken', name: 'Butter Chicken', category: 'mainCourse', short: 'Creamy makhani gravy', description: 'Chicken in tomato butter gravy.', price: 28000, image: 'assets/images/butter_chicken.jpg', veg: false, rating: 4.7, reviews: 189, popular: true, special: true, prep: 20 },
    { id: 'lassi', name: 'Sweet Lassi', category: 'beverages', short: 'Chilled yoghurt drink', description: 'Thick and sweet.', price: 9000, image: 'assets/images/lassi.jpg', veg: true, rating: 4.4, reviews: 60, prep: 5 },
    { id: 'gulab_jamun', name: 'Gulab Jamun', category: 'desserts', short: 'Warm syrup dumplings', description: 'Two pieces.', price: 11000, image: 'assets/images/gulab_jamun.jpg', veg: true, rating: 4.5, reviews: 80, available: false, prep: 5 },
  ];

  readonly settings: Json = {
    name: 'Test Bistro',
    taxName: 'GST',
    taxRate: 500,
    serviceRate: 0,
    utcOffset: 330,
    footer: 'Thank you!',
    showSoldOut: true,
    prepBuffer: 5,
    offers: [{ code: 'WELCOME10', title: 'Welcome', type: 'percent', value: 1000, min: 30000, max: 10000, active: true }],
    currency: 'INR',
  };

  readonly fetch: typeof fetch = async (input, init) => {
    const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, 'http://api.test');
    const method = (init?.method ?? 'GET').toUpperCase();
    const body = init?.body ? (JSON.parse(String(init.body)) as Json) : null;
    const headers = new Headers(init?.headers);
    const auth = headers.get('Authorization');
    const path = url.pathname.replace(/^\/api\/v1/, '');
    this.requests.push({ method, path, body, auth });
    if (this.delay) await new Promise((r) => setTimeout(r, this.delay));
    try {
      const result = this.route(method, path, body, auth);
      return new Response(JSON.stringify(result), { status: 200, headers: { 'Content-Type': 'application/json' } });
    } catch (error) {
      if (error instanceof Problem) {
        return new Response(JSON.stringify({ title: error.title, code: error.code, status: error.status }), { status: error.status, headers: { 'Content-Type': 'application/problem+json' } });
      }
      throw error;
    }
  };

  /** Moves an order on, as staff would. */
  setStatus(orderId: string, status: string): void {
    const order = this.orders.find((o) => o.id === orderId)!;
    order.status = status;
    (order.statusTimes as Json)[status] = new Date().toISOString();
  }

  private table(auth: string | null): number {
    const table = auth ? this.sessions.get(auth.replace('Bearer ', '')) : undefined;
    if (table == null) throw new Problem(401, 'unauthorized', 'Your session has ended.');
    return table;
  }

  private route(method: string, path: string, body: Json | null, auth: string | null): unknown {
    const key = `${method} ${path}`;
    if (key === 'GET /settings') {
      return {
        ...this.settings,
        takeaway: this.takeaway,
        location: { enabled: this.geofence.enabled, radius: this.geofence.radius, takeaway: false },
        delivery: this.deliverySettings,
      };
    }
    if (key === 'POST /guest/location-check') {
      this.table(auth);
      if (!this.geofence.enabled) return { required: false, allowed: true, radius: 0 };
      this.checkLocation(body);
      return { required: true, allowed: true, radius: this.geofence.radius };
    }
    if (key === 'GET /tables') return this.tables;
    if (key === 'GET /menu') {
      return {
        categories: [
          { id: 'starters', label: 'Starters', cover: 'assets/images/chicken_65.jpg', sort: 0, active: true },
          { id: 'mainCourse', label: 'Main Course', cover: 'assets/images/butter_chicken.jpg', sort: 1, active: true },
          { id: 'beverages', label: 'Beverages', cover: 'assets/images/cold_coffee.jpg', sort: 2, active: true },
          { id: 'desserts', label: 'Desserts', cover: 'assets/images/gulab_jamun.jpg', sort: 3, active: true },
        ],
        items: this.items,
        promotions: this.specials.map((s) => ({ kind: 'special', active: true, ...s })),
      };
    }
    if (key === 'POST /guest/sessions') {
      const payload = String(body?.qrPayload ?? '');
      let table: number;
      if (payload === 'DINEQR:DELIVERY') {
        if (!this.deliverySettings.enabled) throw new Problem(409, 'deliveryUnavailable', 'Home delivery is not available right now.');
        table = -1;
      } else if (payload === 'DINEQR:TAKEAWAY') {
        if (!this.takeaway) throw new Problem(409, 'takeawayUnavailable', 'Takeaway orders are not being taken right now. Please ask a staff member.');
        table = 0;
      } else {
        const match = /^DINEQR:TABLE:(\d{1,3})(?::[0-9a-f]{1,64})?$/i.exec(payload);
        if (!match) throw new Problem(400, 'unrecognized', 'This is not a DineQR code.');
        table = Number(match[1]);
        const found = this.tables.find((t) => t.number === table);
        if (!found) throw new Problem(404, 'notFound', 'This QR code points to a table that does not exist.');
        if (!found.active) throw new Problem(409, 'tableInactive', 'This table is not taking orders right now. Please ask a staff member.');
      }
      const token = `guest-${table}-${this.sessions.size + 1}`;
      this.sessions.set(token, table);
      return { guestToken: token, tableNumber: table, expiresAt: new Date(Date.now() + 6 * 3600_000).toISOString(), orderType: table === 0 ? 'takeaway' : table === -1 ? 'delivery' : 'dineIn' };
    }
    if (key === 'GET /legal/documents') return this.legalDocuments();
    if (key === 'GET /guest/legal') {
      this.table(auth);
      return this.legalStatus(auth!);
    }
    if (key === 'POST /guest/legal/acceptances') {
      this.table(auth);
      const mine = this.accepted.get(auth!) ?? {};
      for (const item of (body?.documents as { kind: 'terms' | 'privacy'; version: number }[]) ?? []) {
        if (this.legal[item.kind]?.version !== item.version) {
          throw new Problem(409, 'legalVersionChanged', 'The Terms & Conditions has just been updated. Please read the current version.');
        }
        mine[item.kind] = item.version;
      }
      this.accepted.set(auth!, mine);
      return this.legalStatus(auth!);
    }
    if (key === 'GET /orders') return this.orders.filter((o) => o.table === this.table(auth));
    if (key === 'POST /orders') {
      const table = this.table(auth);
      // The server's check: no order before the published documents are accepted.
      if (!(this.legalStatus(auth!).canOrder as boolean)) {
        throw new Problem(409, 'legalAcceptanceRequired', 'Please accept the Terms & Conditions and Privacy Policy before placing your order.');
      }
      // The GPS ordering area, measured from the position sent with the order.
      if (this.geofence.enabled && table !== 0) this.checkLocation((body?.location as Json | undefined) ?? null);
      return this.placeOrder(body!, table);
    }
    const delivery = /^\/orders\/([^/]+)\/(tracking|delivery-confirmation|messages|delivery-issues)$/.exec(path);
    if (delivery) return this.deliveryRoute(method, decodeURIComponent(delivery[1]!), delivery[2]!, body, auth);
    let match =/^\/orders\/([^/]+)\/bill$/.exec(path);
    if (method === 'GET' && match) return this.bills.find((b) => b.order === decodeURIComponent(match![1]!));
    match = /^\/orders\/([^/]+)\/feedback$/.exec(path);
    if (method === 'POST' && match) {
      const order = this.orders.find((o) => o.id === match![1])!;
      order.feedback = { rating: body!.rating, comment: body!.comment, submittedAt: new Date().toISOString() };
      return order;
    }
    throw new Problem(404, 'notFound', `No route ${key}`);
  }

  private deliveryRoute(method: string, orderId: string, what: string, body: Json | null, auth: string | null): unknown {
    const table = this.table(auth);
    const order = this.orders.find((o) => o.id === orderId && o.table === table);
    const tracking = this.tracking.get(orderId);
    if (!order || !tracking) throw new Problem(404, 'notFound', 'This order was not found.');
    if (what === 'tracking' && method === 'GET') return tracking;
    if (what === 'delivery-confirmation' && method === 'POST') {
      if (tracking.canRate !== true) throw new Problem(409, 'cannotRate', 'This delivery cannot be rated.');
      Object.assign(tracking, { rating: body!.rating, canRate: false });
      return tracking;
    }
    const messages = this.deliveryMessages.get(orderId) ?? [];
    if (what === 'messages' && method === 'GET') return messages;
    if (what === 'messages' && method === 'POST') {
      const message = { id: `m${messages.length + 1}`, sender: 'customer', senderName: 'You', kind: 'chat', body: body!.body, at: new Date().toISOString() };
      this.deliveryMessages.set(orderId, [...messages, message]);
      return message;
    }
    if (what === 'delivery-issues' && method === 'POST') {
      this.issues.push({ orderId, body: String(body!.body) });
      return { id: `i${this.issues.length}`, sender: 'customer', senderName: 'You', kind: 'issue', body: body!.body, at: new Date().toISOString() };
    }
    throw new Problem(404, 'notFound', `No route ${method} ${what}`);
  }

  /** The delivery order's tracking moved on (as the partner and the server would). */
  moveDelivery(orderId: string, patch: Json): void {
    Object.assign(this.tracking.get(orderId)!, patch);
  }

  /** Like the API's GeofenceRules: 403 unless a usable position is inside. */
  private checkLocation(location: Json | null): void {
    const lat = location?.latitude as number | undefined;
    const lon = location?.longitude as number | undefined;
    if (lat == null || lon == null) throw new Problem(403, 'locationRequired', 'Turn on location and allow DineQR to use it, then try again.');
    const rad = (d: number) => (d * Math.PI) / 180;
    const a =
      Math.sin(rad(lat - this.geofence.latitude) / 2) ** 2 +
      Math.cos(rad(this.geofence.latitude)) * Math.cos(rad(lat)) * Math.sin(rad(lon - this.geofence.longitude) / 2) ** 2;
    const distance = 2 * 6_371_008.8 * Math.asin(Math.sqrt(a));
    const accuracy = Number(location?.accuracy ?? 999);
    if (accuracy > 100) throw new Problem(403, 'locationInaccurate', 'Your location is not precise enough.');
    if (distance - Math.min(accuracy, 20) > this.geofence.radius) {
      throw new Problem(403, 'outsideRestaurantArea', "You are outside the restaurant's permitted location. Please move closer to the restaurant to place your order.");
    }
  }

  private legalDocuments(): Json[] {
    return (['terms', 'privacy'] as const)
      .filter((kind) => this.legal[kind])
      .map((kind) => ({
        kind,
        version: this.legal[kind]!.version,
        title: kind === 'terms' ? 'Terms & Conditions' : 'Privacy Policy',
        body: `## 1. About this ${kind} document\n\nVersion ${this.legal[kind]!.version} for **Test Bistro**.\n\n- First point\n- Second point`,
        changeSummary: this.legal[kind]!.changeSummary ?? '',
        publishedAt: '2026-11-01T04:30:00Z',
      }));
  }

  private legalStatus(auth: string): Json {
    const mine = this.accepted.get(auth) ?? {};
    const documents = (['terms', 'privacy'] as const)
      .filter((kind) => this.legal[kind])
      .map((kind) => {
        const doc = this.legal[kind]!;
        const accepted = mine[kind] ?? null;
        return {
          kind,
          version: doc.version,
          title: kind === 'terms' ? 'Terms & Conditions' : 'Privacy Policy',
          changeSummary: doc.changeSummary ?? '',
          required: accepted == null || accepted < (doc.mustAcceptFrom ?? doc.version),
          acceptedVersion: accepted,
        };
      });
    return { canOrder: documents.every((d) => !d.required), documents };
  }

  private placeOrder(body: Json, table: number): Json {
    if (this.failNextOrder) {
      const problem = this.failNextOrder;
      this.failNextOrder = null;
      throw new Problem(problem.status, problem.code, problem.title);
    }
    const existing = this.orders.find((o) => o.key === body.idempotencyKey);
    if (existing) return existing;
    const lines = (body.lines as Json[]).map((line) => {
      const item = this.items.find((i) => i.id === line.itemId)!;
      const options = (line.options as Json) ?? {};
      const addOns = (options.addOns as string[] | undefined) ?? [];
      const extra = addOns.reduce((sum, id) => sum + (item.addOns?.find((a) => a.id === id)?.price ?? 0), 0);
      return { itemId: item.id, name: item.name, image: item.image, isVeg: item.veg, unitPrice: item.price + extra, quantity: line.quantity, options: [] };
    });
    const subtotal = lines.reduce((sum, l) => sum + l.unitPrice * (l.quantity as number), 0);
    // Like the server: each line's best special offer, then the coupon on what is left.
    const savings = lines.reduce((total, l) => {
      let best = 0;
      for (const special of this.specials) {
        if (!special.items.some((i) => i.itemId === l.itemId)) continue;
        const unit = special.discountType === 'percent' ? Math.floor((l.unitPrice * special.value + 5000) / 10000) : special.value;
        best = Math.max(best, Math.min(unit, l.unitPrice));
      }
      return total + best * (l.quantity as number);
    }, 0);
    const rest = subtotal - savings;
    const offer = body.offerCode === 'WELCOME10' && rest >= 30000 ? Math.min(Math.floor((rest * 1000 + 5000) / 10000), 10000) : 0;
    const bill = BillBreakdown.fromSubtotal(subtotal, { taxRateBasisPoints: 500, taxName: 'GST', serviceChargeBasisPoints: 0 }, savings + offer, savings || offer ? 'Offers' : null);
    if (bill.total !== body.expectedTotal) throw new Problem(409, 'priceChanged', 'Prices changed since you opened the menu. Please review your cart.');
    const address = table === -1 ? (body.delivery as Json | undefined) : undefined;
    if (table === -1 && (!address?.name || !address.phone || !address.address || address.latitude == null || address.longitude == null)) {
      throw new Problem(400, 'deliveryDetailsRequired', 'Enter where to deliver your order.');
    }
    const id = `OD${String(this.nextOrder++).padStart(5, '0')}`;
    const now = new Date();
    const amounts = { subtotal: bill.subtotal, discount: bill.discount, discountLabel: bill.discountLabel, tax: bill.tax, total: bill.total, taxRate: 500, taxName: 'GST' };
    const order: Json = {
      id,
      key: body.idempotencyKey,
      table,
      createdAt: now.toISOString(),
      lines,
      ...amounts,
      instructions: body.instructions,
      status: 'placed',
      statusTimes: { placed: now.toISOString() },
      readyAt: new Date(now.getTime() + 25 * 60_000).toISOString(),
      source: 'guest',
    };
    if (address) {
      order.delivery = { status: 'pending', label: 'Waiting for a delivery partner', name: address.name, address: address.address, partner: null };
      this.tracking.set(id, {
        orderId: id,
        status: 'pending',
        statusLabel: 'Waiting for a delivery partner',
        orderStatus: 'placed',
        tracking: false,
        timeline: [
          { key: 'placed', label: 'Order placed', at: now.toISOString(), state: 'done' },
          { key: 'pickedUp', label: 'Picked up', at: null, state: 'upcoming' },
          { key: 'delivered', label: 'Delivered', at: null, state: 'upcoming' },
        ],
        partner: null,
        partnerLocation: null,
        route: null,
        restaurant: { name: 'Test Bistro', latitude: this.deliverySettings.pickupLatitude, longitude: this.deliverySettings.pickupLongitude, address: '1 Test Street', phone: '+914400000000', landmark: '' },
        destination: { name: address.name, latitude: address.latitude, longitude: address.longitude, address: address.address, phone: address.phone, landmark: address.landmark ?? '' },
        handoverCode: '4821',
        amountDue: bill.total,
        paymentMethod: 'cashOnDelivery',
        rating: null,
        canRate: false,
        cancelReason: null,
        deliveredAt: null,
      });
    }
    this.orders.push(order);
    this.bills.push({ id: `INV${id}`, number: `DQ-2026-${String(this.nextOrder).padStart(5, '0')}`, order: id, table, createdAt: now.toISOString(), lines, amounts, restaurant: { name: 'Test Bistro', footer: 'Thank you!' }, payments: [] });
    return order;
  }
}

class Problem extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    readonly title: string,
  ) {
    super(title);
  }
}
