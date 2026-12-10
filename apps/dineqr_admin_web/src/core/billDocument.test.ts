import { describe, expect, it } from 'vitest';
import { Invoice } from './billing';
import { billDocument, billFileName, EmptyBillError } from './billDocument';

const invoice = (extra: object = {}) =>
  Invoice.fromJson({
    id: 'INV66', number: 'DQ-2026-00066', order: 'OD66', table: 5, createdAt: '2026-11-18T08:00:00Z',
    lines: [
      { itemId: 'paneer', name: 'Paneer Tikka', unitPrice: 24000, quantity: 2, options: ['Spicy'] },
      { itemId: 'naan', name: 'Butter Naan', unitPrice: 6000, quantity: 3 },
    ],
    amounts: { subtotal: 66000, discount: 6600, discounts: [{ kind: 'coupon', label: 'WELCOME10', amount: 6600 }], tax: 2970, total: 62370, taxRate: 500, taxName: 'GST' },
    restaurant: { name: 'Spice Garden', phone: '98400 00000', address: '12 MG Road', taxReg: '33ABCDE1234F1Z5', footer: 'Visit again' },
    payments: [{ id: 'P1', invoice: 'INV66', order: 'OD66', amount: 30000, method: 'cash', status: 'succeeded', provider: 'Counter', createdAt: '2026-11-18T08:10:00Z', updatedAt: '2026-11-18T08:10:00Z' }],
    ...extra,
  });

describe('bill document', () => {
  it('carries the bill as shown on screen', () => {
    const doc = billDocument(invoice());
    expect(doc.heading).toBe('Bill');
    expect(doc.facts).toEqual([
      ['Bill no.', 'DQ-2026-00066'],
      ['Order', '#OD66'],
      ['Table', '05'],
      ['Date', '18 Nov 2026, 1:30 PM'],
    ]);
    expect(doc.lines[0]).toMatchObject({ name: 'Paneer Tikka', detail: 'Spicy', quantity: 2, amount: '₹480' });
    expect(doc.summary.map((s) => s.label)).toEqual(['Subtotal', 'WELCOME10', 'GST (5%)', 'Total', 'Paid', 'Balance due']);
    expect(doc.summary.at(-1)).toEqual({ label: 'Balance due', value: '₹323.70', strong: true });
    expect(doc.payments).toHaveLength(1);
  });
  it('refuses a bill without items', () => {
    expect(() => billDocument(invoice({ lines: [] }))).toThrow(EmptyBillError);
  });
  it('names the file after the bill number', () => {
    expect(billFileName('DQ-2026-00066')).toBe('DQ-2026-00066.pdf');
    expect(billFileName('DQ/2026 #7')).toBe('DQ-2026-7.pdf');
    expect(billFileName('')).toBe('bill.pdf');
  });
});
