import { useEffect, useMemo, useRef, useState } from 'react';
import { distanceBetween, formatDistance, type LatLng } from '../core/delivery';

/**
 * The delivery map. With a Google Maps key (`VITE_GOOGLE_MAPS_API_KEY`, a
 * browser key restricted to this site) it is a Google map; without one, the
 * same pins and route drawn to scale on a plain background (no streets).
 * Either way the positions are the real ones the server sent.
 */

export type PinKind = 'restaurant' | 'destination' | 'partner';

export interface MapPin {
  id: string;
  point: LatLng;
  kind: PinKind;
  label?: string;
  /** Degrees clockwise from north (the partner's direction of travel). */
  heading?: number | null;
  /** No new position for a while. */
  stale?: boolean;
}

export interface DeliveryMapProps {
  pins: MapPin[];
  /** The road route (Google), drawn solid. */
  route?: LatLng[];
  /** An estimate without a road route: a dashed straight line. */
  straightLine?: [LatLng, LatLng] | null;
  /** Lets the guest choose a point (the delivery location picker). */
  onPick?: (point: LatLng) => void;
  height?: number | string;
  /** Accessible description of what the map shows. */
  label: string;
}

const apiKey = ((import.meta.env.VITE_GOOGLE_MAPS_API_KEY as string | undefined) ?? '').trim();

/** Tests and pages force the plain drawing with this. */
export const mapsConfig = { forceSchematic: false };

const pinColors: Record<PinKind, string> = {
  restaurant: '#B5121B',
  destination: '#248A45',
  partner: '#2F5DA8',
};

export function DeliveryMap(props: DeliveryMapProps) {
  const useGoogle = apiKey !== '' && !mapsConfig.forceSchematic;
  return useGoogle ? <GoogleDeliveryMap {...props} /> : <SchematicMap {...props} />;
}

// ------------------------------------------------------------- schematic

const W = 1000;
const H = 640;
const PAD = 70;

function projection(points: LatLng[]) {
  const lats = points.map((p) => p.latitude);
  const lngs = points.map((p) => p.longitude);
  let minLat = Math.min(...lats);
  let maxLat = Math.max(...lats);
  let minLng = Math.min(...lngs);
  let maxLng = Math.max(...lngs);
  // At least ~300 m across, so a single pin is not infinitely zoomed.
  const minSpan = 0.003;
  if (maxLat - minLat < minSpan) {
    const mid = (maxLat + minLat) / 2;
    minLat = mid - minSpan / 2;
    maxLat = mid + minSpan / 2;
  }
  if (maxLng - minLng < minSpan) {
    const mid = (maxLng + minLng) / 2;
    minLng = mid - minSpan / 2;
    maxLng = mid + minSpan / 2;
  }
  // Equirectangular: longitude shrinks with the cosine of the latitude.
  const cos = Math.cos((((minLat + maxLat) / 2) * Math.PI) / 180);
  const spanX = (maxLng - minLng) * cos;
  const spanY = maxLat - minLat;
  const scale = Math.min((W - 2 * PAD) / spanX, (H - 2 * PAD) / spanY);
  const offX = (W - spanX * scale) / 2;
  const offY = (H - spanY * scale) / 2;
  return {
    project: (p: LatLng) => ({
      x: offX + (p.longitude - minLng) * cos * scale,
      y: offY + (maxLat - p.latitude) * scale,
    }),
    unproject: (x: number, y: number): LatLng => ({
      latitude: maxLat - (y - offY) / scale,
      longitude: minLng + (x - offX) / (cos * scale),
    }),
    /** Metres per drawing unit. */
    metresPerUnit: distanceBetween({ latitude: minLat, longitude: minLng }, { latitude: minLat, longitude: maxLng }) / ((maxLng - minLng) * cos * scale),
  };
}

