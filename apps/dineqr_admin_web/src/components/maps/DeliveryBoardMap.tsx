import { useEffect, useMemo, useRef, useState } from 'react';
import { googleMapsKey } from '@/config/env';
import { distanceBetween, formatDistance, isValidPoint, type LatLng } from '@/core/delivery';
import { loadGoogleMaps, type GoogleMap, type GoogleMaps, type GoogleMarker } from './googleMaps';

export type BoardPinKind = 'restaurant' | 'partner' | 'partnerBusy' | 'partnerStale' | 'destination';

export interface BoardPin {
  id: string;
  point: LatLng;
  kind: BoardPinKind;
  label: string;
}

const colors: Record<BoardPinKind, string> = {
  restaurant: '#d62828',
  partner: '#16a34a',
  partnerBusy: '#2563eb',
  partnerStale: '#9ca3af',
  destination: '#f59e0b',
};

export const boardPinLegend: { kind: BoardPinKind; label: string }[] = [
  { kind: 'restaurant', label: 'Restaurant' },
  { kind: 'partner', label: 'Free partner' },
  { kind: 'partnerBusy', label: 'Delivering' },
  { kind: 'partnerStale', label: 'No GPS for 2 min' },
  { kind: 'destination', label: 'Customer' },
];

/** Tests force the drawing (jsdom has no Maps API). */
export const boardMapConfig = { forceDrawing: false };

/**
 * The delivery board's map: the restaurant, every partner's last reported
 * position and each delivery's customer. [route] draws the selected
 * delivery's road route (or a dashed straight line when the server had no
 * road route). With a Google Maps key it is a Google map; without one the
 * same positions drawn to scale on a plain background (no streets).
 */
export function DeliveryBoardMap({ pins, route, straight, onSelect }: { pins: BoardPin[]; route?: LatLng[]; straight?: [LatLng, LatLng] | null; onSelect?: (id: string) => void }) {
  const valid = pins.filter((p) => isValidPoint(p.point));
  const [maps, setMaps] = useState<GoogleMaps | null | 'loading'>(googleMapsKey && !boardMapConfig.forceDrawing ? 'loading' : null);
  useEffect(() => {
    if (maps !== 'loading') return;
    let alive = true;
    void loadGoogleMaps().then((m) => alive && setMaps(m));
    return () => {
      alive = false;
    };
  }, [maps]);

  return (
    <div className="relative">
      {maps && maps !== 'loading' ? (
        <GoogleBoard maps={maps} pins={valid} route={route} straight={straight} onSelect={onSelect} />
      ) : (
        <DrawnBoard pins={valid} route={route} straight={straight} onSelect={onSelect} />
      )}
      <ul className="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-[11.5px] text-muted" aria-label="Map key">
        {boardPinLegend.map((l) => (
          <li key={l.kind} className="flex items-center gap-1.5">
            <span className="inline-block h-2.5 w-2.5 rounded-full" style={{ background: colors[l.kind] }} aria-hidden />
            {l.label}
          </li>
        ))}
      </ul>
    </div>
  );
}

function GoogleBoard({ maps, pins, route, straight, onSelect }: { maps: GoogleMaps; pins: BoardPin[]; route?: LatLng[]; straight?: [LatLng, LatLng] | null; onSelect?: (id: string) => void }) {
  const box = useRef<HTMLDivElement>(null);
  const map = useRef<GoogleMap | null>(null);
  const markers = useRef(new Map<string, GoogleMarker>());
  const line = useRef<{ setMap: (m: unknown) => void; setPath: (p: { lat: number; lng: number }[]) => void } | null>(null);
  const fitted = useRef(false);
  const select = useRef(onSelect);
  select.current = onSelect;

  useEffect(() => {
    if (!box.current) return;
    map.current = new maps.Map(box.current, { center: { lat: 20.5937, lng: 78.9629 }, zoom: 13, streetViewControl: false, mapTypeControl: false, fullscreenControl: true });
    const all = markers.current;
    return () => {
      for (const m of all.values()) m.setMap(null);
      all.clear();
      line.current?.setMap(null);
      line.current = null;
      map.current = null;
      fitted.current = false;
    };
  }, [maps]);

  useEffect(() => {
    const m = map.current;
    if (!m) return;
    const seen = new Set<string>();
    for (const pin of pins) {
      seen.add(pin.id);
      const position = { lat: pin.point.latitude, lng: pin.point.longitude };
      const icon = { path: maps.SymbolPath.CIRCLE, scale: pin.kind === 'restaurant' ? 9 : 7, fillColor: colors[pin.kind], fillOpacity: 1, strokeColor: '#fff', strokeWeight: 2 };
      const existing = markers.current.get(pin.id);
      if (existing) {
        existing.setPosition(position);
        existing.setTitle(pin.label);
        (existing as unknown as { setIcon: (i: object) => void }).setIcon(icon);
      } else {
        const marker = new maps.Marker({ position, map: m, title: pin.label, icon });
        marker.addListener('click', () => select.current?.(pin.id));
        markers.current.set(pin.id, marker);
      }
    }
    for (const [id, marker] of markers.current) {
      if (!seen.has(id)) {
        marker.setMap(null);
        markers.current.delete(id);
      }
    }
    if (!fitted.current && pins.length > 0) {
      const bounds = new maps.LatLngBounds();
      for (const pin of pins) bounds.extend({ lat: pin.point.latitude, lng: pin.point.longitude });
      m.fitBounds(bounds, 48);
      if (pins.length === 1) m.setZoom(15);
      fitted.current = true;
    }
  }, [maps, pins]);

  useEffect(() => {
    const m = map.current;
    if (!m) return;
    const path = route && route.length > 1 ? route : straight ?? null;
    line.current?.setMap(null);
    line.current = null;
    if (!path) return;
    const dashed = !(route && route.length > 1);
    line.current = new maps.Polyline({
      map: m,
      path: path.map((p) => ({ lat: p.latitude, lng: p.longitude })),
      strokeColor: '#2563eb',
      strokeOpacity: dashed ? 0 : 0.9,
      strokeWeight: 4,
      icons: dashed ? [{ icon: { path: 'M 0,-1 0,1', strokeOpacity: 0.9, scale: 3 }, offset: '0', repeat: '14px' }] : [],
    });
  }, [maps, route, straight]);

  return <div ref={box} className="h-[420px] w-full overflow-hidden rounded-2xl border border-line bg-panel-2" role="region" aria-label="Live map of deliveries and partners" />;
}

