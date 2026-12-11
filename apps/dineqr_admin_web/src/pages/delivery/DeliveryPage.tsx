import { useQuery } from '@tanstack/react-query';
import { Bike, CircleAlert, History, LocateFixed, MapPin, Phone, RefreshCw, Save, Settings, UserPlus, Users, Wand2 } from 'lucide-react';
import { useEffect, useMemo, useState, useSyncExternalStore } from 'react';
import { DeliveryBoardMap, type BoardPin } from '@/components/maps/DeliveryBoardMap';
import { Dot, Badge } from '@/components/ui/Badge';
import { Button } from '@/components/ui/Button';
import { SectionCard } from '@/components/ui/Card';
import { Empty, Notice, PageSkeleton } from '@/components/ui/Feedback';
import { Checkbox, Segmented, Select, SwitchRow, TextField } from '@/components/ui/Form';
import { Page } from '@/components/ui/Page';
import { toast } from '@/components/ui/Toast';
import { QrCode } from '@/components/domain/Domain';
import { webBase } from '@/config/env';
import {
  DeliveryStatuses,
  distanceBetween,
  formatDistance,
  formatEta,
  isStale,
  isValidPoint,
  PHONE_PATTERN,
  settingsProblem,
  vehicleLabels,
  type DeliverySettings,
  type LatLng,
  type LiveLocation,
  type StaffDelivery,
  type StaffPartner,
  type VehicleType,
} from '@/core/delivery';
import { Currency, parseRupees } from '@/core/money';
import { deliveryCodeFor } from '@/core/qr';
import { AppFormat } from '@/core/time';
import { requireBackend } from '@/services/backend';
import { queryClient } from '@/state/data';
import { runAction, useAction } from '@/state/run';
import { useAccess } from '@/state/session';

export const deliveryKeys = {
  all: ['delivery'] as const,
  active: ['delivery', 'active'] as const,
  partners: ['delivery', 'partners'] as const,
  settings: ['delivery', 'settings'] as const,
  history: (days: number) => ['delivery', 'history', days] as const,
};

const api = () => requireBackend().api;
const hub = () => requireBackend().deliveryHub;

/** Whether the live delivery connection is up (re-renders on change). */
function useHubConnected(): boolean {
  return useSyncExternalStore(
    (l) => hub().onStateChange(l),
    () => hub().isConnected,
    () => false,
  );
}

/**
 * Keeps the board live while the page is open: a partner's move patches
 * their position in place; a changed delivery or partner re-reads the lists
 * (bursts merged); a customer's problem report shows at once. While the
 * connection is down the lists are re-read every 20 seconds instead.
 */
function useLiveBoard() {
  useEffect(() => {
    let debounce: ReturnType<typeof setTimeout> | null = null;
    const reread = () => {
      if (debounce) clearTimeout(debounce);
      debounce = setTimeout(() => void queryClient.invalidateQueries({ queryKey: deliveryKeys.all }), 300);
    };
    const off = hub().on((name, data) => {
      if (name === 'partnerLocation') {
        const partnerId = String(data.partnerId ?? '');
        const location = locationOf(data.location);
        if (!partnerId || !location) return;
        queryClient.setQueryData<StaffPartner[]>(deliveryKeys.partners, (list) => list?.map((p) => (p.partner.id === partnerId ? { ...p, location } : p)));
        queryClient.setQueryData<StaffDelivery[]>(deliveryKeys.active, (list) => list?.map((d) => (d.partner?.id === partnerId ? { ...d, partnerLocation: location } : d)));
      } else if (name === 'issue') {
        toast(`Order ${AppFormat.orderNumber(String(data.orderId ?? ''))}: the customer reported a problem with the delivery.`, 'error');
        reread();
      } else {
        reread();
      }
    });
    void hub().start();
    return () => {
      off();
      if (debounce) clearTimeout(debounce);
      void hub().stop();
    };
  }, []);
}

function locationOf(value: unknown): LiveLocation | null {
  if (!value || typeof value !== 'object') return null;
  const j = value as Record<string, unknown>;
  if (typeof j.latitude !== 'number' || typeof j.longitude !== 'number') return null;
  const at = typeof j.recordedAt === 'string' ? new Date(j.recordedAt) : new Date();
  const n = (v: unknown) => (typeof v === 'number' ? v : null);
  return { latitude: j.latitude, longitude: j.longitude, accuracy: n(j.accuracy), speed: n(j.speed), heading: n(j.heading), recordedAt: at, stale: j.stale === true };
}