function SchematicMap({ pins, route = [], straightLine, onPick, height = 280, label }: DeliveryMapProps) {
  const points = useMemo(() => [...pins.map((p) => p.point), ...route, ...(straightLine ?? [])], [pins, route, straightLine]);
  const svgRef = useRef<SVGSVGElement>(null);
  if (points.length === 0) {
    return (
      <div className="dmap dmap--empty" style={{ height }} role="img" aria-label={label}>
        <span className="t-caption">No location yet</span>
      </div>
    );
  }
  const { project, unproject, metresPerUnit } = projection(points);
  const path = route.map((p, i) => `${i === 0 ? 'M' : 'L'}${project(p).x.toFixed(1)},${project(p).y.toFixed(1)}`).join(' ');
  const dashed = straightLine ? [project(straightLine[0]), project(straightLine[1])] : null;
  // A scale bar of a round distance about a fifth of the width.
  const target = metresPerUnit * (W / 5);
  const nice = [50, 100, 200, 500, 1000, 2000, 5000, 10_000, 20_000].find((m) => m >= target) ?? 50_000;
  const barUnits = nice / metresPerUnit;

  const pick = (event: React.MouseEvent<SVGSVGElement>) => {
    if (!onPick || !svgRef.current) return;
    const rect = svgRef.current.getBoundingClientRect();
    if (rect.width === 0 || rect.height === 0) return;
    // preserveAspectRatio="xMidYMid meet": the drawing is scaled and centred.
    const scale = Math.min(rect.width / W, rect.height / H);
    const x = (event.clientX - rect.left - (rect.width - W * scale) / 2) / scale;
    const y = (event.clientY - rect.top - (rect.height - H * scale) / 2) / scale;
    onPick(unproject(x, y));
  };

  return (
    <div className="dmap" style={{ height }}>
      <svg
        ref={svgRef}
        viewBox={`0 0 ${W} ${H}`}
        preserveAspectRatio="xMidYMid meet"
        role="img"
        aria-label={label}
        onClick={pick}
        style={{ cursor: onPick ? 'crosshair' : undefined }}
      >
        <defs>
          <pattern id="dmap-grid" width="50" height="50" patternUnits="userSpaceOnUse">
            <path d="M50 0H0V50" fill="none" stroke="currentColor" strokeOpacity="0.07" />
          </pattern>
        </defs>
        <rect width={W} height={H} fill="url(#dmap-grid)" />
        {path && <path d={path} fill="none" stroke="#2F5DA8" strokeWidth="9" strokeLinecap="round" strokeLinejoin="round" opacity="0.85" />}
        {dashed && (
          <line
            x1={dashed[0]!.x}
            y1={dashed[0]!.y}
            x2={dashed[1]!.x}
            y2={dashed[1]!.y}
            stroke="#2F5DA8"
            strokeWidth="6"
            strokeDasharray="18 14"
            strokeLinecap="round"
            opacity="0.7"
          />
        )}
        {pins.map((pin) => {
          const { x, y } = project(pin.point);
          const color = pinColors[pin.kind];
          return (
            <g key={pin.id} transform={`translate(${x.toFixed(1)},${y.toFixed(1)})`} opacity={pin.stale ? 0.5 : 1} data-pin={pin.id}>
              {pin.kind === 'partner' ? (
                <>
                  <circle r="30" fill={color} opacity="0.18" />
                  {pin.heading != null && (
                    <path d="M0,-40 L10,-22 L-10,-22 Z" fill={color} transform={`rotate(${pin.heading})`} />
                  )}
                  <circle r="18" fill={color} stroke="#fff" strokeWidth="6" />
                </>
              ) : (
                <>
                  <path d="M0,0 C-16,-22 -22,-30 -22,-42 A22,22 0 1 1 22,-42 C22,-30 16,-22 0,0 Z" fill={color} stroke="#fff" strokeWidth="4" />
                  <circle cy="-42" r="8" fill="#fff" />
                </>
              )}
              {pin.label && (
                <text y={pin.kind === 'partner' ? 52 : 26} textAnchor="middle" fontSize="26" fontWeight="600" fill="currentColor">
                  {pin.label}
                </text>
              )}
            </g>
          );
        })}
        <g transform={`translate(${PAD / 2},${H - PAD / 2})`}>
          <line x1="0" y1="0" x2={barUnits} y2="0" stroke="currentColor" strokeWidth="4" />
          <line x1="0" y1="-8" x2="0" y2="8" stroke="currentColor" strokeWidth="4" />
          <line x1={barUnits} y1="-8" x2={barUnits} y2="8" stroke="currentColor" strokeWidth="4" />
          <text x={barUnits + 12} y="9" fontSize="24" fill="currentColor">
            {formatDistance(nice)}
          </text>
        </g>
      </svg>
    </div>
  );
}

