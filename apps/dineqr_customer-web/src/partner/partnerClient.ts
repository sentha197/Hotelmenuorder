import {
  ackFromJson,
  messageFromJson,
  partnerDeliveryFromJson,
  partnerFromJson,
  readingToJson,
  summaryFromJson,
  type DeliveryMessage,
  type DeliveryPartner,
  type GpsReading,
  type LocationAck,
  type PartnerDelivery,
  type PartnerSummary,
  type VehicleType,
} from '../core/delivery';
import type { ApiConfig } from '../config';
import { ApiException, problemToException } from '../services/api';

type Json = Record<string, unknown>;

const BASE = '/delivery-partners';
/** Only says a sign-in exists on this device (no secret), so a reload asks the server. */
const SIGNED_IN_KEY = 'dineqr.partner.signedIn';
/** This tab's short-lived access token, so a reload does not need a refresh. */
const ACCESS_KEY = 'dineqr.partner.access';

export interface CodeSent {
  maskedPhone: string;
  resendAfter: number;
  codeLength: number;
}

export type LoginResult = { signedIn: true; partner: DeliveryPartner } | { signedIn: false; registrationToken: string };

function readAccess(): { token: string; expires: number } | null {
  try {
    const raw = window.sessionStorage.getItem(ACCESS_KEY);
    return raw ? (JSON.parse(raw) as { token: string; expires: number }) : null;
  } catch {
    return null;
  }
}

function writeAccess(value: { token: string; expires: number } | null): void {
  try {
    if (value) window.sessionStorage.setItem(ACCESS_KEY, JSON.stringify(value));
    else window.sessionStorage.removeItem(ACCESS_KEY);
  } catch {
    // Kept in memory only.
  }
}

function writeSignedIn(on: boolean): void {
  try {
    if (on) window.localStorage.setItem(SIGNED_IN_KEY, '1');
    else window.localStorage.removeItem(SIGNED_IN_KEY);
  } catch {
    // Storage blocked: the session lasts until the tab closes.
  }
}

function readSignedIn(): boolean {
  try {
    return window.localStorage.getItem(SIGNED_IN_KEY) === '1';
  } catch {
    return false;
  }
}

/**
 * A delivery partner's sign-in in the browser.
 *
 * The 30-day refresh token never reaches page scripts. The server keeps it in
 * an HttpOnly cookie (asked for with `X-DineQR-Auth: cookie`), sent only to
 * the partner sign-in endpoints. The short-lived access token is kept in
 * memory and in this tab's session storage.
 *
 * Browsers send that cookie only when this site and the API are the same
 * site (the API served under this site, or a shared parent domain). Where
 * they are not, the partner signs in again with an SMS code once the access
 * token runs out.
 */
export class PartnerClient {
  private access: string | null = null;
  private accessExpires = 0;
  private renewing: Promise<boolean> | null = null;
  partner: DeliveryPartner | null = null;
  /** The server ended the session (signed out elsewhere, deactivated). */
  onSignedOut: (() => void) | null = null;

  constructor(
    readonly config: ApiConfig,
    private readonly fetchImpl: typeof fetch = (...args) => fetch(...args),
  ) {
    const saved = readAccess();
    if (saved && saved.expires > Date.now() + 30_000) {
      this.access = saved.token;
      this.accessExpires = saved.expires;
    }
  }

  get hubUrl(): string {
    return `${this.config.baseUrl}/hubs/delivery-tracking`;
  }

  get hasSession(): boolean {
    return this.access != null || readSignedIn();
  }

