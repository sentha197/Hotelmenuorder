import { Crosshair, MapPin } from 'lucide-react';
import { useId, useState } from 'react';
import { addressProblem, distanceBetween, formatDistance, isValidPoint, type DeliveryAddress, type LatLng, type PublicDelivery } from '../core/delivery';
import type { LocationProvider } from '../services/locationService';
import { DeliveryMap } from './DeliveryMap';
import { iconSize } from './sizes';
import { Button, Card } from './ui';

const STORAGE_KEY = 'delivery.lastAddress';

export const emptyAddress = (): DeliveryAddress => ({
  name: '',
  phone: '',
  address: '',
  landmark: '',
  latitude: Number.NaN,
  longitude: Number.NaN,
});

/** The address used last time on this device (the guest's own, kept locally). */
export function restoreAddress(): DeliveryAddress {
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return emptyAddress();
    const saved = JSON.parse(raw) as Partial<DeliveryAddress>;
    return {
      ...emptyAddress(),
      ...saved,
      latitude: typeof saved.latitude === 'number' ? saved.latitude : Number.NaN,
      longitude: typeof saved.longitude === 'number' ? saved.longitude : Number.NaN,
    };
  } catch {
    return emptyAddress();
  }
}

export function rememberAddress(address: DeliveryAddress): void {
  try {
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(address));
  } catch {
    // Storage blocked: it is asked again next time.
  }
}

const locationFailure: Record<string, string> = {
  permissionDenied: 'Location is blocked for this site. Allow it in the browser settings, or tap the map where you are.',
  serviceDisabled: 'Turn on location (GPS) on your phone, or tap the map where you are.',
  unavailable: 'Your location could not be found. Tap the map where you are.',
};

/**
 * Where the order goes: who to call, the written address, and a pin. The
 * pin comes from the phone's location or a tap on the map, and is checked
 * against the restaurant's delivery distance. The server checks it again.
 */
export function DeliveryAddressForm({
  value,
  onChange,
  area,
  locationProvider,
  showErrors,
}: {
  value: DeliveryAddress;
  onChange: (value: DeliveryAddress) => void;
  area: PublicDelivery;
  locationProvider: LocationProvider;
  showErrors: boolean;
}) {
  const phoneLabel = useId();
  const phoneHint = useId();
  const [locating, setLocating] = useState(false);
  const [locateError, setLocateError] = useState<string | null>(null);
  const set = (patch: Partial<DeliveryAddress>) => onChange({ ...value, ...patch });
  const pinned = isValidPoint(value);
  const problem = addressProblem(value, area);
  const away = pinned && area.pickup ? distanceBetween(area.pickup, value) : null;
  const outside = away != null && area.maxDistance > 0 && away > area.maxDistance;

  const locate = async () => {
    setLocating(true);
    setLocateError(null);
    try {
      const reading = await locationProvider.current();
      if ('position' in reading && reading.position) {
        set({ latitude: reading.position.latitude, longitude: reading.position.longitude });
      } else {
        setLocateError(locationFailure['failure' in reading ? reading.failure : 'unavailable'] ?? locationFailure.unavailable!);
      }
    } finally {
      setLocating(false);
    }
  };

  const pick = (point: LatLng) => set({ latitude: point.latitude, longitude: point.longitude });

  const pins = [
    ...(area.pickup ? [{ id: 'restaurant', point: area.pickup, kind: 'restaurant' as const, label: 'Restaurant' }] : []),
    ...(pinned ? [{ id: 'home', point: { latitude: value.latitude, longitude: value.longitude }, kind: 'destination' as const, label: 'You' }] : []),
  ];

  return (
    <Card className="stack-md" data-testid="delivery-address">
      <div className="row">
        <MapPin size={iconSize.lg} color="var(--accent-text)" />
        <span className="t-card-title">Deliver to</span>
      </div>
      <label className="field">
        <span className="field__label">Your name</span>
        <input className="input" value={value.name} autoComplete="name" onChange={(e) => set({ name: e.target.value })} maxLength={80} />
      </label>
      <label className="field">
        <span className="field__label" id={phoneLabel}>
          Phone number
        </span>
        <input
          className="input"
          value={value.phone}
          inputMode="tel"
          aria-labelledby={phoneLabel}
          aria-describedby={phoneHint}
          autoComplete="tel"
          onChange={(e) => set({ phone: e.target.value })}
          maxLength={16}
        />
        <span className="field__hint" id={phoneHint}>
          The delivery partner calls this number if they cannot find you.
        </span>
      </label>
      <label className="field">
        <span className="field__label">Address</span>
        <textarea
          className="input"
          rows={2}
          value={value.address}
          autoComplete="street-address"
          placeholder="House / flat, street, area"
          onChange={(e) => set({ address: e.target.value })}
          maxLength={300}
        />
      </label>
      <label className="field">
        <span className="field__label">Landmark (optional)</span>
        <input className="input" value={value.landmark} onChange={(e) => set({ landmark: e.target.value })} maxLength={120} />
      </label>
      <div className="daddr__pin">
        <span className="daddr__pin-text t-caption">
          {pinned
            ? away != null
              ? `Pinned · ${formatDistance(away)} from the restaurant`
              : 'Location pinned'
            : 'Pin where the order should go: your current location, or tap the map.'}
        </span>
        <Button variant="ghost" compact loading={locating} icon={<Crosshair size={iconSize.md} />} onClick={() => void locate()}>
          Use my location
        </Button>
      </div>
      {locateError && (
        <p className="notice notice--danger" role="alert">
          {locateError}
        </p>
      )}
      <DeliveryMap
        pins={pins}
        onPick={pick}
        height={220}
        label={pinned ? 'Map with your pinned delivery location' : 'Map: tap to pin your delivery location'}
      />
      {outside && (
        <p className="notice notice--danger" role="alert">
          This location is {formatDistance(away!)} away. The restaurant delivers up to {formatDistance(area.maxDistance)}.
        </p>
      )}
      {showErrors && problem && !outside && (
        <p className="field__error" role="alert">
          {problem}
        </p>
      )}
    </Card>
  );
}