// ---------------------------------------------------------------- google

type GoogleMaps = {
  maps: {
    Map: new (el: HTMLElement, options: object) => GMap;
    Marker: new (options: object) => GMarker;
    Polyline: new (options: object) => GPolyline;
    LatLngBounds: new () => { extend(p: object): void; isEmpty(): boolean };
    SymbolPath: { CIRCLE: number; FORWARD_CLOSED_ARROW: number };
    event: { addListener(target: object, name: string, handler: (e: { latLng?: { lat(): number; lng(): number } }) => void): { remove(): void } };
  };
};
type GMap = { fitBounds(b: object, padding?: number): void; setCenter(p: object): void; setZoom(z: number): void };
type GMarker = { setPosition(p: object): void; setMap(m: GMap | null): void; setIcon(i: object): void; setOpacity(o: number): void };
type GPolyline = { setPath(p: object[]): void; setMap(m: GMap | null): void };

let loading: Promise<GoogleMaps> | null = null;

/** Loads the Maps JavaScript API once. */
function loadGoogleMaps(): Promise<GoogleMaps> {
  const existing = (window as unknown as { google?: GoogleMaps }).google;
  if (existing?.maps) return Promise.resolve(existing);
  return (loading ??= new Promise<GoogleMaps>((resolve, reject) => {
    const script = document.createElement('script');
    script.src = `https://maps.googleapis.com/maps/api/js?key=${encodeURIComponent(apiKey)}&v=weekly`;
    script.async = true;
    script.onload = () => {
      const google = (window as unknown as { google?: GoogleMaps }).google;
      if (google?.maps) resolve(google);
      else reject(new Error('Google Maps did not load'));
    };
    script.onerror = () => {
      loading = null;
      reject(new Error('Google Maps did not load'));
    };
    document.head.appendChild(script);
  }));
}

const ll = (p: LatLng) => ({ lat: p.latitude, lng: p.longitude });

