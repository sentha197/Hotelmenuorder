import type { GpsReading, LocationAck } from '../core/delivery';
import { ApiException } from '../services/api';

export type GpsState = 'off' | 'starting' | 'running' | 'denied' | 'unavailable';

export interface GpsSnapshot {
  state: GpsState;
  lastFix: GpsReading | null;
  /** Readings waiting for the connection. */
  pending: number;
  offline: boolean;
  lastAck: LocationAck | null;
}

/** Sends readings live; null when not connected (REST is used instead). */
export type LiveSender = (points: GpsReading[]) => Promise<LocationAck | null>;
export type RestSender = (points: GpsReading[]) => Promise<LocationAck>;

/** The server refuses readings older than 30 minutes, or worse than 150 m. */
const MAX_AGE_MS = 29 * 60_000;
const MAX_ACCURACY = 150;
const MAX_BUFFERED = 500;

/**
 * The partner's position from the browser's GPS while the page is open.
 * Browsers stop reading the GPS in the background, so the page keeps the
 * screen awake while online (Wake Lock) and tells the partner to keep it
 * open; the Android app is the one that tracks with the screen off.
 */
export class WebGpsTracker {
  private watchId: number | null = null;
  private buffer: GpsReading[] = [];
  private interval = 10;
  private lastSent = 0;
  private sending = false;
  private wakeLock: { release(): Promise<void> } | null = null;
  private snapshot: GpsSnapshot = { state: 'off', lastFix: null, pending: 0, offline: false, lastAck: null };
  private readonly listeners = new Set<(s: GpsSnapshot) => void>();

  constructor(
    private readonly live: LiveSender,
    private readonly rest: RestSender,
    private readonly geolocation: Geolocation | undefined = typeof navigator === 'undefined' ? undefined : navigator.geolocation,
    private readonly now: () => number = () => Date.now(),
  ) {}

  get state(): GpsSnapshot {
    return this.snapshot;
  }

  subscribe(listener: (s: GpsSnapshot) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  private update(patch: Partial<GpsSnapshot>): void {
    this.snapshot = { ...this.snapshot, ...patch, pending: this.buffer.length };
    for (const l of this.listeners) l(this.snapshot);
  }

  start(): void {
    if (this.watchId != null) return;
    if (!this.geolocation) {
      this.update({ state: 'unavailable' });
      return;
    }
    this.update({ state: 'starting' });
    this.watchId = this.geolocation.watchPosition(
      (fix) => this.onReading(fix),
      (error) => {
        if (error.code === error.PERMISSION_DENIED) {
          this.stopWatching();
          this.update({ state: 'denied' });
        } else if (this.snapshot.state !== 'running') {
          this.update({ state: 'unavailable' });
        }
      },
      { enableHighAccuracy: true, maximumAge: 5000, timeout: 30_000 },
    );
    void this.keepAwake();
  }

  stop(): void {
    this.stopWatching();
    void this.wakeLock?.release().catch(() => undefined);
    this.wakeLock = null;
    void this.flush();
    this.update({ state: 'off' });
  }

  private stopWatching(): void {
    if (this.watchId != null) this.geolocation?.clearWatch(this.watchId);
    this.watchId = null;
  }

  private async keepAwake(): Promise<void> {
    const lock = (navigator as Navigator & { wakeLock?: { request(type: 'screen'): Promise<{ release(): Promise<void> }> } }).wakeLock;
    if (!lock || this.wakeLock) return;
    try {
      this.wakeLock = await lock.request('screen');
    } catch {
      // Not allowed (battery saver, or the page is hidden): GPS still runs while open.
    }
  }

  private onReading(fix: GeolocationPosition): void {
    const reading: GpsReading = {
      latitude: fix.coords.latitude,
      longitude: fix.coords.longitude,
      accuracy: fix.coords.accuracy,
      speed: fix.coords.speed != null && fix.coords.speed >= 0 ? fix.coords.speed : null,
      heading: fix.coords.heading != null && !Number.isNaN(fix.coords.heading) ? fix.coords.heading : null,
      recordedAt: new Date(fix.timestamp || this.now()),
    };
    if (reading.accuracy <= MAX_ACCURACY) {
      this.buffer.push(reading);
      if (this.buffer.length > MAX_BUFFERED) this.buffer.splice(0, this.buffer.length - MAX_BUFFERED);
    }
    this.update({ state: 'running', lastFix: reading });
    if (this.now() - this.lastSent >= this.interval * 1000) void this.flush();
  }

  /** Sends what is buffered: live first, else REST; kept when offline. */
  async flush(): Promise<void> {
    if (this.sending || this.buffer.length === 0) return;
    this.sending = true;
    try {
      const cutoff = this.now() - MAX_AGE_MS;
      this.buffer = this.buffer.filter((r) => r.recordedAt.getTime() >= cutoff);
      while (this.buffer.length > 0) {
        const batch = this.buffer.slice(0, 100);
        let ack = await this.live(batch);
        if (!ack) {
          try {
            ack = await this.rest(batch);
          } catch (error) {
            if (error instanceof ApiException && (error.isOffline || error.status >= 500)) {
              this.update({ offline: true });
              return;
            }
            // Refused outright: these readings will never be accepted.
            this.buffer.splice(0, batch.length);
            this.lastSent = this.now();
            continue;
          }
        }
        this.buffer.splice(0, batch.length);
        this.lastSent = this.now();
        this.interval = Math.min(120, Math.max(2, ack.nextInterval));
        this.update({ offline: false, lastAck: ack });
      }
    } finally {
      this.sending = false;
      this.update({});
    }
  }
}
