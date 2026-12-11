import { CircleAlert, MapPin, MessageCircle, Phone, RefreshCw, Send, ShieldCheck, Star, Store } from 'lucide-react';
import { useCallback, useEffect, useRef, useState } from 'react';
import { DeliveryMap, type MapPin as Pin } from '../components/DeliveryMap';
import { iconSize } from '../components/sizes';
import { AppBar, Button, Card, EmptyState, FadeIn, QrLoader } from '../components/ui';
import {
  DeliveryStatuses,
  formatDistance,
  formatEta,
  headline,
  initials,
  isEstimate,
  isStale,
  liveLocationFromJson,
  messageFromJson,
  routeFromJson,
  vehicleLabels,
  withLocation,
  type DeliveryMessage,
  type DeliveryTracking,
  type LatLng,
} from '../core/delivery';
import { Currency } from '../core/money';
import type { RestaurantOrder } from '../core/orders';
import { AppFormat } from '../core/time';
import { ApiException } from '../services/api';
import { useApp } from '../state/app';

/** While the live connection is down, the tracking is read this often. */
const POLL_MS = 20_000;

const errorText = (error: unknown) =>
  error instanceof ApiException ? error.message : 'Something went wrong. Please try again.';

/**
 * A delivery order, live: where the delivery partner is, how long until it
 * arrives, the code to give them at the door, chat, and a rating at the
 * end. Positions come from the partner's phone through the server; nothing
 * here is simulated.
 */