  private async request<T>(method: string, path: string, body?: unknown, options: { auth?: 'cookie' | 'bearer' | 'none'; query?: Record<string, string> } = {}): Promise<T> {
    const auth = options.auth ?? 'bearer';
    const headers: Record<string, string> = { Accept: 'application/json' };
    if (body !== undefined) headers['Content-Type'] = 'application/json; charset=utf-8';
    if (auth === 'cookie') headers['X-DineQR-Auth'] = 'cookie';
    if (auth === 'bearer' && this.access) headers.Authorization = `Bearer ${this.access}`;
    const query = options.query && Object.keys(options.query).length ? `?${new URLSearchParams(options.query)}` : '';
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.config.timeoutMs);
    let response: Response;
    try {
      response = await this.fetchImpl(`${this.config.baseUrl}/api/v1${path}${query}`, {
        method,
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
        signal: controller.signal,
        // The refresh cookie goes only with the sign-in calls.
        credentials: auth === 'cookie' ? 'include' : 'omit',
      });
    } catch {
      throw controller.signal.aborted ? ApiException.timeout() : ApiException.network();
    } finally {
      clearTimeout(timer);
    }
    const text = await response.text();
    let decoded: unknown = null;
    if (text) {
      try {
        decoded = JSON.parse(text);
      } catch {
        decoded = null;
      }
    }
    if (response.ok) return decoded as T;
    throw problemToException(response.status, decoded);
  }

  /** A signed-in call, renewing the access token once when it ran out. */
  async call<T>(method: string, path: string, body?: unknown, query?: Record<string, string>): Promise<T> {
    if ((!this.access || Date.now() > this.accessExpires - 30_000) && !(await this.renew()) && !this.access) {
      throw new ApiException(401, 'unauthorized', 'Please sign in again.');
    }
    try {
      return await this.request<T>(method, path, body, { query });
    } catch (error) {
      if (!(error instanceof ApiException) || !error.isUnauthorized) throw error;
      if (!(await this.renew())) throw error;
      return this.request<T>(method, path, body, { query });
    }
  }

  private adopt(json: Json): DeliveryPartner {
    this.access = json.accessToken as string;
    this.accessExpires = new Date(json.accessTokenExpiresAt as string).getTime();
    this.partner = partnerFromJson(json.partner as Json);
    writeAccess({ token: this.access, expires: this.accessExpires });
    writeSignedIn(true);
    return this.partner;
  }

  /** The current access token (renewed shortly before it runs out), for the live connection. */
  async token(): Promise<string | null> {
    if (this.access && Date.now() < this.accessExpires - 30_000) return this.access;
    await this.renew();
    return this.access;
  }

  async requestCode(phone: string): Promise<CodeSent> {
    const json = await this.request<Json>('POST', `${BASE}/otp`, { phone: phone.trim() }, { auth: 'none' });
    return {
      maskedPhone: (json.phone as string | undefined) ?? '',
      resendAfter: (json.resendAfter as number | undefined) ?? 30,
      codeLength: (json.codeLength as number | undefined) ?? 6,
    };
  }

  async verifyCode(phone: string, code: string): Promise<LoginResult> {
    const json = await this.request<Json>('POST', `${BASE}/login`, { phone: phone.trim(), code: code.trim() }, { auth: 'cookie' });
    if (json.status === 'signedIn' && json.auth && typeof json.auth === 'object') {
      return { signedIn: true, partner: this.adopt(json.auth as Json) };
    }
    return { signedIn: false, registrationToken: (json.registrationToken as string | undefined) ?? '' };
  }

  async register(registrationToken: string, name: string, vehicleType: VehicleType, vehicleNumber: string): Promise<DeliveryPartner> {
    return this.adopt(
      await this.request<Json>(
        'POST',
        `${BASE}/register`,
        { registrationToken, name: name.trim(), vehicleType, vehicleNumber: vehicleNumber.trim() },
        { auth: 'cookie' },
      ),
    );
  }

  /** Picks up the session after a reload. Null when there is none (or it ended). */
  async restore(): Promise<DeliveryPartner | null> {
    if (!this.hasSession) return null;
    try {
      this.partner = await this.profile();
      return this.partner;
    } catch (error) {
      if (error instanceof ApiException && (error.isOffline || error.status >= 500)) throw error;
      this.forget();
      return null;
    }
  }

  renew(): Promise<boolean> {
    return (this.renewing ??= (async () => {
      try {
        this.adopt(await this.request<Json>('POST', `${BASE}/refresh`, {}, { auth: 'cookie' }));
        return true;
      } catch (error) {
        // Only a refusal ends the session; being offline or rate limited does not.
        if (error instanceof ApiException && (error.isUnauthorized || error.status === 400)) {
          const had = this.access != null || readSignedIn();
          this.forget();
          if (had) this.onSignedOut?.();
        }
        return false;
      } finally {
        this.renewing = null;
      }
    })());
  }

  async signOut(): Promise<void> {
    try {
      await this.request('POST', `${BASE}/logout`, {}, { auth: 'cookie' });
    } catch {
      // The session expires on the server anyway.
    }
    this.forget();
  }

  private forget(): void {
    this.access = null;
    this.accessExpires = 0;
    this.partner = null;
    writeAccess(null);
    writeSignedIn(false);
  }

  // ------------------------------------------------------------ partner API

  async profile(): Promise<DeliveryPartner> {
    return partnerFromJson(await this.call<Json>('GET', `${BASE}/profile`));
  }

  async setOnline(online: boolean): Promise<DeliveryPartner> {
    this.partner = partnerFromJson(await this.call<Json>('PUT', `${BASE}/availability`, { online }));
    return this.partner;
  }

  async summary(): Promise<PartnerSummary> {
    return summaryFromJson(await this.call<Json>('GET', `${BASE}/summary`));
  }

  async offers(): Promise<PartnerDelivery[]> {
    return (await this.call<Json[]>('GET', `${BASE}/available-orders`)).map(partnerDeliveryFromJson);
  }

  async active(): Promise<PartnerDelivery[]> {
    return (await this.call<Json[]>('GET', `${BASE}/active-orders`)).map(partnerDeliveryFromJson);
  }

  async history(from: Date): Promise<PartnerDelivery[]> {
    return (await this.call<Json[]>('GET', `${BASE}/history`, undefined, { from: from.toISOString() })).map(partnerDeliveryFromJson);
  }

  private async action(orderId: string, action: string, body?: unknown): Promise<PartnerDelivery> {
    return partnerDeliveryFromJson(await this.call<Json>('POST', `${BASE}/orders/${encodeURIComponent(orderId)}/${action}`, body ?? {}));
  }

  accept(orderId: string) {
    return this.action(orderId, 'accept');
  }

  async reject(orderId: string): Promise<void> {
    await this.call('POST', `${BASE}/orders/${encodeURIComponent(orderId)}/reject`, {});
  }

  arrivedAtRestaurant(orderId: string) {
    return this.action(orderId, 'arrived');
  }

  pickUp(orderId: string) {
    return this.action(orderId, 'pickup');
  }

  arrivedAtCustomer(orderId: string) {
    return this.action(orderId, 'arrived-at-customer');
  }

  /** Hands over with the customer's code; [method] and [amount] (paise) when money was due. */
  complete(orderId: string, code: string, method?: 'cash' | 'upi', amount?: number) {
    return this.action(orderId, 'complete', { code: code.trim(), ...(method ? { method, amount } : {}) });
  }

  async messages(orderId: string): Promise<DeliveryMessage[]> {
    return (await this.call<Json[]>('GET', `${BASE}/orders/${encodeURIComponent(orderId)}/messages`)).map(messageFromJson);
  }

  async sendMessage(orderId: string, body: string): Promise<DeliveryMessage> {
    return messageFromJson(await this.call<Json>('POST', `${BASE}/orders/${encodeURIComponent(orderId)}/messages`, { body }));
  }

  /** The REST fallback for positions. */
  async sendLocations(points: GpsReading[]): Promise<LocationAck> {
    return ackFromJson(await this.call<Json>('POST', '/delivery-tracking/location', { points: points.map(readingToJson) }));
  }
}
