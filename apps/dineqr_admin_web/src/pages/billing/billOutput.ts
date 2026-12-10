import poppinsBoldUrl from '@/assets/fonts/Poppins-Bold.ttf?url';
import poppinsRegularUrl from '@/assets/fonts/Poppins-Regular.ttf?url';
import { billFileName, type BillDocument } from '@/core/billDocument';

/** Thermal roll widths, in millimetres. */
export type PaperWidth = 58 | 80;
export const paperWidths: readonly PaperWidth[] = [80, 58];

const WIDTH_KEY = 'dineqr.receiptPaperWidth';

/** The roll width this device last printed on (80 mm unless 58 mm was chosen). */
export function savedPaperWidth(): PaperWidth {
  try {
    return localStorage.getItem(WIDTH_KEY) === '58' ? 58 : 80;
  } catch {
    return 80;
  }
}

export function savePaperWidth(width: PaperWidth): void {
  try {
    localStorage.setItem(WIDTH_KEY, String(width));
  } catch {
    // Private mode: the choice lasts for this page only.
  }
}

const escape = (text: string) => text.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

/** The receipt as a standalone page sized for a [width] mm roll. */
export function receiptHtml(doc: BillDocument, width: PaperWidth): string {
  const narrow = width === 58;
  const r = doc.restaurant;
  const row = (label: string, value: string, strong = false) =>
    `<div class="row${strong ? ' strong' : ''}"><span>${escape(label)}</span><span class="num">${escape(value)}</span></div>`;
  return `<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>${escape(doc.billNumber)}</title>
<style>
  @page { margin: 0; }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  html, body { background: #fff; color: #000; }
  body {
    width: ${width}mm;
    padding: 3mm ${narrow ? 2 : 3}mm 6mm;
    font: ${narrow ? 10 : 11.5}px/1.35 'Segoe UI', Arial, Helvetica, sans-serif;
    -webkit-print-color-adjust: exact; print-color-adjust: exact;
    overflow-wrap: anywhere;
  }
  .center { text-align: center; }
  .name { font-size: ${narrow ? 13 : 15}px; font-weight: 700; }
  .small { font-size: ${narrow ? 9 : 10}px; }
  .heading { margin-top: 1.5mm; font-weight: 700; letter-spacing: .12em; text-transform: uppercase; }
  hr { border: 0; border-top: 1px dashed #000; margin: 2mm 0; }
  .row { display: flex; justify-content: space-between; gap: 2mm; }
  .row > span:first-child { min-width: 0; }
  .num { white-space: nowrap; text-align: right; font-variant-numeric: tabular-nums; }
  .strong { font-weight: 700; font-size: ${narrow ? 11 : 13}px; }
  .item { margin-bottom: 1.2mm; }
  .item .name-line { font-weight: 600; }
  .item .detail { font-size: ${narrow ? 9 : 10}px; }
  .note { margin-top: 1.5mm; font-size: ${narrow ? 9 : 10}px; }
  .footer { margin-top: 3mm; }
</style></head>
<body>
  <div class="center">
    <div class="name">${escape(r.name)}</div>
    ${r.address ? `<div class="small">${escape(r.address)}</div>` : ''}
    ${r.contact ? `<div class="small">${escape(r.contact)}</div>` : ''}
    ${r.taxRegistration ? `<div class="small">Tax reg: ${escape(r.taxRegistration)}</div>` : ''}
    <div class="heading">${escape(doc.heading)}</div>
    <div class="small">${escape(doc.status)}</div>
  </div>
  <hr>
  ${doc.facts.map(([k, v]) => row(k, v)).join('')}
  <hr>
  ${doc.lines
    .map(
      (l) => `<div class="item">
    <div class="name-line">${escape(l.name)}</div>
    ${l.detail ? `<div class="detail">${escape(l.detail)}</div>` : ''}
    ${row(`${l.quantity} x ${l.unitPrice}`, l.amount)}
  </div>`,
    )
    .join('')}
  <hr>
  ${doc.summary.map((s) => row(s.label, s.value, s.strong)).join('')}
  ${
    doc.payments.length
      ? `<hr>${doc.payments.map((p) => `${row(p.label, p.amount)}<div class="detail small">${escape(p.detail)}</div>`).join('')}`
      : ''
  }
  ${doc.notes.map((n) => `<div class="note">${escape(n)}</div>`).join('')}
  <div class="center footer">${escape(r.footer || 'Thank you!')}</div>
</body></html>`;
}

let printing = false;

/**
 * Prints the receipt straight from the current page: it is laid out in a
 * hidden frame and that frame's print dialog opens, so nothing navigates, no
 * tab opens and the dashboard around the bill is not printed.
 */