export function DeliveryTrackingView({ order }: { order: RestaurantOrder }) {
  const { delivery, deliveryHub, toasts } = useApp();
  const [tracking, setTracking] = useState<DeliveryTracking | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [live, setLive] = useState(false);
  const [messages, setMessages] = useState<DeliveryMessage[]>([]);
  const [chatOpen, setChatOpen] = useState(false);
  const orderId = order.id;
  const loading = useRef(false);

  const load = useCallback(async () => {
    if (loading.current) return;
    loading.current = true;
    try {
      setTracking(await delivery.tracking(orderId));
      setError(null);
    } catch (e) {
      setError(errorText(e));
    } finally {
      loading.current = false;
    }
  }, [delivery, orderId]);

  useEffect(() => {
    void load();
    let alive = true;
    const off = deliveryHub.on((name, data) => {
      if (!alive) return;
      if (name === 'connected') {
        setLive(deliveryHub.isConnected);
        void load();
        return;
      }
      if (data.orderId !== orderId) return;
      if (name === 'location') {
        const location = liveLocationFromJson((data.location as Record<string, unknown> | undefined) ?? null);
        const route = routeFromJson((data.route as Record<string, unknown> | undefined) ?? null);
        if (location) setTracking((t) => (t ? withLocation(t, location, route) : t));
      } else if (name === 'delivery') {
        void load();
        const message = data.message as { title?: string } | undefined;
        if (message?.title) toasts.show(message.title);
      } else if (name === 'message') {
        const json = data.message as Record<string, unknown> | undefined;
        if (json) {
          const m = messageFromJson(json);
          setMessages((list) => (list.some((x) => x.id === m.id) ? list : [...list, m]));
        }
      }
    });
    void deliveryHub.start().then(async () => {
      const ok = await deliveryHub.track(orderId);
      if (alive) setLive(ok && deliveryHub.isConnected);
    });
    const poll = setInterval(() => {
      if (!deliveryHub.isConnected && document.visibilityState === 'visible') void load();
      if (alive) setLive(deliveryHub.isConnected);
    }, POLL_MS);
    return () => {
      alive = false;
      off();
      clearInterval(poll);
      void deliveryHub.untrack(orderId);
    };
  }, [deliveryHub, load, orderId, toasts]);

  if (!tracking) {
    return (
      <div>
        <AppBar title="Track delivery" />
        {error ? (
          <EmptyState
            icon={<CircleAlert size={iconSize.hero} />}
            title="Tracking is not available"
            message={error}
            action={
              <Button icon={<RefreshCw size={iconSize.md} />} onClick={() => void load()}>
                Try again
              </Button>
            }
          />
        ) : (
          <div className="entry entry--center" role="status">
            <QrLoader size={30} label="Loading your delivery" />
          </div>
        )}
      </div>
    );
  }

  return (
    <div>
      <AppBar title="Track delivery" />
      <div className="page page--narrow stack-lg">
        <FadeIn>
          <TrackingMap tracking={tracking} live={live} />
        </FadeIn>
        <FadeIn index={1}>
          <Card className="stack-sm">
            <div className="row" style={{ alignItems: 'flex-start' }}>
              <div className="grow col">
                <h1 className="t-section" data-testid="delivery-headline">
                  {headline(tracking)}
                </h1>
                <span className="t-caption">
                  Order {AppFormat.orderNumber(order.id)} · {tracking.statusLabel || DeliveryStatuses.label(tracking.status)}
                </span>
              </div>
              {tracking.tracking && tracking.route && (
                <span className="track-eta" aria-label={`Arriving in about ${formatEta(tracking.route.etaSeconds)}`}>
                  {formatEta(tracking.route.etaSeconds)}
                  <small>{formatDistance(tracking.route.distanceMeters)}</small>
                </span>
              )}
            </div>
            {tracking.status === 'cancelled' && tracking.cancelReason && (
              <p className="notice notice--danger">{tracking.cancelReason}</p>
            )}
          </Card>
        </FadeIn>
        {tracking.partner && !DeliveryStatuses.isFinished(tracking.status) && (
          <FadeIn index={2}>
            <PartnerCard tracking={tracking} onChat={() => setChatOpen((o) => !o)} />
          </FadeIn>
        )}
        {chatOpen && (
          <Chat
            orderId={orderId}
            messages={messages}
            onLoaded={setMessages}
            onSent={(m) => setMessages((list) => (list.some((x) => x.id === m.id) ? list : [...list, m]))}
          />
        )}
        {tracking.handoverCode && !DeliveryStatuses.isFinished(tracking.status) && (
          <FadeIn index={3}>
            <Card className="track-code">
              <div className="col grow">
                <span className="t-card-title row">
                  <ShieldCheck size={iconSize.md} /> Delivery code
                </span>
                <span className="t-caption">Give it to your delivery partner only once you have your order.</span>
              </div>
              <span className="track-code__digits" data-testid="handover-code">
                {tracking.handoverCode}
              </span>
            </Card>
          </FadeIn>
        )}
        {!DeliveryStatuses.isFinished(tracking.status) && (
          <p className={`notice ${tracking.amountDue > 0 ? '' : 'notice--success'}`}>
            <Store size={iconSize.sm} />
            {tracking.amountDue > 0
              ? `Pay ${Currency.format(tracking.amountDue)} to the delivery partner by cash or UPI.`
              : 'Already paid. Nothing to pay at the door.'}
          </p>
        )}
        {tracking.status === 'delivered' && <RateDelivery tracking={tracking} onRated={setTracking} />}
        <Card className="stack-sm">
          <span className="t-card-title">Progress</span>
          <ol className="timeline">
            {tracking.timeline.map((step) => (
              <li key={step.key} className={`timeline__step timeline__step--${step.state}`}>
                <span className="timeline__dot" aria-hidden />
                <span>{step.label}</span>
                <span className="t-caption">{step.at ? AppFormat.time(step.at) : ''}</span>
              </li>
            ))}
          </ol>
        </Card>
        <Card className="stack-sm">
          <span className="t-card-title row">
            <MapPin size={iconSize.md} /> Delivering to
          </span>
          <span>{tracking.destination.name}</span>
          <span className="t-secondary">{tracking.destination.address}</span>
          {tracking.destination.landmark && <span className="t-caption">Landmark: {tracking.destination.landmark}</span>}
        </Card>
        {tracking.restaurant.phone && (
          <a className="btn btn--ghost btn--block" href={`tel:${tracking.restaurant.phone.replace(/[^\d+]/g, '')}`}>
            <Phone size={iconSize.md} /> <span className="btn__label">Call the restaurant</span>
          </a>
        )}
        {!DeliveryStatuses.isFinished(tracking.status) && <ReportProblem orderId={orderId} />}
      </div>
    </div>
  );
}

