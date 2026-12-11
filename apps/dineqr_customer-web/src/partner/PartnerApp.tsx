import {
  Bike,
  CheckCircle2,
  Clock,
  History,
  LogOut,
  MapPin,
  MessageCircle,
  Navigation,
  Phone,
  RefreshCw,
  Send,
  ShoppingBag,
  Store as StoreIcon,
  TriangleAlert,
} from 'lucide-react';
import { useEffect, useMemo, useState } from 'react';
import { DeliveryMap, type MapPin as Pin } from '../components/DeliveryMap';
import { iconSize } from '../components/sizes';
import { Button, Card, EmptyState, QrLoader } from '../components/ui';
import {
  DeliveryStatuses,
  formatDistance,
  isEstimate,
  isMotorised,
  isReady,
  isValidPoint,
  targetOf,
  vehicleLabels,
  type DeliveryPlace,
  type LatLng,
  type PartnerDelivery,
  type VehicleType,
} from '../core/delivery';
import { Currency } from '../core/money';
import { AppFormat } from '../core/time';
import { useApp } from '../state/app';
import { useStore } from '../state/store';
import { PartnerClient, type CodeSent } from './partnerClient';
import { PartnerStore, partnerErrorText } from './partnerStore';
import type { GpsSnapshot } from './webGps';

/** Tests hand in a store with a fake server. */
export const partnerTesting: { create: ((config: PartnerClient['config']) => PartnerStore) | null } = { create: null };

/**
 * The delivery partner's pages (`/partner`): sign in with an SMS code, go
 * online, take offers, and work a delivery through to the handover code.
 *
 * Browsers read the GPS only while this page is open and the screen is on;
 * the DineQR Delivery Android app keeps tracking in the background.
 */
export function PartnerApp() {
  const { api } = useApp();
  const store = useMemo(() => partnerTesting.create?.(api.config) ?? new PartnerStore(new PartnerClient(api.config)), [api.config]);
  useStore(store);

  useEffect(() => {
    document.title = 'DineQR Delivery';
    void store.start();
    return () => store.dispose();
  }, [store]);

  if (store.phase === 'starting') {
    return (
      <main className="partner-page" style={{ placeItems: 'center' }}>
        <QrLoader label="Signing in" />
      </main>
    );
  }
  if (store.phase === 'unreachable') {
    return (
      <main className="partner-page">
        <EmptyState
          icon={<TriangleAlert size={iconSize.xl} />}
          title="Cannot reach the server"
          message="Check your connection and try again."
          action={
            <Button icon={<RefreshCw size={iconSize.md} />} onClick={() => void store.start()}>
              Try again
            </Button>
          }
        />
      </main>
    );
  }
  if (store.phase === 'signedOut') return <SignIn store={store} />;
  return <Dashboard store={store} />;
}

// ------------------------------------------------------------------ sign in

