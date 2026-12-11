import { TAKEAWAY_TABLE } from './orders';

/**
 * What printed table codes hold (TableQrParser.codeFor): `DINEQR:TABLE:05:<key>`
 * and `DINEQR:TAKEAWAY`, or, with a web base, links to the DineQR customer
 * web app (`<base>/t/05?k=<key>`, `<base>/takeaway`) that a phone camera opens.
 *
 * `<key>` is the table's printed-card key from the server (`qrKey` on the
 * staff table list): the server starts a table session only for a guest who
 * has the card, not for anyone who knows the table number.
 */
export const TABLE_PREFIX = 'DINEQR:TABLE:';
export const TAKEAWAY_PAYLOAD = 'DINEQR:TAKEAWAY';
/** The restaurant's home delivery code (flyers, WhatsApp, social media). */
export const DELIVERY_PAYLOAD = 'DINEQR:DELIVERY';

const pad = (table: number) => String(table).padStart(2, '0');

export const payloadFor = (table: number, key?: string | null) =>
  table === TAKEAWAY_TABLE ? TAKEAWAY_PAYLOAD : `${TABLE_PREFIX}${pad(table)}${key ? `:${key}` : ''}`;

/** [value] as a web app address (scheme, host, port and path only), or null. */
export function webBaseFrom(value: string): string | null {
  let url: URL;
  try {
    url = new URL(value.trim());
  } catch {
    return null;
  }
  if (!url.host || (url.protocol !== 'http:' && url.protocol !== 'https:')) return null;
  return `${url.protocol}//${url.host}${url.pathname.replace(/\/+$/, '')}`;
}

/**
 * The web base for these settings (TableQrParser.webBaseFor): the given
 * address; else, in a production build, the host that serves the API (it
 * serves the customer web app too): the deployed API, or, for a build that
 * calls the API on its own origin (empty VITE_API_URL, as the Docker image
 * serves this app at /admin/), [siteOrigin]. Otherwise none (plain payloads,
 * which only the DineQR apps' own scanners read).
 */
export function webBaseFor(webDefine: string, apiUrl: string, production: boolean, productionApi: string, siteOrigin = ''): string | null {
  const given = webBaseFrom(webDefine);
  if (given) return given;
  if (!production) return null;
  if (apiUrl.trim() === '') return webBaseFrom(siteOrigin);
  const api = webBaseFrom(apiUrl);
  const deployed = webBaseFrom(productionApi);
  return api != null && api === deployed ? deployed : null;
}

/** The web app link for [table] (or takeaway), e.g. `https://site/t/05?k=<key>`. */
export function linkFor(table: number, base: string, key?: string | null): string {
  const root = base.replace(/\/+$/, '');
  if (table === TAKEAWAY_TABLE) return `${root}/takeaway`;
  return `${root}/t/${pad(table)}${key ? `?k=${encodeURIComponent(key)}` : ''}`;
}

export const codeFor = (table: number, base: string | null, key?: string | null) =>
  base == null ? payloadFor(table, key) : linkFor(table, base, key);

/** The delivery link (`<base>/delivery`), or the plain payload without a web base. */
export const deliveryCodeFor = (base: string | null) => (base == null ? DELIVERY_PAYLOAD : `${base.replace(/\/+$/, '')}/delivery`);
