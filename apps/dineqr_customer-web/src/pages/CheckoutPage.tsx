import { BadgeCheck, Bike, NotebookPen, ReceiptText, ShoppingBag, Store, Tag, UtensilsCrossed } from 'lucide-react';
import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router';
import { BillSummary } from '../components/bill';
import { DeliveryAddressForm, rememberAddress, restoreAddress } from '../components/DeliveryAddressForm';
import { addressProblem, type DeliveryAddress } from '../core/delivery';
import { FoodImage } from '../components/food';
import { LegalConsent, LegalLinks } from '../components/legal';
import type { LegalKind } from '../core/legal';
import { LegalAcceptanceError } from '../state/legalStore';
import { LocationRefusedError } from '../state/locationStore';
import type { GuestPosition } from '../services/locationService';
import { AppBar, BrandPanel, Button, Card, EmptyState, FadeIn, QrLoader, VegIndicator } from '../components/ui';
import { Currency } from '../core/money';
import { CheckoutException, OrderTables } from '../core/orders';
import { PAY_AT_COUNTER, PAY_ON_DELIVERY } from '../core/payAtCounter';
import { offerErrorMessage } from '../core/pricing';
import { AppFormat } from '../core/time';
import { paths } from '../routes/paths';
import { useApp } from '../state/app';
import { useStore } from '../state/store';
import { iconSize } from '../components/sizes';