function SignIn({ store }: { store: PartnerStore }) {
  const [step, setStep] = useState<'phone' | 'code' | 'register'>('phone');
  const [phone, setPhone] = useState('');
  const [code, setCode] = useState('');
  const [sent, setSent] = useState<CodeSent | null>(null);
  const [token, setToken] = useState('');
  const [name, setName] = useState('');
  const [vehicle, setVehicle] = useState<VehicleType>('motorbike');
  const [number, setNumber] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(store.notice);
  const [wait, setWait] = useState(0);

  useEffect(() => {
    if (wait <= 0) return;
    const timer = setTimeout(() => setWait((w) => w - 1), 1000);
    return () => clearTimeout(timer);
  }, [wait]);

  const run = async (work: () => Promise<void>) => {
    setBusy(true);
    setError(null);
    store.clearNotice();
    try {
      await work();
    } catch (e) {
      setError(partnerErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  const sendCode = () =>
    run(async () => {
      const result = await store.requestCode(phone);
      setSent(result);
      setWait(result.resendAfter);
      setCode('');
      setStep('code');
    });

  const verify = () =>
    run(async () => {
      const registration = await store.verifyCode(phone, code);
      if (registration) {
        setToken(registration);
        setStep('register');
      }
    });

  const register = () =>
    run(async () => {
      if (name.trim().length < 2) throw new Error('Enter your name.');
      await store.register(token, name, vehicle, number);
    }).catch(() => undefined);

  return (
    <main className="partner-page">
      <div className="partner-head">
        <span className="avatar" aria-hidden>
          <Bike size={iconSize.lg} />
        </span>
        <div className="col">
          <h1 className="t-screen-title">DineQR Delivery</h1>
          <span className="t-caption">For the restaurant's delivery partners</span>
        </div>
      </div>
      <Card className="stack-md">
        {step === 'phone' && (
          <form
            className="stack-md"
            onSubmit={(e) => {
              e.preventDefault();
              void sendCode();
            }}
          >
            <label className="field">
              <span className="field__label">Mobile number</span>
              <input
                className="input"
                type="tel"
                inputMode="tel"
                autoComplete="tel"
                value={phone}
                maxLength={16}
                onChange={(e) => setPhone(e.target.value)}
                data-testid="partner-phone"
              />
            </label>
            <Button type="submit" block loading={busy} disabled={phone.replace(/\D/g, '').length < 10}>
              Send code
            </Button>
          </form>
        )}
        {step === 'code' && (
          <form
            className="stack-md"
            onSubmit={(e) => {
              e.preventDefault();
              void verify();
            }}
          >
            <p className="t-secondary">Enter the code we sent to {sent?.maskedPhone || phone}.</p>
            <input
              className="input code-input"
              inputMode="numeric"
              autoComplete="one-time-code"
              aria-label="Code"
              value={code}
              maxLength={sent?.codeLength ?? 6}
              onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))}
              data-testid="partner-code"
            />
            <Button type="submit" block loading={busy} disabled={code.length < (sent?.codeLength ?? 6)}>
              Verify
            </Button>
            <div className="row" style={{ flexWrap: 'wrap' }}>
              <Button variant="ghost" compact onClick={() => setStep('phone')}>
                Change number
              </Button>
              <Button variant="ghost" compact disabled={wait > 0 || busy} onClick={() => void sendCode()}>
                {wait > 0 ? `Resend in ${wait} s` : 'Resend code'}
              </Button>
            </div>
          </form>
        )}
        {step === 'register' && (
          <form
            className="stack-md"
            onSubmit={(e) => {
              e.preventDefault();
              void register();
            }}
          >
            <p className="t-secondary">New here? Tell the restaurant who you are. They verify you before offers come in.</p>
            <label className="field">
              <span className="field__label">Your name</span>
              <input className="input" autoComplete="name" value={name} maxLength={80} onChange={(e) => setName(e.target.value)} data-testid="partner-name" />
            </label>
            <div className="field">
              <span className="field__label">Vehicle</span>
              <div className="segmented" role="group" aria-label="Vehicle" style={{ flexWrap: 'wrap' }}>
                {(Object.keys(vehicleLabels) as VehicleType[]).map((v) => (
                  <button key={v} type="button" aria-pressed={vehicle === v} onClick={() => setVehicle(v)}>
                    {vehicleLabels[v]}
                  </button>
                ))}
              </div>
            </div>
            {isMotorised(vehicle) && (
              <label className="field">
                <span className="field__label">Registration number</span>
                <input className="input" value={number} maxLength={20} onChange={(e) => setNumber(e.target.value.toUpperCase())} />
              </label>
            )}
            <Button type="submit" block loading={busy}>
              Create my account
            </Button>
          </form>
        )}
        {error && (
          <p className="field__error" role="alert">
            {error}
          </p>
        )}
      </Card>
      <p className="t-caption">
        On Android, the DineQR Delivery app keeps sharing your location with the screen off. This page shares it only while it is open.
      </p>
    </main>
  );
}