function TrackingMap({ tracking, live }: { tracking: DeliveryTracking; live: boolean }) {
  const partner = tracking.partnerLocation;
  const stale = partner ? isStale(partner) : false;
  const target: LatLng = DeliveryStatuses.isPickedUp(tracking.status) ? tracking.destination : tracking.restaurant;
  const pins: Pin[] = [
    { id: 'restaurant', point: tracking.restaurant, kind: 'restaurant', label: tracking.restaurant.name || 'Restaurant' },
    { id: 'home', point: tracking.destination, kind: 'destination', label: 'You' },
    ...(partner && tracking.tracking
      ? [{ id: 'partner', point: partner, kind: 'partner' as const, label: tracking.partner?.name.split(' ')[0], heading: partner.heading, stale }]
      : []),
  ];
  const route = tracking.route && !isEstimate(tracking.route) ? tracking.route.points : [];
  const straight: [LatLng, LatLng] | null = tracking.tracking && route.length === 0 ? [partner ?? tracking.restaurant, target] : null;
  const badge = !tracking.tracking
    ? null
    : !partner || stale
      ? { text: 'Waiting for GPS', waiting: true }
      : live
        ? { text: 'Live', waiting: false }
        : { text: 'Updating every 20 s', waiting: true };
  return (
    <div className="track-map">
      <DeliveryMap pins={pins} route={route} straightLine={straight} height={300} label="Map of your delivery" />
      {badge && (
        <span className={`track-badge ${badge.waiting ? 'track-badge--waiting' : ''}`} data-testid="live-badge">
          <span className="track-badge__dot" /> {badge.text}
        </span>
      )}
    </div>
  );
}

function PartnerCard({ tracking, onChat }: { tracking: DeliveryTracking; onChat: () => void }) {
  const partner = tracking.partner!;
  const phone = partner.phone?.replace(/[^\d+]/g, '');
  return (
    <Card className="track-partner">
      <span className="avatar" aria-hidden>
        {initials(partner.name)}
      </span>
      <div className="grow col">
        <span className="t-card-title">{partner.name}</span>
        <span className="t-caption">
          {vehicleLabels[partner.vehicleType]}
          {partner.vehicleNumber ? ` · ${partner.vehicleNumber}` : ''}
          {partner.rating != null ? ` · ★ ${partner.rating.toFixed(1)}` : ''}
        </span>
      </div>
      {phone && (
        <a className="icon-btn icon-btn--filled" href={`tel:${phone}`} aria-label={`Call ${partner.name}`} title={`Call ${partner.name}`}>
          <Phone size={iconSize.md} />
        </a>
      )}
      <button type="button" className="icon-btn" aria-label={`Chat with ${partner.name}`} title={`Chat with ${partner.name}`} onClick={onChat}>
        <MessageCircle size={iconSize.md} />
      </button>
    </Card>
  );
}