/** Review before placing the order. Only the server's answer places it. */
export function CheckoutPage() {
  const { cart, orders, session, settings, catalog, toasts, legal, location, locationProvider } = useApp();
  useStore(settings);
  useStore(cart);
  useStore(orders);
  useStore(legal);
  const navigate = useNavigate();
  const [submitted, setSubmitted] = useState(false);
  /** The documents the guest ticked (never ticked in advance). */
  const [ticked, setTicked] = useState<ReadonlySet<LegalKind>>(new Set());
  const table = session.tableNumber;
  const delivery = table != null && OrderTables.isDelivery(table);
  // Where a delivery goes; the last address on this device to start with.
  const [address, setAddress] = useState<DeliveryAddress>(() => restoreAddress());
  const [showAddressErrors, setShowAddressErrors] = useState(false);
  const pending = legal.pending;
  const consented = pending.every((d) => ticked.has(d.kind));
  const busy = orders.isPlacing || legal.accepting;

  useEffect(() => {
    // What this session still has to accept. The server checks again when
    // the order is placed, so a failure here only means asking after.
    void legal.refreshStatus();
  }, [legal]);

  const tick = (kind: LegalKind, on: boolean) =>
    setTicked((current) => {
      const next = new Set(current);
      if (on) next.add(kind);
      else next.delete(kind);
      return next;
    });

  const place = async () => {
    if (delivery) {
      const problem = addressProblem(address, settings.settings.delivery);
      if (problem) {
        setShowAddressErrors(true);
        toasts.show(problem, { tone: 'error', durationMs: 6000 });
        return;
      }
    }
    // The GPS ordering area: a fresh position, checked again right before
    // the order and sent with it (the server measures it once more).
    let position: GuestPosition | null;
    try {
      position = await location.positionForOrder();
    } catch (error) {
      if (!(error instanceof LocationRefusedError)) throw error;
      toasts.show(error.message, { tone: 'error', durationMs: 6000 });
      return;
    }
    if (pending.length > 0) {
      try {
        await legal.accept(pending);
      } catch (error) {
        if (!(error instanceof LegalAcceptanceError)) throw error;
        if (error.versionChanged) setTicked(new Set());
        toasts.show(error.versionChanged ? `${error.message} Tick the box again once you have read it.` : error.message, {
          tone: 'error',
          durationMs: 6000,
        });
        return;
      }
    }
    try {
      const order = await orders.placeOrder(cart, table, position, delivery ? address : null);
      if (delivery) rememberAddress(address);
      setSubmitted(true);
      navigator.vibrate?.(30);
      navigate(paths.orderPlaced(order.id), { replace: true });
    } catch (error) {
      if (!(error instanceof CheckoutException) || error.reason === 'alreadyPlacing') return;
      toasts.show(error.message, { tone: 'error', durationMs: 6000 });
      if (error.detail != null) {
        // Prices or the menu changed on the server: show the current ones.
        void catalog.refresh().catch(() => undefined);
        void settings.load().catch(() => undefined);
      }
      switch (error.reason) {
        case 'tableUnavailable':
        case 'takeawayUnavailable':
        case 'deliveryUnavailable':
          void settings.load().catch(() => undefined);
          navigate(paths.scan);
          break;
        case 'missingTable':
        case 'sessionExpired':
          navigate(paths.scan);
          break;
        case 'itemsUnavailable':
          navigate(paths.cart);
          break;
        case 'missingAddress':
          setShowAddressErrors(true);
          break;
        case 'locationRefused':
          // Outside the area (or an unusable position): show the lock.
          void location.verify();
          break;
        case 'legalAcceptanceRequired':
          // A version the guest has not accepted (perhaps just published).
          setTicked(new Set());
          void legal.refreshStatus();
          break;
        default:
          break;
      }
    }
  };

  if (cart.isEmpty) {
    return (
      <div>
        <AppBar title="Order Summary" />
        {submitted || orders.isPlacing ? (
          <div className="entry entry--center" role="status">
            <QrLoader size={30} label="Placing your order" />
            <p className="t-label">Placing your order…</p>
          </div>
        ) : (
          <EmptyState
            icon={<ReceiptText size={iconSize.hero} />}
            title="Nothing to review"
            message="Your cart is empty. Add a few dishes to place an order."
            action={<Button onClick={() => navigate(paths.menu)}>Browse Menu</Button>}
          />
        )}
      </div>
    );
  }

  const bill = cart.bill;
  const instructions = cart.instructions.trim();
  const offer = cart.appliedOffer;
  const problem = cart.offerProblem;
  const offerNote =
    problem == null
      ? null
      : problem === 'belowMinimum' && offer
        ? `${offer.code} is not applied: add ${Currency.format(offer.shortfall(cart.subtotal))} more to get ${offer.benefit}.`
        : `${cart.offerCode}: ${offerErrorMessage[problem]}`;
  const takeaway = table != null && OrderTables.isTakeaway(table);

  return (
    <div className="with-bottom-bar">
      <AppBar title="Order Summary" onBack={orders.isPlacing ? () => undefined : undefined} />
      <div className="page page--narrow stack-lg">
        <FadeIn>
          <BrandPanel lifted className="summary-table">
            <span className="summary-table__icon">
              {delivery ? <Bike size={iconSize.xl} /> : takeaway ? <ShoppingBag size={iconSize.xl} /> : <UtensilsCrossed size={iconSize.xl} />}
            </span>
            <div className="grow col">
              <span className="t-caption" style={{ color: 'rgb(255 255 255 / 80%)' }}>
                {delivery ? 'Home delivery' : takeaway ? 'Takeaway' : 'Serving to table'}
              </span>
              {delivery ? (
                <span className="t-section" style={{ fontWeight: 700 }}>
                  Delivered to your door
                </span>
              ) : takeaway ? (
                <span className="t-section" style={{ fontWeight: 700 }}>
                  Collect at the counter
                </span>
              ) : table == null ? (
                <span className="t-section">Not selected</span>
              ) : (
                <span className="layered-text summary-table__number">
                  {AppFormat.table(table)}
                </span>
              )}
            </div>
            {table != null && (
              <span className="confirmed-pill">
                <BadgeCheck size={iconSize.sm} /> Confirmed
              </span>
            )}
          </BrandPanel>
        </FadeIn>
        {delivery && (
          <FadeIn index={1}>
            <DeliveryAddressForm
              value={address}
              onChange={setAddress}
              area={settings.settings.delivery}
              locationProvider={locationProvider}
              showErrors={showAddressErrors}
            />
          </FadeIn>
        )}
        <FadeIn index={1}>
          <h2 className="t-section">Your Items ({cart.totalQuantity})</h2>
        </FadeIn>
        <FadeIn index={2}>
          <Card tight>
            {cart.lines.map((line, index) => (
              <div key={line.id}>
                {index > 0 && <hr className="divider" />}
                <div className="summary-line">
                  <FoodImage src={line.item.image} width={38} height={38} radius={10} />
                  <div className="grow col">
                    <div className="row" style={{ gap: 6 }}>
                      <VegIndicator veg={line.item.isVeg} size={10} />
                      <span className="t-label t-strong">{line.item.name}</span>
                    </div>
                    {line.optionLabels.length > 0 && <span className="t-caption">{line.optionLabels.join(' · ')}</span>}
                    <span className="t-caption">{Currency.format(line.unitPrice)} each</span>
                    {(() => {
                      const saving = cart.savingFor(line);
                      return saving && saving.amount > 0 ? (
                        <span className="t-caption t-success t-strong">
                          {saving.offer.title}: −{Currency.format(saving.amount)}
                        </span>
                      ) : null;
                    })()}
                  </div>
                  <span className="t-label t-secondary" style={{ width: 36 }}>
                    x{line.quantity}
                  </span>
                  <span className="t-label t-strong tabular" style={{ minWidth: 64, textAlign: 'right' }}>
                    {Currency.format(line.lineTotal)}
                  </span>
                </div>
              </div>
            ))}
          </Card>
        </FadeIn>
        {instructions && (
          <FadeIn index={3}>
            <Card>
              <div className="row">
                <NotebookPen size={iconSize.lg} color="var(--accent-text)" />
                <span className="t-card-title">Special Instructions</span>
              </div>
              <p className="t-secondary" style={{ marginTop: 6 }}>
                {instructions}
              </p>
            </Card>
          </FadeIn>
        )}
        <FadeIn index={4}>
          <Card>
            <BillSummary bill={bill} />
          </Card>
        </FadeIn>
        {offerNote && (
          <p className="row-top t-caption">
            <Tag size={iconSize.sm} /> {offerNote}
          </p>
        )}
        {pending.length > 0 && (
          <FadeIn index={5}>
            <LegalConsent pending={pending} ticked={ticked} onChange={tick} disabled={busy} />
          </FadeIn>
        )}
        <p className="row-top t-caption">
          <Store size={iconSize.sm} /> {delivery ? PAY_ON_DELIVERY.beforeOrdering : PAY_AT_COUNTER.beforeOrdering}
        </p>
        {legal.status != null && pending.length === 0 && <LegalLinks intro="Your order is placed under our" />}
      </div>
      <div className="bottom-bar">
        <div className="bottom-bar__inner">
          {!consented && (
            <p className="t-caption t-center" style={{ marginBottom: 8 }}>
              {pending.length === 1 ? 'Tick the box above to place your order.' : 'Tick both boxes above to place your order.'}
            </p>
          )}
          <Button block loading={busy} disabled={!consented} onClick={place} data-testid="place-order">
            Place Order · {Currency.format(bill.total)}
          </Button>
        </div>
      </div>
    </div>
  );
}