export function printReceipt(doc: BillDocument, width: PaperWidth): Promise<void> {
  if (printing) return Promise.resolve();
  printing = true;
  return new Promise<void>((resolve, reject) => {
    const frame = document.createElement('iframe');
    frame.setAttribute('aria-hidden', 'true');
    frame.tabIndex = -1;
    // Off screen but laid out at the roll width, so the height can be measured.
    Object.assign(frame.style, { position: 'fixed', left: '-10000px', top: '0', width: `${width}mm`, height: '10px', border: '0', visibility: 'hidden' });

    const cleanup = () => {
      printing = false;
      // Some browsers return from print() before the dialog closes; leave the frame a moment.
      setTimeout(() => frame.remove(), 1000);
    };

    frame.onload = () => {
      const win = frame.contentWindow;
      const page = frame.contentDocument;
      if (!win || !page) {
        cleanup();
        reject(new Error('The receipt could not be prepared for printing.'));
        return;
      }
      const print = () => {
        try {
          // One page exactly as long as the receipt, so the roll is not fed a blank A4 length.
          const heightMm = Math.ceil((page.documentElement.scrollHeight * 25.4) / 96) + 2;
          const style = page.createElement('style');
          style.textContent = `@page { size: ${width}mm ${heightMm}mm; margin: 0; }`;
          page.head.appendChild(style);
          win.focus();
          win.print();
          cleanup();
          resolve();
        } catch (error) {
          cleanup();
          reject(error instanceof Error ? error : new Error('Printing failed.'));
        }
      };
      // Wait for fonts so the measured height matches what prints.
      void (page.fonts?.ready ?? Promise.resolve()).then(print, print);
    };
    frame.srcdoc = receiptHtml(doc, width);
    document.body.appendChild(frame);
  });
}

// ---------------------------------------------------------------- PDF

async function fontBase64(url: string): Promise<string> {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`Font ${response.status}`);
  const bytes = new Uint8Array(await response.arrayBuffer());
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

/** Text the built-in PDF font (Latin-1 only) can show, if the brand font cannot be loaded. */
const latin = (text: string) => text.replaceAll('₹', 'Rs. ').replaceAll('·', '-').replace(/[^\x20-\xff]/g, '?');

/**
 * Builds an A5 PDF of the bill and downloads it as `<bill number>.pdf`,
 * without leaving the page.
 */