// ------------------------------------------------------------------ dashboard

function Dashboard({ store }: { store: PartnerStore }) {
  const [tab, setTab] = useState<'today' | 'history'>('today');
  const [openId, setOpenId] = useState<string | null>(null);
  // Kept here: once delivered, the order leaves the active list.
  const [delivered, setDelivered] = useState<PartnerDelivery | null>(null);
  const open = store.active.find((d) => d.orderId === openId) ?? null;

  if (delivered) {
    return (
      <Delivered
        delivery={delivered}
        onBack={() => {
          setDelivered(null);
          setOpenId(null);
        }}
      />
    );
  }
  if (open) return <DeliveryView store={store} delivery={open} onBack={() => setOpenId(null)} onDelivered={setDelivered} />;

  return (
    <main className="partner-page">
      <div className="partner-head">
        <span className="avatar" aria-hidden>
          {store.partner?.name.trim()[0]?.toUpperCase() ?? '?'}
        </span>
        <div className="col grow">
          <span className="t-card-title">{store.partner?.name}</span>
          <span className="t-caption">
            {store.partner ? vehicleLabels[store.partner.vehicleType] : ''}
            {store.partner?.vehicleNumber ? ` · ${store.partner.vehicleNumber}` : ''}
            {store.partner?.rating != null ? ` · ★ ${store.partner.rating.toFixed(1)}` : ''}
          </span>
        </div>
        <button type="button" className="icon-btn" aria-label="Sign out" title="Sign out" onClick={() => void store.signOut()}>
          <LogOut size={iconSize.md} />
        </button>
      </div>
      <div className="segmented" role="tablist" aria-label="Pages">
        <button type="button" role="tab" aria-pressed={tab === 'today'} aria-selected={tab === 'today'} onClick={() => setTab('today')}>
          Today
        </button>
        <button type="button" role="tab" aria-pressed={tab === 'history'} aria-selected={tab === 'history'} onClick={() => setTab('history')}>
          History
        </button>
      </div>
      {tab === 'today' ? <Today store={store} onOpen={setOpenId} /> : <HistoryList store={store} />}
    </main>
  );
}

function Today({ store, onOpen }: { store: PartnerStore; onOpen: (id: string) => void }) {
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const verified = store.partner?.verified !== false;

  const toggle = async () => {
    setBusy(true);
    setProblem(await store.setOnline(!store.online));
    setBusy(false);
  };

  return (
    <>
      <Card className={`online-toggle ${store.online ? 'online-toggle--on' : ''}`}>
        <span className="online-toggle__dot" aria-hidden />
        <div className="col grow">
          <span className="t-card-title">{store.online ? 'You are online' : 'You are offline'}</span>
          <span className="t-caption">{store.online ? 'New delivery offers come here.' : 'Go online to receive delivery offers.'}</span>
        </div>
        <button
          type="button"
          className="switch"
          role="switch"
          aria-checked={store.online}
          aria-label="Online"
          disabled={busy || !verified}
          onClick={() => void toggle()}
          data-testid="online-switch"
        />
      </Card>
      {!verified && <Notice tone="info">The restaurant has not verified your account yet. You can go online once they do.</Notice>}
      {problem && <Notice tone="danger">{problem}</Notice>}
      <GpsBanner gps={store.gps} wanted={store.online || store.active.length > 0} onRetry={() => store.tracker.start()} />

      {store.active.length > 0 && (
        <section className="stack-sm" aria-label="Your deliveries">
          <h2 className="t-section">Your deliveries</h2>
          {store.active.map((d) => (
            <ActiveCard key={d.orderId} delivery={d} onOpen={() => onOpen(d.orderId)} />
          ))}
        </section>
      )}

      {store.offers.length > 0 && (
        <section className="stack-sm" aria-label="Offers">
          <h2 className="t-section">New offers</h2>
          {store.offers.map((d) => (
            <OfferCard key={d.orderId} store={store} offer={d} onAccepted={() => onOpen(d.orderId)} />
          ))}
        </section>
      )}

      {store.online && store.offers.length === 0 && store.active.length === 0 && (
        <Card className="row">
          <Clock size={iconSize.md} />
          <span className="t-secondary">Waiting for orders. Offers show up here with a short time to accept.</span>
        </Card>
      )}

      {store.summary && (
        <div className="partner-stats" aria-label="Today">
          <div className="partner-stat">
            <strong>{store.summary.deliveredToday}</strong>
            <span className="t-caption">Delivered today</span>
          </div>
          <div className="partner-stat">
            <strong>{Currency.format(store.summary.earnedToday)}</strong>
            <span className="t-caption">Earned today</span>
          </div>
          <div className="partner-stat">
            <strong>{Currency.format(store.summary.cashToday)}</strong>
            <span className="t-caption">Cash collected</span>
          </div>
        </div>
      )}
    </>
  );
}

