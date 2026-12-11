# Home delivery and live partner tracking

Customers order from the restaurant's delivery link or QR code. A delivery
partner is offered the order, picks it up and hands it over with the
customer's 4-digit code. The customer follows the partner on a map. The
partner's phone sends its real GPS position to the server, and the server
passes it on live.

This guide covers how the pieces fit, how to switch delivery on, and how to
deploy it.

## The pieces

| Who | Where | What it does |
| --- | --- | --- |
| Customer | Customer app (Flutter), customer web (`/delivery`) | Address with a map pin, cash on delivery, tracking screen (map, route, arrival time, partner card, timeline, call, chat, problem report, rating) |
| Partner | `apps/dineqr_delivery` (Android), customer web `/partner` | SMS sign-in, go online, offers with a countdown, pickup and handover steps, GPS sharing |
| Staff | Admin app (Flutter) and admin web: **Deliveries** | Live board and map, offer to a partner or auto-assign, take back, partners (verify, deactivate, add), history, settings, delivery QR code |
| Server | `backend/` | REST under `/api/v1/delivery-partners`, `/api/v1/delivery-tracking`, `/api/v1/orders/{id}/tracking` and `/api/v1/admin/delivery`; SignalR hub `/hubs/delivery-tracking` |

### How a delivery runs

1. **Order.** The customer opens `https://<customer site>/delivery`, or scans
   the delivery QR, which encodes the same link. They order and enter where
   to deliver. The server checks that the pin is within the delivery
   distance. Delivery orders use table number −1 internally.
2. **Offer.** With auto-assign on, the server offers the order to the nearest
   free, verified, online partner inside the search radius. If nobody
   accepts in time, it offers the order to the next partner. Staff can also
   offer it to a chosen partner (they get at least two minutes) or take it
   back before pickup. The board flags an order nobody accepted.
3. **Pickup.** The partner taps *Arrived at restaurant*. They can tap *Picked
   up* only once the kitchen has marked the order ready.
4. **Handover.** The partner taps *Arrived at customer*, then enters the
   customer's 4-digit code, which the customer sees on their tracking
   screen. If money is due, the partner records cash or UPI for exactly the
   amount due. It is saved as a bill payment under the partner's name, like
   a counter payment.

### Location

- Partners' phones send GPS readings over the hub, with REST as the
  fallback. Readings taken offline are sent once the phone reconnects.
- The server refuses readings that are:
  - older than 30 minutes, or more than 1 minute in the future;
  - less accurate than 150 m;
  - flagged by Android as coming from a mock-location app.
- The server tells each phone when to send the next reading: about every 4 s
  while moving on a delivery, 12 s when stopped, and 30 s while waiting for
  offers.
- Readings are kept for 30 days (`Delivery:LocationRetentionDays`).
- Customers see a position only while their own order is being delivered.
  Staff with *View deliveries* see every partner.
- Road routes come from the Google Routes API. The server recalculates one
  at most once a minute, or sooner when the partner leaves the route. It
  does not recalculate on every reading.
- Without a Routes key, arrival times are estimates from straight-line
  distance. The apps label them as estimates and draw a dashed line, not a
  road.
- A position older than 2 minutes is shown as "no GPS" rather than as live.

### Partner web vs Android app

The `/partner` page reads the GPS only while it is open with the screen on.
Browsers stop it in the background. The page keeps the screen awake while
the partner is online, where the browser allows it.

The Android app (`apps/dineqr_delivery`) keeps tracking with the screen off
through a foreground service with a visible notification. Partners who
deliver regularly should use the app.

## Switch it on

1. **Database.** Run [`backend/migration-scripts/DeliveryTracking.sql`](../backend/migration-scripts/DeliveryTracking.sql)
   on the production database (Neon) once.
   - It creates the ten delivery tables and records the migration
     `20261211101210_DeliveryTracking`. The two new permissions (*View
     deliveries*, *Manage deliveries*) are in the code: roles get them
     with the new server.
   - It is safe to run twice.
   - Do this before deploying the new server: the new server expects the
     tables to exist.
2. **Server settings.** On Render, set the following environment variables,
   then redeploy.

   | Variable | Needed for | Without it |
   | --- | --- | --- |
   | `Sms__Msg91__AuthKey` | Partner sign-in codes by SMS | Partners cannot sign in in production. In Development the code is written to the server log instead. |
   | `Sms__Msg91__TemplateId` | The MSG91 OTP template (DLT-approved) the code is sent with | Same as above |
   | `GoogleMaps__ServerKey` | Road routes and arrival times (Routes API) | Straight-line estimates, labelled as such |
   | `Cors__AllowedOrigins__0`, `__1`, … | The customer and admin web sites, if they are served from other hosts than the API | Browsers on those sites cannot call the API |

   - **MSG91.** The server calls MSG91's OTP API
     (`POST /api/v5/otp?template_id=…&mobile=…&otp=…`) with a code it
     generated itself, so it can check the code without MSG91. The template
     must have the OTP variable MSG91 fills in. Check the template's text
     in the MSG91 dashboard.
   - **Phone numbers.** Numbers without a country code are taken as Indian
     (`Delivery:DefaultCountryCode` = `91`).
   - **Sign-in limits.** A code lasts 5 minutes and allows 5 attempts. A
     number gets at most 6 codes an hour, 45 seconds apart.