function GoogleDeliveryMap(props: DeliveryMapProps) {
  const { pins, route = [], straightLine, onPick, height = 280, label } = props;
  const el = useRef<HTMLDivElement>(null);
  const [google, setGoogle] = useState<GoogleMaps | null>(null);
  const [failed, setFailed] = useState(false);
  const map = useRef<GMap | null>(null);
  const markers = useRef(new Map<string, { marker: GMarker; at: LatLng; frame?: number }>());
  const lines = useRef<{ route?: GPolyline; dashed?: GPolyline }>({});
  const fitted = useRef('');
  const pickRef = useRef(onPick);
  pickRef.current = onPick;

  useEffect(() => {
    let alive = true;
    loadGoogleMaps().then(
      (g) => alive && setGoogle(g),
      () => alive && setFailed(true),
    );
    return () => {
      alive = false;
    };
  }, []);

  const initial = useRef(pins[0]?.point ?? straightLine?.[0]);

  // The map itself, once (the click listener with each run of the effect).
  useEffect(() => {
    if (!google || !el.current) return;
    const first = initial.current;
    map.current ??= new google.maps.Map(el.current, {
      center: first ? ll(first) : { lat: 20.59, lng: 78.96 },
      zoom: first ? 15 : 4,
      disableDefaultUI: true,
      zoomControl: true,
      clickableIcons: false,
      gestureHandling: 'greedy',
    });
    const listener = google.maps.event.addListener(map.current, 'click', (e) => {
      if (e.latLng && pickRef.current) pickRef.current({ latitude: e.latLng.lat(), longitude: e.latLng.lng() });
    });
    return () => listener.remove();
  }, [google]);

  // Pins: partners glide to each new position.
  useEffect(() => {
    const m = map.current;
    if (!google || !m) return;
    const seen = new Set<string>();
    for (const pin of pins) {
      seen.add(pin.id);
      const icon =
        pin.kind === 'partner'
          ? {
              path: pin.heading != null ? google.maps.SymbolPath.FORWARD_CLOSED_ARROW : google.maps.SymbolPath.CIRCLE,
              scale: pin.heading != null ? 6 : 9,
              rotation: pin.heading ?? 0,
              fillColor: pinColors.partner,
              fillOpacity: 1,
              strokeColor: '#fff',
              strokeWeight: 3,
            }
          : { path: google.maps.SymbolPath.CIRCLE, scale: 10, fillColor: pinColors[pin.kind], fillOpacity: 1, strokeColor: '#fff', strokeWeight: 3 };
      const existing = markers.current.get(pin.id);
      if (!existing) {
        const marker = new google.maps.Marker({ map: m, position: ll(pin.point), icon, title: pin.label ?? '' });
        markers.current.set(pin.id, { marker, at: pin.point });
        continue;
      }
      existing.marker.setIcon(icon);
      existing.marker.setOpacity(pin.stale ? 0.5 : 1);
      const from = existing.at;
      const to = pin.point;
      if (from.latitude === to.latitude && from.longitude === to.longitude) continue;
      if (existing.frame) cancelAnimationFrame(existing.frame);
      existing.at = to;
      // Jumps over 2 km (a new trip) move at once.
      if (distanceBetween(from, to) > 2000) {
        existing.marker.setPosition(ll(to));
        continue;
      }
      const start = performance.now();
      const step = (now: number) => {
        const t = Math.min(1, (now - start) / 1200);
        existing.marker.setPosition({
          lat: from.latitude + (to.latitude - from.latitude) * t,
          lng: from.longitude + (to.longitude - from.longitude) * t,
        });
        if (t < 1) existing.frame = requestAnimationFrame(step);
      };
      existing.frame = requestAnimationFrame(step);
    }
    for (const [id, entry] of markers.current) {
      if (seen.has(id)) continue;
      entry.marker.setMap(null);
      markers.current.delete(id);
    }
    // Fit everything in view when the set of places changes.
    const key = pins
      .filter((p) => p.kind !== 'partner')
      .map((p) => `${p.id}:${p.point.latitude.toFixed(4)},${p.point.longitude.toFixed(4)}`)
      .join('|');
    if (key !== fitted.current && pins.length > 0) {
      fitted.current = key;
      if (pins.length === 1) {
        m.setCenter(ll(pins[0]!.point));
        m.setZoom(16);
      } else {
        const bounds = new google.maps.LatLngBounds();
        for (const p of pins) bounds.extend(ll(p.point));
        m.fitBounds(bounds, 48);
      }
    }
  }, [google, pins]);

  // Route and straight line.
  useEffect(() => {
    const m = map.current;
    if (!google || !m) return;
    if (route.length > 1) {
      lines.current.route ??= new google.maps.Polyline({ map: m, strokeColor: pinColors.partner, strokeWeight: 5, strokeOpacity: 0.85 });
      lines.current.route.setPath(route.map(ll));
      lines.current.route.setMap(m);
    } else lines.current.route?.setMap(null);
    if (straightLine) {
      lines.current.dashed ??= new google.maps.Polyline({
        map: m,
        strokeOpacity: 0,
        icons: [{ icon: { path: 'M 0,-1 0,1', strokeOpacity: 0.8, strokeColor: pinColors.partner, scale: 3 }, offset: '0', repeat: '14px' }],
      });
      lines.current.dashed.setPath(straightLine.map(ll));
      lines.current.dashed.setMap(m);
    } else lines.current.dashed?.setMap(null);
  }, [google, route, straightLine]);

  if (failed) return <SchematicMap {...props} />;
  return <div ref={el} className="dmap" style={{ height }} role="region" aria-label={label} />;
}