function Notice({ tone, children }: { tone: 'info' | 'danger' | 'success'; children: React.ReactNode }) {
  return (
    <div className={`notice notice--${tone}`} role={tone === 'danger' ? 'alert' : undefined}>
      {children}
    </div>
  );
}

function GpsBanner({ gps, wanted, onRetry }: { gps: GpsSnapshot; wanted: boolean; onRetry: () => void }) {
  if (!wanted) return null;
  if (gps.state === 'denied') {
    return (
      <div className="notice notice--danger" role="alert" data-testid="gps-banner">
        Location is blocked for this site. Allow it in the browser's site settings; customers cannot see you on the map until you do.
        <Button variant="ghost" compact onClick={onRetry}>
          Try again
        </Button>
      </div>
    );
  }
  if (gps.state === 'unavailable') {
    return (
      <div className="notice notice--danger" role="alert" data-testid="gps-banner">
        No GPS fix yet. Check that location is on and you are not indoors.
      </div>
    );
  }
  const text =
    gps.state === 'starting' || !gps.lastFix
      ? 'Finding your location…'
      : gps.offline
        ? `No connection: ${gps.pending} position${gps.pending === 1 ? '' : 's'} waiting to send.`
        : `Sharing your location (±${Math.round(gps.lastFix.accuracy)} m). Keep this page open while you deliver.`;
  return (
    <div className={`notice ${gps.offline ? 'notice--danger' : 'notice--info'}`} data-testid="gps-banner">
      {text}
    </div>
  );
}

function OfferCard({ store, offer, onAccepted }: { store: PartnerStore; offer: PartnerDelivery; onAccepted: () => void }) {
  const [busy, setBusy] = useState<'accept' | 'reject' | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const left = useCountdown(offer.expiresAt);
  const expired = offer.expiresAt != null && left <= 0;

  const act = async (kind: 'accept' | 'reject') => {
    setBusy(kind);
    const result = kind === 'accept' ? await store.accept(offer.orderId) : await store.reject(offer.orderId);
    setBusy(null);
    setProblem(result);
    if (!result && kind === 'accept') onAccepted();
  };

  return (
    <Card className="stack-sm" data-testid={`offer-${offer.orderId}`}>
      <div className="row">
        <span className="t-card-title grow">{AppFormat.orderNumber(offer.orderId)}</span>
        {offer.expiresAt && <span className={`pill ${left <= 10 ? 'pill--danger' : 'pill--warning'}`}>{expired ? 'Expired' : `${left} s`}</span>}
      </div>
      <Place icon={<StoreIcon size={iconSize.sm} />} place={offer.pickup} extra={offer.pickupDistanceMeters != null ? `${formatDistance(offer.pickupDistanceMeters)} from you` : undefined} />
      <Place icon={<MapPin size={iconSize.sm} />} place={offer.drop} extra={`${formatDistance(offer.distanceMeters)} trip · about ${offer.estimatedMinutes} min`} />
      <div className="row t-secondary">
        <span className="grow">{AppFormat.itemCount(offer.itemCount)}</span>
        {offer.amountDue > 0 && <span>Collect {Currency.format(offer.amountDue)}</span>}
        {offer.earning > 0 && <strong>Earn {Currency.format(offer.earning)}</strong>}
      </div>
      <div className="row">
        <Button variant="secondary" className="grow" disabled={busy != null || expired} loading={busy === 'reject'} onClick={() => void act('reject')}>
          Reject
        </Button>
        <Button className="grow" disabled={busy != null || expired} loading={busy === 'accept'} onClick={() => void act('accept')}>
          Accept
        </Button>
      </div>
      {problem && (
        <p className="field__error" role="alert">
          {problem}
        </p>
      )}
    </Card>
  );
}

