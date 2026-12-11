import { describe, expect, it } from 'vitest';
import { modulesFor } from '@/routes/modules';
import { permissionsOfRole, type StaffAccount } from './access';
import { DeliveryStatuses, isStale, settingsFromJson, settingsProblem, settingsToJson, staffDeliveryFromJson, staffPartnerFromJson } from './delivery';
import { DELIVERY_TABLE, Tables } from './orders';
import { deliveryCodeFor } from './qr';

const settings = settingsFromJson({
  enabled: true,
  pickupLatitude: 13.0827,
  pickupLongitude: 80.2707,
  maxDistance: 5000,
  autoAssign: true,
  assignmentRadius: 4000,
  offerTimeout: 45,
  partnerBasePay: 3000,
  partnerPerKm: 800,
  routesConfigured: false,
  smsConfigured: true,
});

describe('delivery settings', () => {
  it('round-trips what the server sends, without the read-only fields', () => {
    expect(settingsToJson(settings)).toEqual({
      enabled: true,
      pickupLatitude: 13.0827,
      pickupLongitude: 80.2707,
      maxDistance: 5000,
      autoAssign: true,
      assignmentRadius: 4000,
      offerTimeout: 45,
      partnerBasePay: 3000,
      partnerPerKm: 800,
    });
    expect(settings.routesConfigured).toBe(false);
  });

  it('refuses what the server would refuse', () => {
    expect(settingsProblem(settings)).toBeNull();
    expect(settingsProblem({ ...settings, pickupLatitude: null })).toMatch(/pickup location/);
    // Without a pickup point delivery may stay off.
    expect(settingsProblem({ ...settings, enabled: false, pickupLatitude: null, pickupLongitude: null })).toBeNull();
    expect(settingsProblem({ ...settings, maxDistance: 300 })).toMatch(/0\.5 and 50 km/);
    expect(settingsProblem({ ...settings, offerTimeout: 10 })).toMatch(/20 seconds/);
    expect(settingsProblem({ ...settings, partnerPerKm: -1 })).toMatch(/partner pay/);
  });
});

describe('the delivery board', () => {
  it('reads a delivery with its partner, position and road route', () => {
    const d = staffDeliveryFromJson({
      orderId: 'OD00042',
      status: 'onTheWay',
      orderStatus: 'readyToServe',
      placedAt: '2026-12-11T10:00:00Z',
      total: 25200,
      amountDue: 25200,
      destination: { name: 'Asha', latitude: 13.09, longitude: 80.27, address: '12 Lake Road', landmark: 'Temple' },
      customerPhone: '+919000000002',
      distanceMeters: 1200,
      partner: { id: '7', name: 'Ravi', vehicleType: 'scooter', online: true, verified: true, active: true },
      partnerLocation: { latitude: 13.085, longitude: 80.27, recordedAt: '2026-12-11T10:10:00Z', stale: false },
      route: { polyline: '_p~iF~ps|U_ulLnnqC', distanceMeters: 650, etaSeconds: 180, source: 'google', leg: 'toCustomer' },
      assignments: [{ id: '1', partnerId: '7', partnerName: 'Ravi', status: 'accepted', automatic: true, assignedBy: 'Automatic', assignedAt: '2026-12-11T10:02:00Z' }],
      history: [{ status: 'pickedUp', label: 'Picked up', by: 'Ravi', at: '2026-12-11T10:08:00Z', remarks: '' }],
      issues: 1,
      noPartner: false,
    });
    expect(d.partner?.vehicleType).toBe('scooter');
    expect(d.route?.points).toHaveLength(2);
    expect(d.assignments[0]?.automatic).toBe(true);
    expect(d.issues).toBe(1);
    expect(DeliveryStatuses.canReassign(d.status)).toBe(false);
    expect(isStale(d.partnerLocation!, new Date('2026-12-11T10:11:00Z').getTime())).toBe(false);
    expect(isStale(d.partnerLocation!, new Date('2026-12-11T10:13:00Z').getTime())).toBe(true);
  });

  it('tolerates a partner who never reported a position', () => {
    const p = staffPartnerFromJson({ partner: { id: '9', name: 'Meena', verified: false }, location: null, deliveredToday: 0 });
    expect(p.location).toBeNull();
    expect(p.partner.verified).toBe(false);
    expect(p.activeStatus).toBeNull();
  });

  it('lets staff reassign only before pickup', () => {
    expect(DeliveryStatuses.canReassign('assigned')).toBe(true);
    expect(DeliveryStatuses.canReassign('arrivedAtRestaurant')).toBe(true);
    expect(DeliveryStatuses.canReassign('pickedUp')).toBe(false);
  });
});

describe('delivery around the app', () => {
  const staff = (role: StaffAccount['role']): StaffAccount => ({ id: '1', name: 'Test', email: 't@example.com', role, roleTitle: null, createdAt: new Date(), isActive: true, lastLoginAt: null, customPermissions: null });

  it('gives roles the same delivery permissions as the server', () => {
    expect(permissionsOfRole('owner').has('manageDeliveries')).toBe(true);
    expect(permissionsOfRole('manager').has('manageDeliveries')).toBe(true);
    expect(permissionsOfRole('cashier').has('manageDeliveries')).toBe(true);
    expect(permissionsOfRole('kitchen').has('viewDeliveries')).toBe(true);
    expect(permissionsOfRole('kitchen').has('manageDeliveries')).toBe(false);
    expect(permissionsOfRole('waiter').has('viewDeliveries')).toBe(false);
    expect(permissionsOfRole('accountant').has('viewDeliveries')).toBe(false);
  });

  it('shows the Deliveries module only to roles that may see deliveries', () => {
    expect(modulesFor(staff('cashier')).map((m) => m.id)).toContain('deliveries');
    expect(modulesFor(staff('waiter')).map((m) => m.id)).not.toContain('deliveries');
  });

  it('names delivery orders and prints the delivery code', () => {
    expect(Tables.label(DELIVERY_TABLE)).toBe('Home delivery');
    expect(Tables.isDelivery(DELIVERY_TABLE)).toBe(true);
    expect(deliveryCodeFor('https://order.example.com/')).toBe('https://order.example.com/delivery');
    expect(deliveryCodeFor(null)).toBe('DINEQR:DELIVERY');
  });
});
