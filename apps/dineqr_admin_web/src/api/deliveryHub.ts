import type { HubConnection } from '@microsoft/signalr';

/**
 * Staff on the live delivery hub (`/hubs/delivery-tracking`). Staff who may
 * view deliveries join the board when they connect, and receive:
 * `deliveries` (a delivery changed), `partnerLocation` (a partner moved),
 * `partners` (a partner was added, changed, or went online or offline) and
 * `issue` (a customer reported a problem). `connected` follows each
 * (re)connection, and the board re-reads everything then.
 */
export const deliveryHubEvents = ['deliveries', 'partnerLocation', 'partners', 'issue'] as const;
export type DeliveryHubEvent = (typeof deliveryHubEvents)[number] | 'connected';

export class StaffDeliveryHub {
  private hub: HubConnection | null = null;
  private retry: ReturnType<typeof setTimeout> | null = null;
  private wanted = false;
  private readonly listeners = new Set<(name: DeliveryHubEvent, payload: Record<string, unknown>) => void>();
  private readonly stateListeners = new Set<() => void>();

  constructor(
    private readonly hubUrl: string,
    private readonly token: () => Promise<string | null>,
  ) {}

  get isConnected(): boolean {
    return this.hub?.state === 'Connected';
  }

  on(listener: (name: DeliveryHubEvent, payload: Record<string, unknown>) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  onStateChange(listener: () => void): () => void {
    this.stateListeners.add(listener);
    return () => this.stateListeners.delete(listener);
  }

  private emit(name: DeliveryHubEvent, payload: unknown = {}): void {
    const data = payload && typeof payload === 'object' ? (payload as Record<string, unknown>) : {};
    for (const listener of this.listeners) listener(name, data);
  }

  private changed(): void {
    for (const listener of this.stateListeners) listener();
  }

  async start(): Promise<void> {
    this.wanted = true;
    if (this.retry) clearTimeout(this.retry);
    await this.hub?.stop().catch(() => undefined);
    this.hub = null;
    if (!(await this.token())) return;
    const signalr = await import('@microsoft/signalr');
    const hub = new signalr.HubConnectionBuilder()
      .withUrl(this.hubUrl, { accessTokenFactory: async () => (await this.token()) ?? '' })
      .withAutomaticReconnect()
      .configureLogging(signalr.LogLevel.None)
      .build();
    for (const name of deliveryHubEvents) hub.on(name, (payload?: unknown) => this.emit(name, payload));
    hub.onreconnecting(() => this.changed());
    hub.onreconnected(() => {
      this.changed();
      this.emit('connected');
    });
    hub.onclose(() => {
      this.changed();
      this.scheduleRestart();
    });
    this.hub = hub;
    try {
      await hub.start();
      this.changed();
      this.emit('connected');
    } catch {
      this.changed();
      this.scheduleRestart();
    }
  }

  private scheduleRestart(): void {
    if (!this.wanted) return;
    if (this.retry) clearTimeout(this.retry);
    this.retry = setTimeout(() => void this.start(), 15_000);
  }

  async stop(): Promise<void> {
    this.wanted = false;
    if (this.retry) clearTimeout(this.retry);
    const hub = this.hub;
    this.hub = null;
    await hub?.stop().catch(() => undefined);
    this.changed();
  }
}