3. **Restaurant settings.** In the admin app, go to **Deliveries ›
   Settings**:
   - Set the pickup location ("Use this device's location" works when you
     are at the restaurant).
   - Set the delivery distance, the partner search radius and the time
     partners have to accept an offer.
   - Set partner pay. Partners see it as their earning; it is not added to
     the customer's bill.
   - Switch on *Take delivery orders*, and *Offer orders to partners
     automatically* if you want auto-assign.
4. **Partners.** Partners can join in either of two ways:
   - They sign up themselves in the app or on `/partner`. They then wait
     under **Deliveries › Partners** until you tap *Verify*.
   - You add them there yourself.

   Only verified, active partners can go online.
5. **Share the delivery link.** **Deliveries › Settings** shows the delivery
   QR code and link. The QR holds the `https://<customer site>/delivery`
   link when the admin build knows the customer site
   (`DINEQR_WEB_URL` for Flutter, `VITE_DINEQR_WEB_URL` for the web);
   otherwise it holds the plain `DINEQR:DELIVERY`, which only the DineQR
   scanners read.

## Build settings

Google Maps keys are optional everywhere. Without one, the maps draw the
real positions to scale on a plain background, with a scale bar but no
streets.

| App | Setting | Google API | Restrict the key to |
| --- | --- | --- | --- |
| Customer web | `VITE_GOOGLE_MAPS_API_KEY` | Maps JavaScript API | HTTP referrer: the customer site |
| Admin web | `VITE_GOOGLE_MAPS_API_KEY` | Maps JavaScript API | HTTP referrer: the admin site |
| Delivery app, customer app (Flutter) | `--dart-define=GOOGLE_MAPS_API_KEY=…` | Maps SDK for Android | Android apps: package name and signing SHA-1 |
| Server | `GoogleMaps__ServerKey` | Routes API | The server's outgoing IP, or the API only |

Use a separate key for each row: a browser key is visible to anyone who
opens the page.

The root `Dockerfile` (the deployed site) builds both web apps with the
`VITE_GOOGLE_MAPS_API_KEY` build argument, empty by default. On Render, add
it as an environment variable of the service; Render passes those to the
Docker build. Since the deployed customer and admin sites are on the same
host, one browser key restricted to that host serves both.

Build the delivery app:

```
cd apps/dineqr_delivery
flutter build apk --release --dart-define=DINEQR_API_URL=https://<api host> \
  --dart-define=GOOGLE_MAPS_API_KEY=<Android key>
```

See [`apps/dineqr_delivery/README.md`](../apps/dineqr_delivery/README.md) for
running it locally and for its permissions.

### Partner sign-in in the browser

The partner's 30-day sign-in is kept in an HttpOnly cookie
(`dineqr_partner_refresh`, `SameSite=Strict`, path
`/api/v1/delivery-partners`). Page scripts never see it.

Browsers send such a cookie only when the page and the API are on the same
site. Either the API is served under the customer site, or both share a
parent domain such as `order.example.com` and `api.example.com`.

In the standard deployment the API serves the customer site itself (the
root `Dockerfile`), so `/partner` and the API are the same site and the
sign-in lasts its 30 days.

When they are not (for example, the customer site on one host and the API
on `onrender.com`), the `/partner` page still works. The partner then signs
in again with an SMS code once the short access token runs out, about every
hour. The Android app keeps its sign-in in the phone's secure storage and is
not affected.

## Limits and what has not been tested

- **Not tested live.** Nothing here has run against the real MSG91 API,
  the Google Routes API, the Maps JavaScript API or the Maps SDK, or on a
  real phone out on the road. The automated tests use fake servers and fake
  GPS. Do a full trial delivery after setting the keys:
  1. Partner signs in.
  2. Partner goes online.
  3. Customer orders.
  4. The order is offered.
  5. Partner picks up.
  6. Partner hands over with the code and cash.
- **No push notifications.** There is no Firebase project:
  - Partners get offers live while the app or page is open. The Android
    app also shows a local notification while it is in the background.
  - A partner who has fully closed the app sees new offers only when they
    open it again.
  - Customers see changes on the tracking screen while it is open.
- **No delivery fee.** Delivery uses the menu prices and taxes; nothing is
  added to the customer's bill.
- **One server instance.** Offers and their expiry are stored in the
  database: a background task sweeps them every 5 seconds. Partners' latest
  positions, the route cache and the live connections are held in the
  server's memory. Run a single API instance; Render's single web service
  does. Several instances would need a shared cache and a SignalR backplane.
- **Phone numbers are shown as they are.** No masked calling: the customer
  sees the partner's number while the order is on its way, and the partner
  sees the customer's once they have accepted the delivery.