function Chat({
  orderId,
  messages,
  onLoaded,
  onSent,
}: {
  orderId: string;
  messages: DeliveryMessage[];
  onLoaded: (m: DeliveryMessage[]) => void;
  onSent: (m: DeliveryMessage) => void;
}) {
  const { delivery } = useApp();
  const [text, setText] = useState('');
  const [sending, setSending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    delivery.messages(orderId).then(onLoaded, (e) => setError(errorText(e)));
    // Loaded once when the chat opens; new ones arrive live.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [delivery, orderId]);

  const send = async () => {
    const body = text.trim();
    if (!body || sending) return;
    setSending(true);
    setError(null);
    try {
      onSent(await delivery.sendMessage(orderId, body));
      setText('');
    } catch (e) {
      setError(errorText(e));
    } finally {
      setSending(false);
    }
  };

  return (
    <Card className="stack-sm" aria-label="Chat with your delivery partner">
      <div className="chat">
        {messages.length === 0 && <span className="t-caption">No messages yet.</span>}
        {messages.map((m) => (
          <div key={m.id} className={`chat__msg ${m.sender === 'customer' ? 'chat__msg--mine' : ''}`}>
            {m.sender !== 'customer' && <span className="t-caption">{m.senderName} · </span>}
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
      {error && (
        <p className="field__error" role="alert">
          {error}
        </p>
      )}
    </Card>
  );
}

function RateDelivery({ tracking, onRated }: { tracking: DeliveryTracking; onRated: (t: DeliveryTracking) => void }) {
  const { delivery, toasts } = useApp();
  const [stars, setStars] = useState(0);
  const [comment, setComment] = useState('');
  const [sending, setSending] = useState(false);

  if (tracking.rating != null) {
    return (
      <Card className="row">
        <span className="grow t-card-title">You rated this delivery</span>
        <span aria-label={`${tracking.rating} out of 5 stars`}>{'★'.repeat(tracking.rating)}</span>
      </Card>
    );
  }
  if (!tracking.canRate) return null;

  const submit = async () => {
    if (stars === 0 || sending) return;
    setSending(true);
    try {
      onRated(await delivery.confirmAndRate(tracking.orderId, stars, comment.trim()));
      toasts.show('Thanks for rating your delivery!');
    } catch (e) {
      toasts.show(errorText(e), { tone: 'error' });
    } finally {
      setSending(false);
    }
  };

  return (
    <Card className="stack-sm">
      <span className="t-card-title">How was your delivery?</span>
      <div className="stars" role="group" aria-label="Rating">
        {[1, 2, 3, 4, 5].map((n) => (
          <button key={n} type="button" aria-pressed={n <= stars} aria-label={`${n} star${n === 1 ? '' : 's'}`} onClick={() => setStars(n)}>
            <Star size={28} fill={n <= stars ? 'currentColor' : 'none'} />
          </button>
        ))}
      </div>
      <textarea
        className="input"
        rows={2}
        maxLength={300}
        placeholder="Anything to add? (optional)"
        aria-label="Comment"
        value={comment}
        onChange={(e) => setComment(e.target.value)}
      />
      <Button loading={sending} disabled={stars === 0} onClick={() => void submit()}>
        Send rating
      </Button>
    </Card>
  );
}

function ReportProblem({ orderId }: { orderId: string }) {
  const { delivery, toasts } = useApp();
  const [open, setOpen] = useState(false);
  const [text, setText] = useState('');
  const [sending, setSending] = useState(false);

  if (!open) {
    return (
      <Button variant="ghost" muted block icon={<CircleAlert size={iconSize.md} />} onClick={() => setOpen(true)}>
        Report a problem
      </Button>
    );
  }
  const send = async () => {
    const body = text.trim();
    if (body.length < 3 || sending) return;
    setSending(true);
    try {
      await delivery.reportIssue(orderId, body);
      toasts.show('The restaurant has been told. They will contact you.');
      setOpen(false);
      setText('');
    } catch (e) {
      toasts.show(errorText(e), { tone: 'error' });
    } finally {
      setSending(false);
    }
  };
  return (
    <Card className="stack-sm">
      <span className="t-card-title">What went wrong?</span>
      <textarea
        className="input"
        rows={3}
        maxLength={500}
        aria-label="Describe the problem"
        value={text}
        onChange={(e) => setText(e.target.value)}
      />
      <div className="row">
        <Button variant="ghost" muted onClick={() => setOpen(false)}>
          Cancel
        </Button>
        <Button loading={sending} disabled={text.trim().length < 3} onClick={() => void send()}>
          Send to the restaurant
        </Button>
      </div>
    </Card>
  );
}
