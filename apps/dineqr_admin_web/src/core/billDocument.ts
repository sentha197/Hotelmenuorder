import { invoiceStatusLabel, type Invoice } from './billing';
import { Currency } from './money';
import { Bills } from './pricing';
import { AppFormat } from './time';

/**
 * One bill reduced to the text that goes on paper. The thermal receipt and the
 * PDF are both drawn from it, so they always show the same figures as the
 * bill on screen (InvoiceView and BillSummary).
 */
export interface BillDocument {
  /** `Receipt`, `Test receipt` or `Bill`. */
  heading: string;
  status: string;
  restaurant: { name: string; address: string; contact: string; taxRegistration: string; footer: string };
  /** Bill no., Order, Table (or Type), Date. */
  facts: [label: string, value: string][];
  lines: { name: string; detail: string; quantity: number; unitPrice: string; amount: string }[];
  /** Subtotal down to Balance due; [strong] rows are set in bold. */
  summary: { label: string; value: string; strong?: boolean }[];
  payments: { label: string; detail: string; amount: string }[];
  notes: string[];
  billNumber: string;
}

/** Thrown when a bill has nothing to print (no items), so no blank receipt or PDF is made. */
export class EmptyBillError extends Error {
  constructor() {
    super('This bill has no items to print.');
  }
}

export function billDocument(invoice: Invoice): BillDocument {
  if (invoice.lines.length === 0) throw new EmptyBillError();
  const r = invoice.restaurant;
  const b = invoice.amounts;
  const paid = invoice.amountPaid;
  const refunded = invoice.amountRefunded;

  const summary: BillDocument['summary'] = [{ label: 'Subtotal', value: Currency.format(b.subtotal) }];
  for (const d of Bills.discountLines(b)) summary.push({ label: d.label, value: `- ${Currency.format(d.amount)}` });
  if (b.serviceCharge !== 0) summary.push({ label: Bills.serviceChargeLabel(b), value: Currency.format(b.serviceCharge) });
  summary.push({ label: Bills.taxLabel(b), value: Currency.format(b.tax) });
  summary.push({ label: 'Total', value: Currency.format(b.total), strong: true });
  if (paid !== 0) summary.push({ label: 'Paid', value: Currency.format(paid) });
  if (refunded !== 0) summary.push({ label: 'Refunded', value: `- ${Currency.format(refunded)}` });
  summary.push({ label: 'Balance due', value: Currency.format(invoice.outstanding), strong: true });

  const notes: string[] = [];
  if (invoice.isVoid) notes.push(`Void: the order was cancelled${invoice.voidReason ? ` (${invoice.voidReason})` : ''}.${invoice.refundDue ? ' A refund is due.' : ''}`);
  if (invoice.demoNotice) notes.push(invoice.demoNotice);

  return {
    heading: invoice.status === 'paid' ? (invoice.hasDemoPayments ? 'Test receipt' : 'Receipt') : 'Bill',
    status: invoiceStatusLabel[invoice.status],
    restaurant: {
      name: r.name || 'DineQR',
      address: r.address,
      contact: [r.phone, r.email].filter(Boolean).join(' · '),
      taxRegistration: r.taxRegistration,
      footer: r.footer,
    },
    facts: [
      ['Bill no.', invoice.billNumber],
      ['Order', AppFormat.orderNumber(invoice.orderId)],
      invoice.isTakeaway ? ['Type', 'Takeaway'] : ['Table', AppFormat.table(invoice.tableNumber)],
      ['Date', AppFormat.dateTime(invoice.createdAt)],
    ],
    lines: invoice.lines.map((line) => ({
      name: line.name,
      detail: line.options.join(' · '),
      quantity: line.quantity,
      unitPrice: Currency.format(line.unitPrice),
      amount: Currency.format(line.unitPrice * line.quantity),
    })),
    summary,
    payments: invoice.payments
      .filter((p) => p.status === 'succeeded')
      .map((p) => ({
        label: p.methodLabel,
        detail: [AppFormat.dateTime(p.updatedAt), ...(p.reference ? [`Ref ${p.reference}`] : []), ...(p.isSimulated ? ['Test payment'] : [])].join(' · '),
        amount: Currency.format(p.amount),
      })),
    notes,
    billNumber: invoice.billNumber,
  };
}

/** `DQ-2026-00066.pdf`: the bill number, made safe for a file name. */
export function billFileName(billNumber: string): string {
  const safe = billNumber.replace(/[^A-Za-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '');
  return `${safe || 'bill'}.pdf`;
}
