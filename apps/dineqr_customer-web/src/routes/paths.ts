const id = (value: string) => encodeURIComponent(value);

/** Every in-app URL. Ordering URLs survive a page refresh. */
export const paths = {
  root: '/',
  scan: '/scan',
  /** The link printed on a table's code (also what the in-app scanner opens), with its card key. */
  table: (table: number, key?: string | null) => `/t/${table.toString().padStart(2, '0')}${key ? `?k=${encodeURIComponent(key)}` : ''}`,
  takeaway: '/takeaway',
  /** The restaurant's delivery link (`DINEQR:DELIVERY` in the apps' scanners). */
  delivery: '/delivery',
  /** The delivery partner's pages (sign in, offers, deliveries). */
  partner: '/partner',
  home: '/home',
  menu: '/menu',
  cart: '/cart',
  orders: '/orders',
  more: '/more',
  favorites: '/favorites',
  category: (categoryId: string) => `/menu?category=${id(categoryId)}`,
  dish: (itemId: string) => `/dish/${id(itemId)}`,
  checkout: '/checkout',
  orderPlaced: (orderId: string) => `/orders/${id(orderId)}/placed`,
  tracking: (orderId: string) => `/orders/${id(orderId)}/track`,
  orderDetails: (orderId: string) => `/orders/${id(orderId)}`,
  credits: '/credits',
  /** The restaurant's Terms & Conditions or Privacy Policy (readable without a session). */
  legal: (kind: 'terms' | 'privacy') => `/legal/${kind}`,
  /** DineQR's story page (the guest app itself starts at the scanner). */
  about: '/about',
} as const;

export const tabPaths = [paths.home, paths.menu, paths.cart, paths.orders, paths.more] as const;