type Tab = 'live' | 'partners' | 'history' | 'settings';

/** Home delivery: the live board, partners, finished deliveries and settings (DeliveryScreen). */
export function DeliveryPage() {
  const { can } = useAccess();
  const connected = useHubConnected();
  useLiveBoard();
  const poll = connected ? false : 20_000;
  const active = useQuery({ queryKey: deliveryKeys.active, queryFn: () => api().activeDeliveries(), refetchInterval: poll });
  const partners = useQuery({ queryKey: deliveryKeys.partners, queryFn: () => api().deliveryPartners(), refetchInterval: poll });
  const settings = useQuery({ queryKey: deliveryKeys.settings, queryFn: () => api().deliverySettings() });
  const [tab, setTab] = useState<Tab>('live');
  const online = (partners.data ?? []).filter((p) => p.partner.online).length;

  const refresh = () => runAction(() => queryClient.refetchQueries({ queryKey: deliveryKeys.all }));
  return (
    <Page
      title="Deliveries"
      subtitle={`${active.data?.length ?? 0} in progress · ${online} ${online === 1 ? 'partner' : 'partners'} online`}
      actions={
        <>
          <Dot tone={connected ? 'success' : 'warning'} label={connected ? 'Live' : 'Updating every 20 s'} pulse={connected} />
          <Button icon={RefreshCw} loading={active.isFetching || partners.isFetching} onClick={() => void refresh()}>
            Refresh
          </Button>
        </>
      }
    >
      <Segmented
        name="delivery-tab"
        value={tab}
        onChange={setTab}
        options={[
          { value: 'live', label: 'Live board', icon: <MapPin size={15} aria-hidden /> },
          { value: 'partners', label: 'Partners', icon: <Users size={15} aria-hidden /> },
          { value: 'history', label: 'History', icon: <History size={15} aria-hidden /> },
          { value: 'settings', label: 'Settings', icon: <Settings size={15} aria-hidden /> },
        ]}
      />
      {settings.data && <SetupNotices settings={settings.data} />}
      {tab === 'live' &&
        (active.isPending || partners.isPending ? (
          <PageSkeleton rows={4} />
        ) : (
          <LiveBoard deliveries={active.data ?? []} partners={partners.data ?? []} settings={settings.data ?? null} canManage={can('manageDeliveries')} />
        ))}
      {tab === 'partners' && (partners.isPending ? <PageSkeleton rows={4} /> : <PartnersTab partners={partners.data ?? []} canManage={can('manageDeliveries')} />)}
      {tab === 'history' && <HistoryTab />}
      {tab === 'settings' && (settings.isPending ? <PageSkeleton rows={3} /> : settings.data ? <SettingsTab settings={settings.data} canManage={can('manageDeliveries')} /> : null)}
    </Page>
  );
}

function SetupNotices({ settings }: { settings: DeliverySettings }) {
  return (
    <>
      {!settings.enabled && <Notice tone="info">Home delivery is off: customers cannot order delivery. Switch it on under Settings.</Notice>}
      {settings.enabled && !settings.smsConfigured && (
        <Notice tone="warning" icon={CircleAlert}>
          The server has no SMS provider set (MSG91), so delivery partners cannot receive sign-in codes. Set Sms__Msg91__AuthKey and Sms__Msg91__TemplateId on the server.
        </Notice>
      )}
      {settings.enabled && !settings.routesConfigured && (
        <Notice tone="info">No Google Routes key on the server: arrival times are estimates from straight-line distance, and no road route is drawn.</Notice>
      )}
    </>
  );
}

// ------------------------------------------------------------------ live board