function useCountdown(until: Date | null): number {
  const seconds = () => (until ? Math.max(0, Math.ceil((until.getTime() - Date.now()) / 1000)) : 0);
  const [left, setLeft] = useState(seconds);
  useEffect(() => {
    if (!until) return;
    setLeft(seconds());
    const timer = setInterval(() => setLeft(seconds()), 1000);
    return () => clearInterval(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [until?.getTime()]);
  return left;
}

function Place({ icon, place, extra }: { icon: React.ReactNode; place: DeliveryPlace; extra?: string }) {
  return (
    <div className="row-top">
      <span aria-hidden style={{ marginTop: 2 }}>
        {icon}
      </span>
      <div className="col grow">
        <span className="t-label">{place.name || place.address}</span>
        {place.name && place.address && <span className="t-caption">{place.address}</span>}
        {place.landmark && <span className="t-caption">Near {place.landmark}</span>}
        {extra && <span className="t-caption">{extra}</span>}
      </div>
    </div>
  );
}

function statusPill(d: PartnerDelivery) {
  const waiting = d.status === 'arrivedAtRestaurant' && !isReady(d);
  return (
    <span className={`pill ${d.status === 'arrivedAtCustomer' ? 'pill--success' : waiting ? 'pill--warning' : ''}`}>
      {waiting ? 'Waiting for the kitchen' : DeliveryStatuses.label(d.status)}
    </span>
  );
}

function ActiveCard({ delivery, onOpen }: { delivery: PartnerDelivery; onOpen: () => void }) {
  const target = targetOf(delivery);
  return (
    <Card className="stack-sm" role="button" tabIndex={0} onClick={onOpen} onKeyDown={(e) => e.key === 'Enter' && onOpen()} data-testid={`active-${delivery.orderId}`}>
      <div className="row">
        <span className="t-card-title grow">{AppFormat.orderNumber(delivery.orderId)}</span>
        {statusPill(delivery)}
      </div>
      <Place
        icon={DeliveryStatuses.isPickedUp(delivery.status) ? <MapPin size={iconSize.sm} /> : <StoreIcon size={iconSize.sm} />}
        place={target}
      />
      {delivery.amountDue > 0 && <span className="t-secondary">Collect {Currency.format(delivery.amountDue)} at the door</span>}
    </Card>
  );
}

// ------------------------------------------------------------------ one delivery

const navigationLink = (p: LatLng) => `https://www.google.com/maps/dir/?api=1&destination=${p.latitude},${p.longitude}&travelmode=driving`;

function Delivered({ delivery, onBack }: { delivery: PartnerDelivery; onBack: () => void }) {
  return (
    <main className="partner-page">
      <EmptyState
        icon={<CheckCircle2 size={iconSize.xl} />}
        title="Delivered"
        message={
          delivery.amountDue > 0
            ? `You collected ${Currency.format(delivery.amountDue)}. Hand it over at the restaurant.`
            : 'Thanks! The customer can now rate this delivery.'
        }
        action={<Button onClick={onBack}>Back to today</Button>}
      />
    </main>
  );
}

function DeliveryView({
  store,
  delivery,
  onBack,
  onDelivered,
}: {
  store: PartnerStore;
  delivery: PartnerDelivery;
  onBack: () => void;
  onDelivered: (d: PartnerDelivery) => void;
}) {
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const [chat, setChat] = useState(false);
  const [handover, setHandover] = useState(false);
  const target = targetOf(delivery);
  const pickedUp = DeliveryStatuses.isPickedUp(delivery.status);
  const phone = (pickedUp ? delivery.customerPhone : delivery.pickup.phone)?.replace(/[^\d+]/g, '');
  const me = store.gps.lastFix;

  const step = async (run: () => Promise<string | null>) => {
    setBusy(true);
    setProblem(await run());
    setBusy(false);
  };

  const next: { label: string; icon: React.ReactNode; run: (() => void) | null } =
    delivery.status === 'assigned'
      ? { label: 'Arrived at restaurant', icon: <StoreIcon size={iconSize.md} />, run: () => void step(() => store.arrivedAtRestaurant(delivery.orderId)) }
      : delivery.status === 'arrivedAtRestaurant' && !isReady(delivery)
        ? { label: 'Waiting for the kitchen…', icon: <Clock size={iconSize.md} />, run: null }
        : delivery.status === 'arrivedAtRestaurant'
          ? { label: 'Picked up the order', icon: <ShoppingBag size={iconSize.md} />, run: () => void step(() => store.pickUp(delivery.orderId)) }
          : delivery.status === 'pickedUp' || delivery.status === 'onTheWay' || delivery.status === 'arrivingSoon'
            ? { label: 'Arrived at customer', icon: <MapPin size={iconSize.md} />, run: () => void step(() => store.arrivedAtCustomer(delivery.orderId)) }
            : delivery.status === 'arrivedAtCustomer'
              ? { label: 'Complete delivery', icon: <CheckCircle2 size={iconSize.md} />, run: () => setHandover(true) }
              : { label: DeliveryStatuses.label(delivery.status), icon: null, run: null };

  const all: Pin[] = [
    { id: 'pickup', point: delivery.pickup, kind: 'restaurant', label: delivery.pickup.name || 'Restaurant' },
    { id: 'drop', point: delivery.drop, kind: 'destination', label: delivery.drop.name || 'Customer' },
    ...(me ? [{ id: 'me', point: me, kind: 'partner' as const, label: 'You', heading: me.heading }] : []),
  ];
  const pins = all.filter((p) => isValidPoint(p.point));
  const route = delivery.route && !isEstimate(delivery.route) ? delivery.route.points : [];
  const straight: [LatLng, LatLng] | null = route.length === 0 && isValidPoint(target) ? [me ?? delivery.pickup, target] : null;

  return (
    <main className="partner-page">
      <div className="partner-head">
        <Button variant="ghost" compact onClick={onBack}>
          Back
        </Button>
        <span className="t-card-title grow">{AppFormat.orderNumber(delivery.orderId)}</span>
        {statusPill(delivery)}
      </div>
      <GpsBanner gps={store.gps} wanted onRetry={() => store.tracker.start()} />
      <DeliveryMap pins={pins} route={route} straightLine={straight} height={260} label="Map of this delivery" />

      <Card className="stack-sm">
        <span className="t-overline">{pickedUp ? 'Deliver to' : 'Pick up from'}</span>
        <Place icon={pickedUp ? <MapPin size={iconSize.sm} /> : <StoreIcon size={iconSize.sm} />} place={target} />
        {delivery.route && (
          <span className="t-caption">
            {formatDistance(delivery.route.distanceMeters)} · about {Math.max(1, Math.round(delivery.route.etaSeconds / 60))} min
            {isEstimate(delivery.route) ? ' (straight-line estimate)' : ''}
          </span>
        )}
        <div className="row" style={{ flexWrap: 'wrap' }}>
          {isValidPoint(target) && (
            <a className="btn btn--secondary btn--compact" href={navigationLink(target)} target="_blank" rel="noreferrer">
              <Navigation size={iconSize.md} /> <span className="btn__label">Navigate</span>
            </a>
          )}
          {phone && (
            <a className="btn btn--secondary btn--compact" href={`tel:${phone}`} aria-label={pickedUp ? 'Call the customer' : 'Call the restaurant'}>
              <Phone size={iconSize.md} /> <span className="btn__label">Call</span>
            </a>
          )}
          <Button variant="secondary" compact icon={<MessageCircle size={iconSize.md} />} onClick={() => setChat((c) => !c)}>
            Chat
          </Button>
        </div>
      </Card>

      {delivery.amountDue > 0 ? (
        <Notice tone="info">Cash on delivery: collect {Currency.format(delivery.amountDue)} (cash or UPI) before you hand over the order.</Notice>
      ) : (
        <Notice tone="success">Already paid. Collect nothing.</Notice>
      )}
      {delivery.instructions && <Notice tone="info">Customer's note: {delivery.instructions}</Notice>}

      {chat && <PartnerChat store={store} orderId={delivery.orderId} />}

      <Card className="stack-sm">
        <span className="t-overline">{AppFormat.itemCount(delivery.itemCount)}</span>
        {delivery.items.map((item, i) => (
          <span key={i} className="t-secondary">
            {item}
          </span>
        ))}
      </Card>

      {handover ? (
        <Handover store={store} delivery={delivery} onCancel={() => setHandover(false)} onDone={onDelivered} />
      ) : (
        <Button block loading={busy} disabled={!next.run} icon={next.icon} success={delivery.status === 'arrivedAtCustomer'} onClick={() => next.run?.()} data-testid="next-step">
          {next.label}
        </Button>
      )}
      {problem && (
        <p className="field__error" role="alert">
          {problem}
        </p>
      )}
    </main>
  );
}

function Handover({
  store,
  delivery,
  onCancel,
  onDone,
}: {
  store: PartnerStore;
  delivery: PartnerDelivery;
  onCancel: () => void;
  onDone: (d: PartnerDelivery) => void;
}) {
  const [code, setCode] = useState('');
  const [method, setMethod] = useState<'cash' | 'upi'>('cash');
  const [collected, setCollected] = useState(false);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const due = delivery.amountDue > 0;

  const submit = async () => {
    if (!/^\d{4}$/.test(code)) return setProblem('Ask the customer for the 4-digit code.');
    if (due && !collected) return setProblem(`Confirm you collected ${Currency.format(delivery.amountDue)}.`);
    setBusy(true);
    setProblem(null);
    const result = await store.complete(delivery.orderId, code, due ? method : undefined, due ? delivery.amountDue : undefined);
    setBusy(false);
    if ('done' in result) onDone(result.done);
    else setProblem(result.problem);
  };

  return (
    <Card className="stack-md" aria-label="Hand over">
      <label className="field">
        <span className="field__label">The customer's 4-digit code</span>
        <input
          className="input code-input"
          inputMode="numeric"
          autoComplete="off"
          maxLength={4}
          value={code}
          onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))}
          data-testid="handover-code-input"
        />
      </label>
      {due && (
        <>
          <div className="segmented" role="group" aria-label="Paid with">
            <button type="button" aria-pressed={method === 'cash'} onClick={() => setMethod('cash')}>
              Cash
            </button>
            <button type="button" aria-pressed={method === 'upi'} onClick={() => setMethod('upi')}>
              UPI
            </button>
          </div>
          <label className="row">
            <input type="checkbox" checked={collected} onChange={(e) => setCollected(e.target.checked)} data-testid="collected" />
            <span>
              I collected {Currency.format(delivery.amountDue)} {method === 'cash' ? 'in cash' : 'by UPI'}
            </span>
          </label>
        </>
      )}
      <div className="row">
        <Button variant="secondary" className="grow" disabled={busy} onClick={onCancel}>
          Cancel
        </Button>
        <Button className="grow" success loading={busy} onClick={() => void submit()} data-testid="complete">
          Delivered
        </Button>
      </div>
      {problem && (
        <p className="field__error" role="alert">
          {problem}
        </p>
      )}
    </Card>
  );
}