export async function downloadBillPdf(doc: BillDocument): Promise<void> {
  const { jsPDF } = await import('jspdf');
  const pdf = new jsPDF({ unit: 'mm', format: 'a5', orientation: 'portrait', compress: true });

  let family = 'helvetica';
  let clean = latin;
  try {
    const [regular, bold] = await Promise.all([fontBase64(poppinsRegularUrl), fontBase64(poppinsBoldUrl)]);
    pdf.addFileToVFS('Poppins-Regular.ttf', regular);
    pdf.addFont('Poppins-Regular.ttf', 'Poppins', 'normal');
    pdf.addFileToVFS('Poppins-Bold.ttf', bold);
    pdf.addFont('Poppins-Bold.ttf', 'Poppins', 'bold');
    family = 'Poppins';
    clean = (text: string) => text;
  } catch {
    // Offline or blocked: the built-in font still gives a complete bill.
  }

  const pageWidth = pdf.internal.pageSize.getWidth();
  const pageHeight = pdf.internal.pageSize.getHeight();
  const margin = 12;
  const right = pageWidth - margin;
  const inner = right - margin;
  const ink: [number, number, number] = [29, 20, 22];
  const faint: [number, number, number] = [110, 98, 100];
  const brand: [number, number, number] = [181, 18, 27];
  let y = 0;

  const font = (size: number, weight: 'normal' | 'bold' = 'normal', color = ink) => {
    pdf.setFont(family, weight);
    pdf.setFontSize(size);
    pdf.setTextColor(...color);
  };
  const lineHeight = () => (pdf.getFontSize() * 0.3528) * 1.35;
  const ensure = (needed: number) => {
    if (y + needed > pageHeight - margin) {
      pdf.addPage();
      y = margin;
    }
  };
  /** Wrapped text at [x]; returns the lines drawn. */
  const text = (value: string, x: number, maxWidth: number, align: 'left' | 'right' | 'center' = 'left') => {
    const lines = pdf.splitTextToSize(clean(value), maxWidth) as string[];
    for (const line of lines) {
      ensure(lineHeight());
      y += lineHeight();
      pdf.text(line, x, y - lineHeight() * 0.28, { align });
    }
    return lines.length;
  };
  const dashed = () => {
    ensure(5);
    y += 2.5;
    pdf.setDrawColor(200, 190, 191);
    pdf.setLineDashPattern([1, 1], 0);
    pdf.setLineWidth(0.2);
    pdf.line(margin, y, right, y);
    pdf.setLineDashPattern([], 0);
    y += 2.5;
  };
  /** Label on the left, amount on the right, the label wrapping before the amount. */
  const amountRow = (label: string, value: string, strong = false, color = ink) => {
    font(strong ? 10.5 : 9.5, strong ? 'bold' : 'normal', color);
    const valueWidth = pdf.getTextWidth(clean(value));
    const lines = pdf.splitTextToSize(clean(label), inner - valueWidth - 4) as string[];
    ensure(lineHeight() * lines.length);
    const top = y;
    for (const line of lines) {
      y += lineHeight();
      pdf.text(line, margin, y - lineHeight() * 0.28);
    }
    pdf.text(clean(value), right, top + lineHeight() - lineHeight() * 0.28, { align: 'right' });
  };

  // Brand band.
  pdf.setFillColor(...brand);
  pdf.rect(0, 0, pageWidth, 2.2, 'F');
  y = margin;

  // Restaurant on the left, the document kind on the right.
  const r = doc.restaurant;
  font(9, 'bold', brand);
  pdf.text(clean(doc.heading.toUpperCase()), right, y + 4, { align: 'right' });
  font(8, 'normal', faint);
  pdf.text(clean(doc.status), right, y + 8.5, { align: 'right' });
  const headWidth = inner - 38;
  font(15, 'bold');
  text(r.name, margin, headWidth);
  font(8.5, 'normal', faint);
  if (r.address) text(r.address, margin, headWidth);
  if (r.contact) text(r.contact, margin, headWidth);
  if (r.taxRegistration) text(`Tax registration: ${r.taxRegistration}`, margin, headWidth);
  y = Math.max(y, margin + 10) + 4;

  // Bill facts in a tinted box, two columns.
  const factRows = Math.ceil(doc.facts.length / 2);
  const boxHeight = factRows * 9 + 3;
  ensure(boxHeight);
  pdf.setFillColor(247, 242, 241);
  pdf.roundedRect(margin, y, inner, boxHeight, 2, 2, 'F');
  doc.facts.forEach(([label, value], i) => {
    const x = margin + 4 + (i % 2) * (inner / 2);
    const top = y + 5 + Math.floor(i / 2) * 9;
    font(7.5, 'normal', faint);
    pdf.text(clean(label), x, top);
    font(9.5, 'bold');
    const shown = pdf.splitTextToSize(clean(value), inner / 2 - 8) as string[];
    pdf.text(shown[0] ?? '', x, top + 4);
  });
  y += boxHeight + 3;

  // Items.
  font(7.5, 'bold', faint);
  ensure(6);
  y += 4;
  pdf.text('ITEM', margin, y);
  pdf.text('QTY', right - 42, y, { align: 'right' });
  pdf.text('PRICE', right - 22, y, { align: 'right' });
  pdf.text('AMOUNT', right, y, { align: 'right' });
  dashed();
  for (const line of doc.lines) {
    font(9.5, 'bold');
    const nameLines = pdf.splitTextToSize(clean(line.name), inner - 56) as string[];
    ensure(lineHeight() * nameLines.length + (line.detail ? 4 : 0) + 1.5);
    const top = y + lineHeight() - lineHeight() * 0.28;
    font(9.5, 'normal');
    pdf.text(String(line.quantity), right - 42, top, { align: 'right' });
    pdf.text(clean(line.unitPrice), right - 22, top, { align: 'right' });
    font(9.5, 'bold');
    pdf.text(clean(line.amount), right, top, { align: 'right' });
    for (const n of nameLines) {
      y += lineHeight();
      pdf.text(n, margin, y - lineHeight() * 0.28);
    }
    if (line.detail) {
      font(8, 'normal', faint);
      text(line.detail, margin, inner - 56);
    }
    y += 1.5;
  }
  dashed();

  // Totals.
  for (const s of doc.summary) {
    if (s.label === 'Total') dashed();
    amountRow(s.label, s.value, s.strong, s.label === 'Balance due' ? brand : ink);
    y += 0.8;
  }

  // Payments taken.
  if (doc.payments.length) {
    y += 3;
    font(8, 'bold', faint);
    ensure(6);
    y += 4;
    pdf.text('PAYMENTS', margin, y);
    y += 1;
    for (const p of doc.payments) {
      amountRow(p.label, p.amount);
      font(8, 'normal', faint);
      text(p.detail, margin, inner);
      y += 1;
    }
  }

  for (const note of doc.notes) {
    y += 2;
    font(8.5, 'normal', faint);
    text(note, margin, inner);
  }
  if (r.footer) {
    y += 5;
    font(9, 'normal', faint);
    text(r.footer, pageWidth / 2, inner, 'center');
  }

  // Page numbers when the bill runs over one page.
  const pages = pdf.getNumberOfPages();
  if (pages > 1) {
    for (let i = 1; i <= pages; i++) {
      pdf.setPage(i);
      font(7.5, 'normal', faint);
      pdf.text(clean(`${doc.billNumber} · ${i} / ${pages}`), right, pageHeight - 6, { align: 'right' });
    }
  }

  pdf.setProperties({ title: `${doc.heading} ${doc.billNumber}`, subject: r.name, creator: 'DineQR' });
  // jsPDF's save() downloads through a temporary link: no tab, no navigation.
  pdf.save(billFileName(doc.billNumber));
}
