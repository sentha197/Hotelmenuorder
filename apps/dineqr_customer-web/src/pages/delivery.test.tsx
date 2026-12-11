import { screen, waitFor, within } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import { PAY_ON_DELIVERY } from '../core/payAtCounter';
import type { LocationProvider, LocationReading } from '../services/locationService';
import { FakeApi } from '../test/fakeApi';
import { pathOf, renderApp } from '../test/render';

/** The phone's GPS: 1.2 km north of the restaurant. */
class Device implements LocationProvider {
  current(): Promise<LocationReading> {
    return Promise.resolve({ position: { latitude: 13.0935, longitude: 80.2707, accuracy: 8, capturedAt: new Date() } });
  }
}

function deliveryApi() {
  const api = new FakeApi();
  api.deliverySettings.enabled = true;
  return api;
}

/** Opens the delivery link, orders one Paneer Tikka and reaches checkout. */
async function atCheckout(api = deliveryApi()) {
  const rendered = renderApp('/delivery', { api, locationProvider: new Device() });
  const { user, router } = rendered;
  expect(await screen.findByText('Home delivery')).toBeInTheDocument();
  await user.click(await screen.findByTestId('start-ordering'));
  await waitFor(() => expect(pathOf(router)).toBe('/home'));
  await user.click((await screen.findAllByRole('button', { name: 'Add Paneer Tikka to cart' }))[0]!);
  await user.click(screen.getByRole('link', { name: 'Cart, 1' }));
  await user.click(await screen.findByTestId('proceed'));
  await waitFor(() => expect(pathOf(router)).toBe('/checkout'));
  return rendered;
}

async function fillAddress(user: Awaited<ReturnType<typeof atCheckout>>['user']) {
  const form = await screen.findByTestId('delivery-address');
  await user.type(within(form).getByLabelText('Your name'), 'Asha');
  await user.type(within(form).getByLabelText('Phone number'), '9876543210');
  await user.type(within(form).getByLabelText('Address'), '12 Lake Road, Mylapore');
  await user.click(within(form).getByRole('button', { name: /Use my location/ }));
}

describe('home delivery', () => {
  it('is refused while the restaurant does not deliver', async () => {
    renderApp('/delivery');
    expect(await screen.findByTestId('entry-error')).toBeInTheDocument();
  });

  it('asks where to deliver, and sends the address with the order', async () => {
    const { api, router, user } = await atCheckout();
    expect(screen.getByText(PAY_ON_DELIVERY.beforeOrdering)).toBeInTheDocument();

    // Nothing is sent without a full address and a pin.
    await user.click(screen.getByTestId('place-order'));
    expect(await screen.findAllByText('Enter your name.')).not.toHaveLength(0);
    expect(api.orders).toHaveLength(0);

    await fillAddress(user);
    await user.click(screen.getByTestId('place-order'));
    await waitFor(() => expect(pathOf(router)).toMatch(/^\/orders\/OD00001\/placed$/));
    const order = api.requests.find((r) => r.method === 'POST' && r.path === '/orders');
    expect(order?.body).toMatchObject({
      orderType: 'delivery',
      delivery: { name: 'Asha', phone: '9876543210', address: '12 Lake Road, Mylapore', latitude: 13.0935, longitude: 80.2707 },
    });
    expect(order?.auth).toMatch(/^Bearer guest--1-/);
  });

  it('tracks the delivery partner with the real position the server sent', async () => {
    const { api, router, user } = await atCheckout();
    await fillAddress(user);
    await user.click(screen.getByTestId('place-order'));
    await waitFor(() => expect(pathOf(router)).toMatch(/placed$/));

    api.moveDelivery('OD00001', {
      status: 'pickedUp',
      orderStatus: 'readyToServe',
      tracking: true,
      partner: { name: 'Ravi Kumar', profileImage: '', vehicleType: 'motorbike', vehicleNumber: 'TN 09 AB 1234', rating: 4.8, ratingCount: 31, phone: '+919000000001' },
      partnerLocation: { latitude: 13.088, longitude: 80.2707, accuracy: 6, speed: 7, heading: 0, recordedAt: new Date().toISOString(), stale: false },
      route: { distanceMeters: 620, etaSeconds: 180, source: 'estimate', leg: 'toCustomer' },
    });
    await router.navigate('/orders/OD00001/track');

    expect(await screen.findByTestId('delivery-headline')).toHaveTextContent('Your order is on the way!');
    expect(screen.getByRole('link', { name: 'Call Ravi Kumar' })).toHaveAttribute('href', 'tel:+919000000001');
    expect(screen.getByTestId('handover-code')).toHaveTextContent('4821');
    // No live connection in tests: the page says it reads every 20 seconds.
    expect(screen.getByTestId('live-badge')).toHaveTextContent('Updating every 20 s');
    expect(screen.getByLabelText('Arriving in about 3 min')).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Chat with Ravi Kumar' }));
    await user.type(await screen.findByLabelText('Message'), 'Gate 2 please');
    await user.click(screen.getByRole('button', { name: 'Send message' }));
    expect(await screen.findByText('Gate 2 please')).toBeInTheDocument();
    expect(api.deliveryMessages.get('OD00001')).toHaveLength(1);
  });

  it('lets the customer rate a finished delivery', async () => {
    const { api, router, user } = await atCheckout();
    await fillAddress(user);
    await user.click(screen.getByTestId('place-order'));
    await waitFor(() => expect(pathOf(router)).toMatch(/placed$/));
    api.moveDelivery('OD00001', { status: 'delivered', orderStatus: 'served', tracking: false, canRate: true, handoverCode: null, deliveredAt: new Date().toISOString() });
    await router.navigate('/orders/OD00001/track');

    expect(await screen.findByTestId('delivery-headline')).toHaveTextContent('Delivered');
    await user.click(screen.getByRole('button', { name: '4 stars' }));
    await user.click(screen.getByRole('button', { name: 'Send rating' }));
    expect(await screen.findByLabelText('4 out of 5 stars')).toBeInTheDocument();
    expect(api.tracking.get('OD00001')).toMatchObject({ rating: 4, canRate: false });
  });
});
