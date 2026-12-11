import {
  ackFromJson,
  messageFromJson,
  readingToJson,
  type DeliveryMessage,
  type DeliveryPartner,
  type PartnerDelivery,
  type PartnerSummary,
  type VehicleType,
} from '../core/delivery';
import { ApiException } from '../services/api';
import { DeliveryHub } from '../services/deliveryHub';
import { Store } from '../state/store';
import type { CodeSent, PartnerClient } from './partnerClient';
import { WebGpsTracker, type GpsSnapshot } from './webGps';

export type PartnerPhase = 'starting' | 'signedOut' | 'signedIn' | 'unreachable';

export const partnerErrorText = (error: unknown) =>
  error instanceof ApiException ? error.message : 'Something went wrong. Please try again.';

/**
 * The partner's pages in the browser: the session, offers, the deliveries
 * they accepted, and their GPS while the page is open.
 *
 * Everything shown is read from the server (REST, read again on every live
 * event and every 30 seconds). Positions are the browser's real GPS fixes.
 */
export class PartnerStore extends Store {
  phase: PartnerPhase = 'starting';
  partner: DeliveryPartner | null = null;
  summary: PartnerSummary | null = null;
  offers: PartnerDelivery[] = [];
  active: PartnerDelivery[] = [];
  gps: GpsSnapshot;
  /** A problem to show once (a failed action, a session that ended). */
  notice: string | null = null;
  readonly messages = new Map<string, DeliveryMessage[]>();

  readonly hub: DeliveryHub;
  readonly tracker: WebGpsTracker;
  private poll: ReturnType<typeof setInterval> | null = null;
  private debounce: ReturnType<typeof setTimeout> | null = null;
  private refreshing: Promise<void> | null = null;
  private readonly tracked = new Set<string>();
  private readonly unsubscribe: Array<() => void> = [];
  private readonly pollMs: number;

  constructor(
    readonly client: PartnerClient,
    options: { hub?: DeliveryHub; tracker?: WebGpsTracker; pollMs?: number } = {},
  ) {
    super();
    this.hub = options.hub ?? new DeliveryHub(client.hubUrl, () => client.token());
    this.tracker =
      options.tracker ??
      new WebGpsTracker(
        async (points) => {
          const ack = await this.hub.sendLocations(points.map(readingToJson));
          return ack ? ackFromJson(ack) : null;
        },
        (points) => client.sendLocations(points),
      );
    this.gps = this.tracker.state;
    this.pollMs = options.pollMs ?? 30_000;
    client.onSignedOut = () => {
      this.endSession('Your sign-in ended. Please sign in again.');
    };
    this.unsubscribe.push(
      this.tracker.subscribe((s) => {
        this.gps = s;
        this.notify();
      }),
      this.hub.on((name, data) => this.onEvent(name, data)),
    );
  }

  get online(): boolean {
    return this.partner?.online === true;
  }

  async start(): Promise<void> {
    this.phase = 'starting';
    this.notify();
    try {
      const partner = await this.client.restore();
      if (!partner) {
        this.phase = 'signedOut';
        this.notify();
        return;
      }
      await this.signedIn(partner);
    } catch {
      this.phase = 'unreachable';
      this.notify();
    }
  }

  private async signedIn(partner: DeliveryPartner): Promise<void> {
    this.partner = partner;
    this.phase = 'signedIn';
    this.notify();
    void this.hub.start();
    this.poll ??= setInterval(() => void this.refresh(), this.pollMs);
    await this.refresh();
  }

  // ------------------------------------------------------------- sign-in

  requestCode(phone: string): Promise<CodeSent> {
    return this.client.requestCode(phone);
  }

  /** Signs in, or returns the token to register a new partner with. */
  async verifyCode(phone: string, code: string): Promise<string | null> {
    const result = await this.client.verifyCode(phone, code);
    if (!result.signedIn) return result.registrationToken;
    await this.signedIn(result.partner);
    return null;
  }

  async register(token: string, name: string, vehicle: VehicleType, number: string): Promise<void> {
    await this.signedIn(await this.client.register(token, name, vehicle, number));
  }

  async signOut(): Promise<void> {
    if (this.online) await this.client.setOnline(false).catch(() => undefined);
    await this.client.signOut();
    this.endSession(null);
  }

  private endSession(notice: string | null): void {
    if (this.poll) clearInterval(this.poll);
    this.poll = null;
    this.tracker.stop();
    void this.hub.stop();
    this.tracked.clear();
    this.partner = null;
    this.summary = null;
    this.offers = [];
    this.active = [];
    this.messages.clear();
    this.notice = notice;
    this.phase = 'signedOut';
    this.notify();
  }

  dispose(): void {
    if (this.poll) clearInterval(this.poll);
    if (this.debounce) clearTimeout(this.debounce);
    this.poll = null;
    for (const u of this.unsubscribe) u();
    this.tracker.stop();
    void this.hub.stop();
  }

  clearNotice(): void {
    this.notice = null;
    this.notify();
  }

