import type { HubConnection } from '@microsoft/signalr';

export type DeliveryEventData = Record<string, unknown>;

/**
 * The live delivery hub (`/hubs/delivery-tracking`).
 *
 * Customers call [track] for their order. The server checks they may see it,
 * and the client joins it again after a reconnect. Partners send their GPS
 * with [sendLocations].
 *
 * Events are a convenience: screens also read the REST API, and read it again
 * on `connected`, so nothing is lost while disconnected.
 */
export class DeliveryHub {
  static readonly eventNames = [
    'delivery',
    'location',
    'message',
    'offer',
    'offerWithdrawn',
    'orderUpdated',
  ] as const;

  private hub: HubConnection | null = null;
  private retry: ReturnType<typeof setTimeout> | null = null;
  private wanted = false;
  private starting: Promise<void> | null = null;
  private readonly tracked = new Set<string>();
  private readonly listeners = new Set<(name: string, data: DeliveryEventData) => void>();

  constructor(
    private readonly hubUrl: string,
    private readonly token: () => string | null | Promise<string | null>,
  ) {}

  get isConnected(): boolean {
    return this.hub?.state === 'Connected';
  }

  on(listener: (name: string, data: DeliveryEventData) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  private emit(name: string, data: DeliveryEventData = {}): void {
    for (const listener of this.listeners) listener(name, data);
  }

  start(): Promise<void> {
    this.wanted = true;
    return (this.starting ??= this.connect().finally(() => {
      this.starting = null;
    }));
  }

  private async connect(): Promise<void> {
    if (this.isConnected) return;
    if (this.retry) clearTimeout(this.retry);
    await this.hub?.stop().catch(() => undefined);
    this.hub = null;
    if (!(await this.token())) return;
    const signalr = await import('@microsoft/signalr');
    const hub = new signalr.HubConnectionBuilder()
      .withUrl(this.hubUrl, { accessTokenFactory: async () => (await this.token()) ?? '' })
      .withAutomaticReconnect([0, 2000, 5000, 10_000, 20_000, 30_000])
      .configureLogging(signalr.LogLevel.None)
      .build();
    for (const name of DeliveryHub.eventNames) {
      hub.on(name, (data: unknown) => this.emit(name, data && typeof data === 'object' ? (data as DeliveryEventData) : {}));
    }
    hub.onreconnected(() => void this.rejoin());
    hub.onclose(() => this.scheduleRestart());
    this.hub = hub;
    try {
      await hub.start();
      await this.rejoin();
    } catch {
      this.scheduleRestart();
    }
  }

  private async rejoin(): Promise<void> {
    for (const orderId of this.tracked) await this.join(orderId);
    this.emit('connected');
  }

  private async join(orderId: string): Promise<boolean> {
    const hub = this.hub;
    if (!hub || hub.state !== 'Connected') return false;
    try {
      return (await hub.invoke<boolean>('TrackOrder', orderId)) === true;
    } catch {
      return false;
    }
  }

  /** Receives [orderId]'s positions and changes. False when not allowed (or not connected yet). */
  async track(orderId: string): Promise<boolean> {
    this.tracked.add(orderId);
    return this.join(orderId);
  }

  async untrack(orderId: string): Promise<void> {
    this.tracked.delete(orderId);
    const hub = this.hub;
    if (hub?.state !== 'Connected') return;
    await hub.invoke('StopTracking', orderId).catch(() => undefined);
  }

  /** Sends GPS readings live. Null when not connected or it failed: use REST instead. */
  async sendLocations(points: DeliveryEventData[]): Promise<DeliveryEventData | null> {
    const hub = this.hub;
    if (points.length === 0 || hub?.state !== 'Connected') return null;
    try {
      const result =
        points.length === 1
          ? await hub.invoke<unknown>('UpdateLocation', points[0])
          : await hub.invoke<unknown>('UpdateLocations', { points });
      return result && typeof result === 'object' ? (result as DeliveryEventData) : null;
    } catch {
      return null;
    }
  }

  private scheduleRestart(): void {
    if (!this.wanted) return;
    if (this.retry) clearTimeout(this.retry);
    this.retry = setTimeout(() => void this.start(), 10_000);
  }

  async stop(): Promise<void> {
    this.wanted = false;
    if (this.retry) clearTimeout(this.retry);
    const hub = this.hub;
    this.hub = null;
    await hub?.stop().catch(() => undefined);
  }
}