function PartnerChat({ store, orderId }: { store: PartnerStore; orderId: string }) {
  const [text, setText] = useState('');
  const [sending, setSending] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const messages = store.messages.get(orderId) ?? [];

  useEffect(() => {
    void store.loadMessages(orderId);
  }, [store, orderId]);

  const send = async () => {
    const body = text.trim();
    if (!body || sending) return;
    setSending(true);
    const result = await store.sendMessage(orderId, body);
    setSending(false);
    setProblem(result);
    if (!result) setText('');
  };

  return (
    <Card className="stack-sm" aria-label="Chat with the customer">
      <div className="chat">
        {messages.length === 0 && <span className="t-caption">No messages yet.</span>}
        {messages.map((m) => (
          <div key={m.id} className={`chat__msg ${m.sender === 'partner' ? 'chat__msg--mine' : ''}`}>
            {m.sender !== 'partner' && <span className="t-caption">{m.senderName} · </span>}
            {m.body}
          </div>
        ))}
      </div>
      <div className="row">
        <input
          className="input grow"
          value={text}
          maxLength={500}
          placeholder="Message"
          aria-label="Message"
          onChange={(e) => setText(e.target.value)}
          onKeyDown={(e) => e.key === 'Enter' && void send()}
        />
        <Button compact loading={sending} icon={<Send size={iconSize.md} />} onClick={() => void send()} aria-label="Send message" />
      </div>
      {problem && (
        <p className="field__error" role="alert">
          {problem}
        </p>
      )}
    </Card>
  );
}