  // ------------------------------------------------------------- data

  refresh(): Promise<void> {
    if (this.phase !== 'signedIn') return Promise.resolve();
    return (this.refreshing ??= (async () => {
      try {
        const [partner, summary, offers, active] = await Promise.all([
          this.client.profile(),
          this.client.summary(),
          this.client.offers(),
          this.client.active(),
        ]);
        if (this.phase !== 'signedIn') return;
        this.partner = partner;
        this.summary = summary;
        this.offers = offers;
        this.active = active;
        this.syncTracking();
      } catch (error) {
        if (error instanceof ApiException && error.isUnauthorized) return; // onSignedOut handles it
        // Offline for a moment: the last data stays on screen.
      } finally {
        this.refreshing = null;
        this.notify();
      }
    })());
  }

  private soon(): void {
    if (this.debounce) clearTimeout(this.debounce);
    this.debounce = setTimeout(() => void this.refresh(), 300);
  }

  private onEvent(name: string, data: Record<string, unknown>): void {
    if (this.phase !== 'signedIn') return;
    if (name === 'offerWithdrawn' && typeof data.orderId === 'string') {
      this.offers = this.offers.filter((o) => o.orderId !== data.orderId);
      this.notify();
      return;
    }
    if (name === 'message' && typeof data.orderId === 'string' && data.message && typeof data.message === 'object') {
      const message = messageFromJson(data.message as Record<string, unknown>);
      const list = this.messages.get(data.orderId) ?? [];
      if (!list.some((m) => m.id === message.id)) this.messages.set(data.orderId, [...list, message]);
      this.notify();
      return;
    }
    if (['offer', 'orderUpdated', 'delivery', 'connected'].includes(name)) this.soon();
  }

  /** GPS runs while online or delivering; live updates follow each accepted order. */
  private syncTracking(): void {
    const want = this.online || this.active.length > 0;
    if (want && this.gps.state === 'off') this.tracker.start();
    if (!want && this.gps.state !== 'off') this.tracker.stop();
    const ids = new Set(this.active.map((d) => d.orderId));
    for (const id of ids) {
      if (!this.tracked.has(id)) {
        this.tracked.add(id);
        void this.hub.track(id);
      }
    }
    for (const id of [...this.tracked]) {
      if (!ids.has(id)) {
        this.tracked.delete(id);
        void this.hub.untrack(id);
      }
    }
  }

  // ------------------------------------------------------------- actions

  /** Goes online or offline. Returns a problem to show, or null. */
  async setOnline(online: boolean): Promise<string | null> {
    if (online) {
      // The browser asks for permission now; a refusal shows in the GPS banner.
      this.tracker.start();
      if (this.gps.state === 'unavailable') return 'This browser cannot read your location.';
    }
    try {
      this.partner = await this.client.setOnline(online);
      this.syncTracking();
      this.notify();
      void this.refresh();
      return null;
    } catch (error) {
      if (online && this.active.length === 0) this.tracker.stop();
      return partnerErrorText(error);
    }
  }

  private async act(run: () => Promise<unknown>): Promise<string | null> {
    try {
      await run();
      await this.refresh();
      return null;
    } catch (error) {
      void this.refresh();
      return partnerErrorText(error);
    }
  }

  accept(orderId: string) {
    return this.act(() => this.client.accept(orderId));
  }

  reject(orderId: string) {
    return this.act(async () => {
      await this.client.reject(orderId);
      this.offers = this.offers.filter((o) => o.orderId !== orderId);
    });
  }

  arrivedAtRestaurant(orderId: string) {
    return this.act(() => this.client.arrivedAtRestaurant(orderId));
  }

  pickUp(orderId: string) {
    return this.act(() => this.client.pickUp(orderId));
  }

  arrivedAtCustomer(orderId: string) {
    return this.act(() => this.client.arrivedAtCustomer(orderId));
  }

  /** The delivered order, or a problem to show. */
  async complete(orderId: string, code: string, method?: 'cash' | 'upi', amount?: number): Promise<{ done: PartnerDelivery } | { problem: string }> {
    try {
      const done = await this.client.complete(orderId, code, method, amount);
      await this.refresh();
      return { done };
    } catch (error) {
      return { problem: partnerErrorText(error) };
    }
  }

  async loadMessages(orderId: string): Promise<void> {
    try {
      this.messages.set(orderId, await this.client.messages(orderId));
      this.notify();
    } catch {
      // The chat shows what arrived live.
    }
  }

  async sendMessage(orderId: string, body: string): Promise<string | null> {
    try {
      const message = await this.client.sendMessage(orderId, body);
      const list = this.messages.get(orderId) ?? [];
      if (!list.some((m) => m.id === message.id)) this.messages.set(orderId, [...list, message]);
      this.notify();
      return null;
    } catch (error) {
      return partnerErrorText(error);
    }
  }

  history(from: Date): Promise<PartnerDelivery[]> {
    return this.client.history(from);
  }
}