function LiveBoard({ deliveries, partners, settings, canManage }: { deliveries: StaffDelivery[]; partners: StaffPartner[]; settings: DeliverySettings | null; canManage: boolean }) {
  const [selected, setSelected] = useState<string | null>(null);
  const restaurant: LatLng | null =
    settings && settings.pickupLatitude != null && settings.pickupLongitude != null ? { latitude: settings.pickupLatitude, longitude: settings.pickupLongitude } : null;
  const chosen = deliveries.find((d) => d.orderId === selected) ?? null;

  const pins = useMemo<BoardPin[]>(() => {
    const list: BoardPin[] = [];
    if (restaurant) list.push({ id: 'restaurant', point: restaurant, kind: 'restaurant', label: 'Restaurant' });
    for (const p of partners) {
      if (!p.location || !p.partner.active || (!p.partner.online && !p.activeOrderId)) continue;
      list.push({
        id: `partner:${p.partner.id}`,
        point: p.location,
        kind: isStale(p.location) ? 'partnerStale' : p.activeOrderId ? 'partnerBusy' : 'partner',
        label: p.partner.name.split(' ')[0] ?? p.partner.name,
      });
    }
    for (const d of deliveries) list.push({ id: `order:${d.orderId}`, point: d.destination, kind: 'destination', label: AppFormat.orderNumber(d.orderId) });
    return list;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [partners, deliveries, restaurant?.latitude, restaurant?.longitude]);

  const target = chosen ? (DeliveryStatuses.isPickedUp(chosen.status) ? chosen.destination : restaurant) : null;
  const route = chosen?.route?.points.length ? chosen.route.points : undefined;
  const straight: [LatLng, LatLng] | null = chosen && !route && chosen.partnerLocation && target && isValidPoint(target) ? [chosen.partnerLocation, target] : null;

  return (
    <div className="grid gap-5 xl:grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)]">
      <SectionCard title="Live map" subtitle="Positions reported by partners' phones. Select a delivery to see its route.">
        <DeliveryBoardMap
          pins={pins}
          route={route}
          straight={straight}
          onSelect={(id) => {
            if (id.startsWith('order:')) setSelected(id.slice(6));
          }}
        />
      </SectionCard>
      <div className="flex min-w-0 flex-col gap-3">
        {deliveries.length === 0 ? (
          <Empty icon={Bike} title="No deliveries in progress" message="Delivery orders appear here as soon as customers place them." compact />
        ) : (
          deliveries.map((d) => (
            <DeliveryCard key={d.orderId} delivery={d} partners={partners} restaurant={restaurant} canManage={canManage} selected={d.orderId === selected} onSelect={() => setSelected(d.orderId === selected ? null : d.orderId)} />
          ))
        )}
      </div>
    </div>
  );
}

function statusTone(d: StaffDelivery) {
  if (d.noPartner) return 'danger' as const;
  if (DeliveryStatuses.needsPartner(d.status)) return 'warning' as const;
  if (d.status === 'arrivedAtCustomer' || d.status === 'arrivingSoon') return 'success' as const;
  return 'info' as const;
}

function DeliveryCard({
  delivery: d,
  partners,
  restaurant,
  canManage,
  selected,
  onSelect,
}: {
  delivery: StaffDelivery;
  partners: StaffPartner[];
  restaurant: LatLng | null;
  canManage: boolean;
  selected: boolean;
  onSelect: () => void;
}) {
  const [choice, setChoice] = useState('');
  const { pending, run } = useAction();
  // Who can take it: verified, active, online and not already busy; nearest to the restaurant first.
  const free = partners
    .filter((p) => p.partner.verified && p.partner.active && p.partner.online && !p.activeOrderId && p.partner.id !== d.partner?.id)
    .map((p) => ({ p, away: restaurant && p.location ? distanceBetween(restaurant, p.location) : null }))
    .sort((a, b) => (a.away ?? Infinity) - (b.away ?? Infinity));
  const reassignable = canManage && DeliveryStatuses.canReassign(d.status);
  const after = () => void queryClient.invalidateQueries({ queryKey: deliveryKeys.all });
  const stale = d.partnerLocation ? isStale(d.partnerLocation) : false;

  return (
    <SectionCard
      className={selected ? 'ring-2 ring-brand-text/50' : undefined}
      title={
        <button type="button" onClick={onSelect} className="text-left hover:underline" aria-pressed={selected} aria-label={`Show ${AppFormat.orderNumber(d.orderId)} on the map`}>
          {AppFormat.orderNumber(d.orderId)}
        </button>
      }
      subtitle={`Placed ${AppFormat.time(d.placedAt)} · ${formatDistance(d.distanceMeters)} from the restaurant`}
      trailing={
        <>
          {d.issues > 0 && (
            <Badge tone="danger" icon={CircleAlert}>
              {d.issues} {d.issues === 1 ? 'problem' : 'problems'}
            </Badge>
          )}
          <Badge tone={statusTone(d)}>{d.noPartner ? 'No partner accepted' : d.statusLabel || DeliveryStatuses.label(d.status)}</Badge>
        </>
      }
    >
      <div className="flex flex-col gap-2 text-[13px]">
        <p className="text-ink">
          <span className="font-semibold">{d.destination.name}</span> · {d.destination.address}
          {d.destination.landmark ? ` (near ${d.destination.landmark})` : ''}
        </p>
        <p className="flex flex-wrap items-center gap-x-4 gap-y-1 text-muted">
          {d.customerPhone && (
            <a className="inline-flex items-center gap-1 hover:text-ink" href={`tel:${d.customerPhone}`}>
              <Phone size={13} aria-hidden /> {d.customerPhone}
            </a>
          )}
          <span>{d.amountDue > 0 ? `Cash on delivery: ${Currency.format(d.amountDue)}` : `Paid: ${Currency.format(d.total)}`}</span>
          <span>Kitchen: {d.orderStatus === 'readyToServe' ? 'ready' : d.orderStatus}</span>
        </p>
        {d.partner ? (
          <p className="text-muted">
            <span className="font-semibold text-ink">{d.partner.name}</span> · {vehicleLabels[d.partner.vehicleType]}
            {d.partner.vehicleNumber ? ` ${d.partner.vehicleNumber}` : ''}
            {d.partnerLocation ? (stale ? ' · no GPS for over 2 minutes' : ` · GPS ${AppFormat.time(d.partnerLocation.recordedAt)}`) : ' · no position yet'}
            {d.route ? ` · ${formatDistance(d.route.distanceMeters)}, about ${formatEta(d.route.etaSeconds)}${d.route.source === 'google' ? '' : ' (estimate)'}` : ''}
          </p>
        ) : (
          <p className="text-muted">{d.status === 'offered' ? `Offered to ${d.assignments.find((a) => a.status === 'offered')?.partnerName ?? 'a partner'}, waiting for them to accept.` : 'No partner yet.'}</p>
        )}
        {reassignable && (
          <div className="mt-1 flex flex-wrap items-end gap-2">
            <Select label="Offer to" value={choice} onChange={(e) => setChoice(e.target.value)} className="min-w-[200px]">
              <option value="">{free.length ? 'Choose an online partner' : 'No free partner online'}</option>
              {free.map(({ p, away }) => (
                <option key={p.partner.id} value={p.partner.id}>
                  {p.partner.name}
                  {away != null ? ` (${formatDistance(away)} away)` : ''}
                </option>
              ))}
            </Select>
            <Button
              variant="primary"
              disabled={!choice}
              loading={pending}
              onClick={() => void run(() => api().assignDelivery(d.orderId, choice).then(after), { success: 'Offered. The partner accepts it in their app.' })}
            >
              Offer
            </Button>
            <Button icon={Wand2} loading={pending} onClick={() => void run(() => api().autoAssignDelivery(d.orderId).then(after), { success: 'Offered to the nearest free partner' })}>
              Auto-assign
            </Button>
            {d.partner && (
              <Button variant="danger" loading={pending} onClick={() => void run(() => api().unassignDelivery(d.orderId).then(after), { success: 'Taken back from the partner' })}>
                Take back
              </Button>
            )}
          </div>
        )}
        {d.history.length > 0 && (
          <details className="mt-1">
            <summary className="cursor-pointer text-[12.5px] text-muted">History</summary>
            <ol className="mt-1 flex flex-col gap-0.5 text-[12px] text-muted">
              {d.history.map((h, i) => (
                <li key={i}>
                  {h.at ? AppFormat.time(h.at) : ''} · {h.label} · {h.by}
                  {h.remarks ? ` (${h.remarks})` : ''}
                </li>
              ))}
            </ol>
          </details>
        )}
      </div>
    </SectionCard>
  );
}

// ------------------------------------------------------------------ partners

function PartnersTab({ partners, canManage }: { partners: StaffPartner[]; canManage: boolean }) {
  const [adding, setAdding] = useState(false);
  return (
    <>
      {canManage && (
        <div>
          <Button variant="primary" icon={UserPlus} onClick={() => setAdding((a) => !a)}>
            Add a partner
          </Button>
        </div>
      )}
      {adding && <AddPartner onDone={() => setAdding(false)} />}
      {partners.length === 0 ? (
        <Empty icon={Users} title="No delivery partners yet" message="Partners sign up on the DineQR Delivery app or the /partner page with their phone number, or you can add them here." />
      ) : (
        <SectionCard title="Delivery partners" subtitle="New sign-ups wait here until you verify them.">
          <ul className="flex flex-col divide-y divide-line">
            {partners.map((p) => (
              <PartnerRow key={p.partner.id} item={p} canManage={canManage} />
            ))}
          </ul>
        </SectionCard>
      )}
    </>
  );
}

function PartnerRow({ item, canManage }: { item: StaffPartner; canManage: boolean }) {
  const p = item.partner;
  const { pending, run } = useAction();
  const update = (change: { verified?: boolean; active?: boolean }, success: string) =>
    void run(() => api().updateDeliveryPartner(p.id, change).then(() => queryClient.invalidateQueries({ queryKey: deliveryKeys.all })), { success });
  return (
    <li className="flex flex-wrap items-center gap-3 py-3">
      <Dot tone={!p.active ? 'muted' : p.online ? 'success' : 'muted'} label={undefined} />
      <div className="min-w-0 flex-1">
        <p className="text-[13.5px] font-semibold text-ink">
          {p.name} {!p.verified && <Badge tone="warning">Not verified</Badge>} {!p.active && <Badge tone="muted">Deactivated</Badge>}
        </p>
        <p className="text-[12.5px] text-muted">
          {p.phone} · {vehicleLabels[p.vehicleType]}
          {p.vehicleNumber ? ` ${p.vehicleNumber}` : ''} · {p.online ? 'online' : 'offline'}
          {item.location ? ` · GPS ${AppFormat.time(item.location.recordedAt)}${isStale(item.location) ? ' (old)' : ''}` : ''}
          {item.activeOrderId ? ` · delivering ${AppFormat.orderNumber(item.activeOrderId)}` : ''} · {item.deliveredToday} today
          {p.rating != null ? ` · ★ ${p.rating.toFixed(1)} (${p.ratingCount})` : ''}
        </p>
      </div>
      {canManage && (
        <div className="flex flex-wrap gap-2">
          {!p.verified ? (
            <Button size="sm" variant="primary" loading={pending} onClick={() => update({ verified: true }, `${p.name} is verified and can go online`)}>
              Verify
            </Button>
          ) : null}
          <Button size="sm" variant={p.active ? 'danger' : 'secondary'} loading={pending} onClick={() => update({ active: !p.active }, p.active ? `${p.name} is deactivated and signed out` : `${p.name} is active again`)}>
            {p.active ? 'Deactivate' : 'Reactivate'}
          </Button>
        </div>
      )}
    </li>
  );
}

function AddPartner({ onDone }: { onDone: () => void }) {
  const [name, setName] = useState('');
  const [phone, setPhone] = useState('');
  const [vehicle, setVehicle] = useState<VehicleType>('motorbike');
  const [number, setNumber] = useState('');
  const [verified, setVerified] = useState(true);
  const [problem, setProblem] = useState<string | null>(null);
  const { pending, run } = useAction();
  const save = async () => {
    const cleaned = phone.replace(/[\s-]/g, '');
    if (name.trim().length < 2) return setProblem('Enter the partner’s name.');
    if (!PHONE_PATTERN.test(cleaned)) return setProblem('Enter a 10-digit mobile number; they sign in with it.');
    setProblem(null);
    const ok = await run(
      async () => {
        await api().createDeliveryPartner({ name: name.trim(), phone: cleaned, vehicleType: vehicle, vehicleNumber: number.trim(), verified });
        await queryClient.invalidateQueries({ queryKey: deliveryKeys.all });
      },
      { success: `${name.trim()} added. They sign in with an SMS code to this number.` },
    );
    if (ok) onDone();
  };
  return (
    <SectionCard title="Add a delivery partner" subtitle="They sign in on the DineQR Delivery app (or the /partner page) with an SMS code sent to this number.">
      <div className="grid gap-3 sm:grid-cols-2">
        <TextField label="Name" value={name} maxLength={80} onChange={(e) => setName(e.target.value)} />
        <TextField label="Mobile number" value={phone} inputMode="tel" maxLength={16} onChange={(e) => setPhone(e.target.value)} />
        <Select label="Vehicle" value={vehicle} onChange={(e) => setVehicle(e.target.value as VehicleType)}>
          {(Object.keys(vehicleLabels) as VehicleType[]).map((v) => (
            <option key={v} value={v}>
              {vehicleLabels[v]}
            </option>
          ))}
        </Select>
        <TextField label="Registration number" value={number} maxLength={20} onChange={(e) => setNumber(e.target.value.toUpperCase())} />
      </div>
      <Checkbox checked={verified} onChange={setVerified} label="Verified" description="Verified partners can go online and receive offers straight away." />
      {problem && (
        <p role="alert" className="text-[12.5px] text-danger">
          {problem}
        </p>
      )}
      <div className="mt-2 flex gap-2">
        <Button variant="primary" loading={pending} onClick={() => void save()}>
          Add partner
        </Button>
        <Button variant="ghost" onClick={onDone}>
          Cancel
        </Button>
      </div>
    </SectionCard>
  );
}

// ------------------------------------------------------------------ history

function HistoryTab() {
  const [days, setDays] = useState(1);
  const query = useQuery({ queryKey: deliveryKeys.history(days), queryFn: () => api().deliveryHistory(new Date(Date.now() - days * 86_400_000)) });
  const list = query.data ?? [];
  const delivered = list.filter((d) => d.status === 'delivered');
  const cash = delivered.reduce((sum, d) => sum + (d.collected ?? 0), 0);
  return (
    <>
      <Segmented
        name="delivery-history"
        value={days}
        onChange={setDays}
        options={[
          { value: 1, label: 'Today' },
          { value: 7, label: '7 days' },
          { value: 30, label: '30 days' },
        ]}
      />
      {query.isPending ? (
        <PageSkeleton rows={4} />
      ) : list.length === 0 ? (
        <Empty icon={History} title="No finished deliveries" message="Delivered and cancelled deliveries appear here." />
      ) : (
        <SectionCard title={`${delivered.length} delivered · ${list.length - delivered.length} cancelled`} subtitle={`Collected by partners: ${Currency.format(cash)}`}>
          <ul className="flex flex-col divide-y divide-line">
            {list.map((d) => (
              <li key={d.orderId} className="flex flex-wrap items-center gap-3 py-2.5 text-[13px]">
                <span className="w-24 font-semibold text-ink">{AppFormat.orderNumber(d.orderId)}</span>
                <span className="min-w-0 flex-1 text-muted">
                  {d.deliveredAt ? AppFormat.dateTime(d.deliveredAt) : AppFormat.dateTime(d.placedAt)} · {d.partner?.name ?? 'no partner'} · {formatDistance(d.distanceMeters)}
                </span>
                {d.collected != null && d.collected > 0 && (
                  <span className="text-muted">
                    {Currency.format(d.collected)} {d.collectedMethod === 'upi' ? 'UPI' : 'cash'}
                  </span>
                )}
                <Badge tone={d.status === 'delivered' ? 'success' : 'muted'}>{DeliveryStatuses.label(d.status)}</Badge>
              </li>
            ))}
          </ul>
        </SectionCard>
      )}
    </>
  );
}

// ------------------------------------------------------------------ settings

const rupees = (paise: number) => Currency.plain(paise);

function SettingsTab({ settings, canManage }: { settings: DeliverySettings; canManage: boolean }) {
  const [draft, setDraft] = useState(settings);
  const [lat, setLat] = useState(settings.pickupLatitude?.toString() ?? '');
  const [lng, setLng] = useState(settings.pickupLongitude?.toString() ?? '');
  const [base, setBase] = useState(rupees(settings.partnerBasePay));
  const [perKm, setPerKm] = useState(rupees(settings.partnerPerKm));
  const [problem, setProblem] = useState<string | null>(null);
  const [locating, setLocating] = useState(false);
  const { pending, run } = useAction();
  const set = (patch: Partial<DeliverySettings>) => setDraft((d) => ({ ...d, ...patch }));

  const locate = () => {
    if (!navigator.geolocation) return setProblem('This browser cannot read its location. Enter the coordinates instead.');
    setLocating(true);
    navigator.geolocation.getCurrentPosition(
      (p) => {
        setLat(p.coords.latitude.toFixed(6));
        setLng(p.coords.longitude.toFixed(6));
        setLocating(false);
      },
      () => {
        setProblem('Could not read this device’s location. Enter the coordinates instead.');
        setLocating(false);
      },
      { enableHighAccuracy: true, timeout: 15_000 },
    );
  };

  const save = async () => {
    const basePay = parseRupees(base);
    const kmPay = parseRupees(perKm);
    const next: DeliverySettings = {
      ...draft,
      pickupLatitude: lat.trim() ? Number(lat) : null,
      pickupLongitude: lng.trim() ? Number(lng) : null,
      partnerBasePay: basePay ?? -1,
      partnerPerKm: kmPay ?? -1,
    };
    const issue = settingsProblem(next);
    setProblem(issue);
    if (issue) return;
    await run(
      async () => {
        const saved = await api().saveDeliverySettings(next);
        queryClient.setQueryData(deliveryKeys.settings, saved);
        setDraft(saved);
      },
      { success: 'Delivery settings saved' },
    );
  };

  const off = !canManage;
  return (
    <div className="grid gap-5 lg:grid-cols-[minmax(0,1.3fr)_minmax(0,1fr)]">
      <SectionCard title="Delivery settings" subtitle={draft.updatedAt ? `Last changed ${AppFormat.dateTime(draft.updatedAt)}${draft.updatedBy ? ` by ${draft.updatedBy}` : ''}` : undefined}>
        <SwitchRow title="Take delivery orders" description="Customers order from the delivery link or QR code; they pay the partner on delivery." checked={draft.enabled} disabled={off} onChange={(on) => set({ enabled: on })} />
        <SwitchRow
          title="Offer orders to partners automatically"
          description="Each new delivery is offered to the nearest free, online partner within the search radius, then the next if they do not accept in time."
          checked={draft.autoAssign}
          disabled={off}
          onChange={(on) => set({ autoAssign: on })}
        />
        <div className="mt-3 grid gap-3 sm:grid-cols-2">
          <TextField label="Pickup latitude" value={lat} disabled={off} inputMode="decimal" onChange={(e) => setLat(e.target.value)} />
          <TextField label="Pickup longitude" value={lng} disabled={off} inputMode="decimal" onChange={(e) => setLng(e.target.value)} />
        </div>
        {canManage && (
          <div className="mt-2">
            <Button size="sm" icon={LocateFixed} loading={locating} onClick={locate}>
              Use this device's location
            </Button>
          </div>
        )}
        <div className="mt-3 grid gap-3 sm:grid-cols-2">
          <TextField label="Deliver up to (km)" value={String(draft.maxDistance / 1000)} disabled={off} inputMode="decimal" onChange={(e) => set({ maxDistance: Math.round(Number(e.target.value) * 1000) || 0 })} />
          <TextField label="Search partners within (km)" value={String(draft.assignmentRadius / 1000)} disabled={off} inputMode="decimal" onChange={(e) => set({ assignmentRadius: Math.round(Number(e.target.value) * 1000) || 0 })} />
          <TextField label="Seconds to accept an offer" value={String(draft.offerTimeout)} disabled={off} inputMode="numeric" onChange={(e) => set({ offerTimeout: Number(e.target.value) || 0 })} />
          <div />
          <TextField label="Partner pay per delivery" prefix={Currency.symbol} value={base} disabled={off} inputMode="decimal" onChange={(e) => setBase(e.target.value)} />
          <TextField label="Partner pay per km" prefix={Currency.symbol} value={perKm} disabled={off} inputMode="decimal" onChange={(e) => setPerKm(e.target.value)} />
        </div>
        <p className="mt-2 text-[12px] text-faint">Partner pay is what partners see as their earning for each delivery. It is not added to the customer's bill.</p>
        {problem && (
          <p role="alert" className="mt-2 text-[12.5px] text-danger">
            {problem}
          </p>
        )}
        {canManage ? (
          <div className="mt-3">
            <Button variant="primary" icon={Save} loading={pending} onClick={() => void save()}>
              Save
            </Button>
          </div>
        ) : (
          <p className="mt-3 text-[12.5px] text-muted">Only a role that can manage deliveries may change these.</p>
        )}
      </SectionCard>
      <SectionCard title="Delivery QR code and link" subtitle="Share it on flyers, WhatsApp or social media. It opens the menu for home delivery.">
        <div className={draft.enabled ? '' : 'opacity-50'}>
          <QrCode payload={deliveryCodeFor(webBase)} size={170} label="Home delivery QR code" logo />
        </div>
        <p className="mt-3 break-all text-[12.5px] text-muted">{deliveryCodeFor(webBase)}</p>
        <p className="mt-2 text-[12.5px] text-muted">Delivery partners sign in at {webBase ? `${webBase}/partner` : 'the /partner page of the customer site'}, or with the DineQR Delivery Android app.</p>
        {!draft.enabled && <p className="mt-2 text-[12.5px] text-faint">While delivery is off the code says so and takes no orders.</p>}
      </SectionCard>
    </div>
  );
}