const W = 640;
const H = 420;
const PAD = 36;

function DrawnBoard({ pins, route, straight, onSelect }: { pins: BoardPin[]; route?: LatLng[]; straight?: [LatLng, LatLng] | null; onSelect?: (id: string) => void }) {
  const projection = useMemo(() => {
    const points = [...pins.map((p) => p.point), ...(route ?? []), ...(straight ?? [])];
    if (points.length === 0) return null;
    const lat0 = points.reduce((s, p) => s + p.latitude, 0) / points.length;
    const k = Math.cos((lat0 * Math.PI) / 180);
    const xs = points.map((p) => p.longitude * k);
    const ys = points.map((p) => p.latitude);
    const minX = Math.min(...xs);
    const maxX = Math.max(...xs);
    const minY = Math.min(...ys);
    const maxY = Math.max(...ys);
    // At least ~500 m across, so a single pin is not infinitely zoomed.
    const span = Math.max(maxX - minX, maxY - minY, 0.0045);
    const scale = Math.min((W - 2 * PAD) / span, (H - 2 * PAD) / span);
    const cx = (minX + maxX) / 2;
    const cy = (minY + maxY) / 2;
    const project = (p: LatLng) => ({ x: W / 2 + (p.longitude * k - cx) * scale, y: H / 2 - (p.latitude - cy) * scale });
    // Metres per pixel, for the scale bar.
    const a = { latitude: cy, longitude: cx / k };
    const b = { latitude: cy, longitude: (cx + 100 / scale) / k };
    const metresPer100 = distanceBetween(a, b);
    return { project, metresPer100 };
  }, [pins, route, straight]);

  if (!projection) {
    return (
      <div className="grid h-[420px] place-items-center rounded-2xl border border-line bg-panel-2 text-[13px] text-muted" role="region" aria-label="Live map of deliveries and partners">
        No positions yet. Partners appear here once their phones report GPS.
      </div>
    );
  }
  const { project, metresPer100 } = projection;
  const nice = [50, 100, 200, 500, 1000, 2000, 5000, 10_000, 20_000].find((m) => m >= metresPer100 * 0.6) ?? 20_000;
  const barPx = (nice / metresPer100) * 100;
  const path = (pts: LatLng[]) => pts.map((p, i) => `${i ? 'L' : 'M'}${project(p).x.toFixed(1)},${project(p).y.toFixed(1)}`).join(' ');

  return (
    <svg viewBox={`0 0 ${W} ${H}`} className="h-[420px] w-full rounded-2xl border border-line bg-panel-2" role="img" aria-label="Live map of deliveries and partners, drawn to scale without streets">
      {route && route.length > 1 && <path d={path(route)} fill="none" stroke="#2563eb" strokeWidth={4} strokeLinejoin="round" strokeLinecap="round" opacity={0.85} />}
      {(!route || route.length < 2) && straight && <path d={path(straight)} fill="none" stroke="#2563eb" strokeWidth={3} strokeDasharray="8 8" opacity={0.8} />}
      {pins.map((pin) => {
        const { x, y } = project(pin.point);
        return (
          <g key={pin.id} transform={`translate(${x.toFixed(1)},${y.toFixed(1)})`} onClick={() => onSelect?.(pin.id)} style={{ cursor: onSelect ? 'pointer' : undefined }} data-pin={pin.id}>
            <title>{pin.label}</title>
            <circle r={pin.kind === 'restaurant' ? 10 : 8} fill={colors[pin.kind]} stroke="#fff" strokeWidth={2.5} />
            <text y={-14} textAnchor="middle" fontSize={11.5} fontWeight={600} fill="currentColor" className="text-ink">
              {pin.label}
            </text>
          </g>
        );
      })}
      <g transform={`translate(${PAD},${H - 18})`} className="text-muted">
        <line x1={0} x2={barPx} y1={0} y2={0} stroke="currentColor" strokeWidth={2} />
        <line x1={0} x2={0} y1={-5} y2={5} stroke="currentColor" strokeWidth={2} />
        <line x1={barPx} x2={barPx} y1={-5} y2={5} stroke="currentColor" strokeWidth={2} />
        <text x={barPx + 8} y={4} fontSize={11} fill="currentColor">
          {formatDistance(nice)}
        </text>
      </g>
    </svg>
  );
}