// ------------------------------------------------------------------ history

function HistoryList({ store }: { store: PartnerStore }) {
  const [days, setDays] = useState(7);
  const [items, setItems] = useState<PartnerDelivery[] | null>(null);
  const [problem, setProblem] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    setItems(null);
    setProblem(null);
    store.history(new Date(Date.now() - days * 86_400_000)).then(
      (list) => live && setItems(list),
      (e) => live && setProblem(partnerErrorText(e)),
    );
    return () => {
      live = false;
    };
  }, [store, days]);

  return (
    <section className="stack-sm" aria-label="History">
      <div className="segmented" role="group" aria-label="Period">
        {[1, 7, 30].map((d) => (
          <button key={d} type="button" aria-pressed={days === d} onClick={() => setDays(d)}>
            {d === 1 ? 'Today' : `${d} days`}
          </button>
        ))}
      </div>
      {problem && <Notice tone="danger">{problem}</Notice>}
      {!items && !problem && <QrLoader label="Loading" />}
      {items?.length === 0 && <EmptyState icon={<History size={iconSize.xl} />} title="No deliveries yet" message="Deliveries you complete show up here." />}
      {items?.map((d) => (
        <Card key={d.orderId} className="row">
          <div className="col grow">
            <span className="t-card-title">{AppFormat.orderNumber(d.orderId)}</span>
            <span className="t-caption">
              {AppFormat.dateTime(d.deliveredAt ?? d.placedAt)} · {DeliveryStatuses.label(d.status)}
            </span>
          </div>
          <div className="col" style={{ alignItems: 'flex-end' }}>
            {d.earning > 0 && <strong>{Currency.format(d.earning)}</strong>}
            {d.amountDue > 0 && <span className="t-caption">Cash {Currency.format(d.amountDue)}</span>}
          </div>
        </Card>
      ))}
    </section>
  );
}
