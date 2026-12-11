import { googleMapsKey } from '@/config/env';

/** The parts of the Maps JavaScript API the admin app uses. */
export interface LatLngLiteral {
  lat: number;
  lng: number;
}

export interface GoogleMarker {
  setPosition: (p: LatLngLiteral) => void;
  setMap: (map: unknown) => void;
  setTitle: (title: string) => void;
  addListener: (event: string, cb: () => void) => void;
  getPosition: () => { lat: () => number; lng: () => number };
}

export interface GoogleMap {
  addListener: (event: string, cb: (e: { latLng: { lat: () => number; lng: () => number } }) => void) => void;
  panTo: (p: object) => void;
  fitBounds: (b: unknown, padding?: number) => void;
  setZoom: (zoom: number) => void;
}

export interface GoogleMaps {
  Map: new (el: HTMLElement, options: object) => GoogleMap;
  Marker: new (options: object) => GoogleMarker;
  Circle: new (options: object) => { setCenter: (p: object) => void; setRadius: (r: number) => void; getBounds: () => unknown };
  Polyline: new (options: object) => { setMap: (map: unknown) => void; setPath: (path: LatLngLiteral[]) => void };
  LatLngBounds: new () => { extend: (p: LatLngLiteral) => void; isEmpty: () => boolean };
  SymbolPath: { CIRCLE: number; FORWARD_CLOSED_ARROW: number };
}

let mapsLoading: Promise<GoogleMaps | null> | null = null;

/** Loads the Maps JavaScript API once (needs VITE_GOOGLE_MAPS_API_KEY); null without a key or when it fails. */
export function loadGoogleMaps(): Promise<GoogleMaps | null> {
  if (!googleMapsKey) return Promise.resolve(null);
  const w = window as unknown as { google?: { maps?: GoogleMaps }; __dineqrMaps?: () => void };
  if (w.google?.maps) return Promise.resolve(w.google.maps);
  mapsLoading ??= new Promise((resolve) => {
    w.__dineqrMaps = () => resolve(w.google?.maps ?? null);
    const script = document.createElement('script');
    script.src = `https://maps.googleapis.com/maps/api/js?key=${encodeURIComponent(googleMapsKey)}&callback=__dineqrMaps&v=weekly`;
    script.async = true;
    script.onerror = () => {
      mapsLoading = null;
      resolve(null);
    };
    document.head.append(script);
  });
  return mapsLoading;
}
