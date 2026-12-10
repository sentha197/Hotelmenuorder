# DineQR API

The server both DineQR apps run on: ASP.NET Core (.NET 10) Web API, Entity
Framework Core 10 with Npgsql, and PostgreSQL. It owns every business rule
that matters for money and access:

- prices every order from its own menu, offers and tax settings;
- creates the bill with each order and records the payments staff take at
  the billing counter, and refunds (no online payment);
- authorises every staff request by the account's role, checked against the
  database on each request;
- pushes live change notifications (SignalR) to both apps.


```

backend/
  DineQR.sln
  src/DineQR.Api/
    Domain/          entities, enums, the role → permission matrix
    Data/            DbContext, migrations, seed import, owner bootstrap
    Contracts/       request/response shapes (match the Flutter models' JSON)
    Services/        auth, orders, billing (counter payments), menu, settings,
                     tables, staff, inventory, reports, live updates
    Endpoints/       the HTTP API (/api/v1/…)
    Infrastructure/  errors, JSON, JWT, start-up tasks
  tests/DineQR.Api.Tests/   unit tests + HTTP integration tests (throwaway DB)
```

## First-time setup

Requirements: .NET 10 SDK, PostgreSQL 17 (the `dineqr` database exists),
Flutter 3.44+ for the apps.

### 1. Secrets (never in the repository)

Local development uses .NET user secrets, stored in your Windows profile:

```powershell
cd backend/src/DineQR.Api
dotnet user-secrets set "ConnectionStrings:DefaultConnection" "Host=localhost;Port=5432;Database=dineqr;Username=postgres;Password=<password>"
dotnet user-secrets set "Jwt:SigningKey" "<at least 32 random bytes>"
dotnet user-secrets set "Bootstrap:OwnerEmail" "owner@dineqr.local"
dotnet user-secrets set "Bootstrap:OwnerPassword" "<strong password>"
dotnet user-secrets list
```

Production uses environment variables instead (`ConnectionStrings__DefaultConnection`,
`Jwt__SigningKey`, …); [`.env.example`](.env.example) lists them with
placeholders. The Flutter apps never see database credentials and never talk
to PostgreSQL: only the API does.

### 2. Back up, then migrate the database

The migrations are additive. The existing `users` table is adopted, not
recreated: it gains three nullable/defaulted sign-in columns (`last_login_at`,
`failed_login_count`, `locked_until`) and its rows are untouched. Take a
backup first anyway:

```powershell
$env:PGPASSWORD = "<password>"
& "C:\Program Files\PostgreSQL\17\bin\pg_dump.exe" -h localhost -U postgres -d dineqr -Fc -f "$env:USERPROFILE\dineqr-backups\dineqr-$(Get-Date -Format yyyyMMdd-HHmmss).dump"

cd backend
dotnet tool restore                       # dotnet-ef (local tool)
dotnet ef migrations script --idempotent --project src/DineQR.Api   # review the SQL
dotnet ef database update --project src/DineQR.Api -- --environment Development
```

Restore if ever needed: `pg_restore -h localhost -U postgres -d dineqr --clean <file>.dump`
(this replaces the current contents, so only do it deliberately).

**Without the .NET SDK** (for example on the machine that only has PostgreSQL,
or in the Supabase SQL editor), run the generated SQL instead. It is idempotent:
each step checks `__EFMigrationsHistory`, so running it twice changes nothing,
and EF treats the migration as applied afterwards.

```powershell
& "C:\Program Files\PostgreSQL\17\bin\psql.exe" -h localhost -U postgres -d dineqr -v ON_ERROR_STOP=1 -f backend\migration-scripts\AddUpiPayments.sql
```

`migration-scripts/AddUpiPayments.sql` covers the `AddUpiPayments` migration
(UPI payment settings and payment verification), for a database already at
`ParcelOrders`. Regenerate it, or script every migration, with
`dotnet ef migrations script --idempotent --project src/DineQR.Api`.

### 3. Run the API

```powershell
cd backend
dotnet run --project src/DineQR.Api        # http://0.0.0.0:5264 (all network interfaces)
```

On the first start in Development the API:

1. imports the initial catalogue (`Data/Seed/initial-catalog.json`: 4
   categories, 21 dishes with portions and add-ons, restaurant settings, 2
   offers, tables 1–30), **only into empty tables**, so restarts never
   duplicate or overwrite anything;
2. creates the first owner account from `Bootstrap:*` if no active owner
   exists. Every other staff account is created by the owner in the admin
   app (Staff module).

The catalogue file is exported from the data the offline demo used to
hard-code (`packages/dineqr_core/tool/export_seed_test.dart`). No orders,
bills, payments, inventory or other staff are seeded: those only come from
real use.

- Swagger UI: http://localhost:5264/swagger (Development only, or
  `OpenApi__Enabled=true`). Use **Authorize** with a token from
  `POST /api/v1/auth/login` or `POST /api/v1/guest/sessions`.
- Health: http://localhost:5264/health returns only `{"status":"Healthy"}`
  or `Unhealthy`, including a database check, never connection details.

## Running the apps against the API

Both apps choose their mode at build time:

| Build flag | Mode |
| --- | --- |
| `--dart-define=DINEQR_API_URL=<url>` | Backend mode (normal) |
| `--dart-define=DINEQR_MODE=demo` | Explicit offline demo (device-only sample data, labelled) |
| neither | Debug builds: the local API (below). Profile and release builds: the deployed API, `https://hotelmenuorder.onrender.com` |

The API address depends on where the app runs (`localhost` on a phone is
the phone itself):

| Where the app runs | `DINEQR_API_URL` |
| --- | --- |
| Android emulator | `http://10.0.2.2:5264` |
| Chrome / Windows on this computer | `http://localhost:5264` |
| Phone or tablet on the same Wi-Fi | `http://<this computer's LAN IP>:5264` (`ipconfig`) |
| iOS simulator (macOS) | `http://localhost:5264` |
| Production (Render) | `https://hotelmenuorder.onrender.com` (the release-build default) |

```powershell
cd apps/dineqr_customer
flutter run --dart-define=DINEQR_API_URL=http://10.0.2.2:5264

cd apps/dineqr_admin
flutter run --dart-define=DINEQR_API_URL=http://10.0.2.2:5264
```

VS Code: `.vscode/launch.json` has ready-made configurations (emulator,
Chrome, offline demo) for both apps.

Physical devices: the API listens on all interfaces (port 5264). Windows
Firewall must allow it once, on private networks only:

```powershell
New-NetFirewallRule -DisplayName "DineQR API (dev)" -Direction Inbound -Protocol TCP -LocalPort 5264 -Profile Private -Action Allow
```

Plain `http://` is allowed in **debug and profile** Android builds only
(`android/app/src/debug|profile/AndroidManifest.xml`). Release builds require
HTTPS, so test against a local HTTP API with `flutter run` (debug) or
`flutter build apk --debug`, and deploy the API behind HTTPS for release
builds. PostgreSQL is never exposed to the network.

Flutter web needs CORS. In Development any `localhost` origin is allowed;
in production list the web origins in `Cors:AllowedOrigins`.

## API reference

All paths are under `/api/v1`. Money is integer **paise** (`₹1 = 100`),
times are UTC ISO-8601, and errors are RFC 7807 problems with a stable
`code` (e.g. `tableUnavailable`, `takeawayUnavailable`, `priceChanged`,
`paymentInProgress`) and a `title` that is safe to show. Response shapes
match the Flutter models' `fromJson` in `packages/dineqr_core`; orders and
bills also carry `type` (`dineIn` or `takeaway`).

**Takeaway** orders are ordinary orders without a table: table number `0`
(real tables are 1–999), the same pricing, bill, kitchen workflow and
payments. The restaurant opens or closes takeaway in settings; while it is
closed, takeaway sessions and orders (guest or staff) are refused.

| Method and path | Who | Notes |
| --- | --- | --- |
| `POST /auth/login` | anyone | `{email, password}` → access token (15 min), refresh token, session end (8 h), staff profile and permissions. Generic errors; 5 failures lock the account for a minute; per-IP rate limit |
| `POST /auth/refresh` | anyone | Rotates the refresh token; reusing an old one ends the whole session |
| `POST /auth/logout` | anyone | Ends the session of the given refresh token |
| `GET /auth/me`, `POST /auth/password` | staff | Profile; change own password |
| `GET /settings`, `GET /menu`, `GET /tables`, `GET /tables/{n}` | public | Restaurant settings and the coupons usable today (`offers`), the guest menu with the special offers and combos live today (`promotions`, see Offers), table numbers and whether they take orders. Usage limits and counts are never sent to guests |
| `POST /guest/sessions` | public | `{qrPayload: "DINEQR:TABLE:05"}` → a guest token scoped to that table (4 h), `{guestToken, tableNumber, expiresAt, orderType}`; refused for unknown or inactive tables. `DINEQR:TAKEAWAY` (or `DINEQR:PARCEL`, its earlier name) starts a takeaway session (`tableNumber: 0`, `orderType: "takeaway"`) while takeaway is open, else `takeawayUnavailable`. With the dine-in Wi-Fi restriction on, a table's session is issued only from an authorised network (`403 networkNotAllowed`; see Dine-in Wi-Fi restriction) |
| `POST /guest/network-access` | guest | The app's own check: `{required, allowed}` when allowed or not required (restriction off, or takeaway left open), `403 networkNotAllowed` from any other network (the session is recorded as blocked until a request passes again) |
| `POST /guest/location-check` | guest | `{latitude, longitude, accuracy, mocked?, capturedAt?}` → `{required, allowed, radius, distance}` when the GPS ordering area does not apply or the position is inside it; `403` with `outsideRestaurantArea`, `locationRequired`, `locationInvalid`, `locationInaccurate`, `locationStale` or `mockLocation` otherwise (see GPS ordering area) |
| `GET /legal/documents`, `GET /legal/documents/{terms\|privacy}` | public | The published Terms & Conditions and Privacy Policy: `{kind, version, title, body, changeSummary, publishedAt}`, with `{{restaurant.name}}`, `{{restaurant.address}}`, `{{restaurant.phone}}` and `{{restaurant.email}}` filled in from the settings. `body` is simple Markdown (`## heading`, `- bullet`, `**bold**`). 404 when that kind is not published |
| `GET /guest/legal` | guest | `{canOrder, documents: [{kind, version, title, changeSummary, publishedAt, required, acceptedVersion, acceptedAt}]}`: what this guest session has accepted and still must (see Terms & Conditions and Privacy Policy) |
| `POST /guest/legal/acceptances` | guest | `{documents: [{kind, version}]}` records the guest's acceptance of each listed version (idempotent) and returns the status. Each must be the version published now (`409 legalVersionChanged` otherwise, so the app shows the new text) |
| `POST /orders` | guest | `{lines: [{itemId, quantity, options} or {comboId, quantity}], instructions, offerCode, idempotencyKey, expectedTotal, orderType}`. Priced by the server with its live special offers, combos and the coupon (see Offers); refused with `priceChanged` if the total differs from what the guest saw, and with `offerUnavailable` when a combo or coupon ended or ran out; replays return the original order. Each line returns its `discount`, `discountLabel` and `promotionId`, a combo line its `comboId` and `comboItems`, and the order its `discounts` breakdown. `orderType` (`dineIn` or `takeaway`, optional) must match the session (`orderTypeMismatch`); a takeaway order is refused with `takeawayUnavailable` once takeaway closes |
| `GET /orders`, `GET /bills` | guest | The session's own orders and bills |
| `GET /orders/{id}`, `GET /orders/{id}/bill`, `GET /bills/{id}` | own guest session, or staff with viewOrders / viewBills | |
| `POST /orders/{id}/feedback` | guest | Once, after the order is served |
| `GET /admin/menu` | staff | Every dish (archived too) and category, and every special offer and combo with its `limit` and `used` count |
| `PUT /admin/promotions/{id}`, `PATCH /admin/promotions/{id}`, `DELETE /admin/promotions/{id}` | manageOffers | Create/replace a special offer or combo (validated like the app; the usage count is kept), `{active}`, delete (orders keep their copy). Audited; guests' menus refresh at once |
| `PUT /admin/offers/{code}`, `PATCH /admin/offers/{code}`, `DELETE /admin/offers/{code}` | manageOffers | Create or update a coupon (the body's `code` may rename it; the usage count is kept), `{active}`, delete. Audited |
| `POST /admin/uploads/offer-images` | manageOffers | Multipart `file` → `{url}` for a special offer's or combo's picture, stored like dish photos |
| `PUT /admin/menu/items/{id}`, `PATCH /admin/menu/items/{id}` | manageMenu | Create/replace a dish (validated like the app); `{available}` / `{archived}` |
| `PUT /admin/menu/categories` | manageCategories | The category list; a category still used by any dish cannot be removed |
| `GET /admin/settings`, `PUT /admin/settings` | staff / manageSettings | Settings and every coupon (with `limit` and `used`). A save without `offers` (current apps) leaves the coupons alone; apps from before the Offers section save the whole list, and their saves keep each coupon's dates, limit and count. `takeaway` opens or closes takeaway; it is also served as `parcel` for apps from before the rename, `parcel` is accepted when `takeaway` is missing, and a save with neither keeps the current value. `methods` are the online options switched on (`upi`, `qr`, `card`, `netBanking`, `wallet`; anything else is refused). `paymentMode` is always served as `live` and ignored on save, except that a save carrying it (an app from before UPI and QR were separate) gets `qr` added wherever it has `upi`. `currency` (INR, USD, EUR, GBP, AED, SGD) is refused with `currencyLocked` once any bill exists. A save without either keeps the current value |
| `GET /admin/tables`, `PUT /admin/tables` | staff / manageTables | The table list. Removing a table with open orders or unpaid bills is refused. `server`: omitted keeps the assignment, `""` clears it |
| `GET /admin/servers` | viewTables | Staff who can serve tables |
| `GET /admin/orders?from=&to=&status=` | viewOrders | Orders in the range plus every open order |
| `POST /admin/orders` | createOrders | Staff/counter order for `tableNumber`, or `orderType: "takeaway"` with no table (table `0` from older apps means the same) |
| `POST /admin/orders/{id}/status` | manageKitchen / serveOrders / cancelOrders (by target) | Only the next stage, or `cancelled` with a reason (voids the bill; money already paid shows as a refund due) |
| `GET /admin/bills?from=&to=`, `GET /admin/bills/{id}` | viewBills | Bills in the range plus every unsettled one |
| `POST /admin/bills/{id}/payments` | collectPayments | `{amount, method, reference?, idempotencyKey, methodDetail?}`. A payment taken at the billing counter: `method` is `cash`, `card` or `upi` (the counter's own terminal/scanner); never above what is due; idempotent; always a real payment |
| `GET /admin/geofence`, `PUT /admin/geofence` | staff (read), manageSettings (save) | The GPS ordering area: `{enabled, latitude, longitude, radius, takeaway}` on save (radius 10–1000 m; a location is required to switch it on); the answer adds `restaurantId`, `restaurantName`, `configured`, `createdAt`, `updatedAt`, `updatedBy`. Audited and announced as a `settings` event. Guests see only `location: {enabled, radius, takeaway}` in `GET /settings`, never the coordinates |
| `GET /admin/legal/documents` | manageSettings or viewAuditLog | Every version of both documents (raw text), newest first, with its `status` (`draft`, `published`, `retired`), who wrote and published it, and how many guests accepted it (`acceptances`) |
| `POST /admin/legal/documents`, `PUT /admin/legal/documents/{id}`, `DELETE /admin/legal/documents/{id}` | manageSettings | `{kind, title, body, changeSummary, requiresReacceptance}` creates a draft (the next version number of its kind) or changes a draft; only a draft can be changed or deleted (`legalDocumentLocked`). Audited |
| `POST /admin/legal/documents/{id}/publish`, `POST /admin/legal/documents/{id}/unpublish` | manageSettings | Publishing a draft retires the version it replaces (one published version per kind, enforced by the database); a draft older than a published version is refused (`legalVersionOutdated`). The first version of a kind ever published always needs accepting. Unpublishing withdraws the kind until another version is published. Both audited and announced as a `settings` event |
| `GET /admin/legal/acceptances?kind=&version=&customer=&from=&to=&limit=` | manageSettings or viewAuditLog | The acceptance history, newest first (up to 1000): `{id, hotelId, customerId (the guest session), tableNumber (null for takeaway), kind, version, title, accepted, acceptedAt}` |
| `GET /admin/network-access`, `PUT /admin/network-access` | manageSettings | The dine-in Wi-Fi restriction: `{enabled, ssid, restrictTakeaway, networks: [{value, label}]}` (the full list on save). Entries are an address, a range (at most /24 IPv4, /48 IPv6) or a dynamic-DNS hostname; private, carrier-grade NAT and over-wide ranges are refused, and switching on needs a network. The answer adds `you`: the address the server sees for this request, where it came from, whether it is authorised, the proxy headers that came with it and whether they agree (`consistent`), and what to authorise for this device (`suggestedEntry`). Audited |
| `POST /admin/payments/{id}/refunds` | issueRefunds | Up to what is refundable on that payment, idempotent; recorded as returned at the counter. A payment taken through the retired online gateway is refused (`409 refundAtProvider`): refund it from the gateway's dashboard |
| `GET/POST /admin/staff`, `PATCH /admin/staff/{id}`, `POST /admin/staff/{id}/password` | manageStaff | Never returns hashes. You cannot change your own role or deactivate yourself; one active owner always remains; deactivation and password resets end that person's sessions. Only an owner can create or change an owner account, or reset an owner's password. `role` may be `custom` with a `roleTitle` of 2 to 30 characters (e.g. "Officer"): a custom role starts with no permissions and the owner grants them with `PUT …/access`. Sending the same `custom` role with a new `roleTitle` renames it and keeps its access |
| `PUT /admin/staff/{id}/access` | manageStaff, owner only | Body `{ "permissions": ["viewOrders", …] }` replaces what that person's role allows (`null` goes back to the role's defaults). Applies on their next request; a role change clears it. Not for yourself or another owner. The staff list shows `permissions` (what they can really do) and `customAccess` |
| `GET /admin/audit?from=&to=&action=&limit=` | viewAuditLog | Every privileged action, recorded in the same transaction as the change |
| `GET /admin/inventory`, `POST /admin/inventory`, `PUT /admin/inventory/{id}`, `POST /admin/inventory/{id}/adjustments` | manageInventory | Stock changes only through adjustments; running out marks linked dishes sold out (and restocking makes them available) when that setting is on |
| `GET /admin/reports/summary?from=YYYY-MM-DD&to=YYYY-MM-DD` | viewReports (money fields need viewFinancials) | Restaurant days, inclusive: orders, gross and net sales, discounts, service, taxes, billed, collected (successful payments only), refunds, outstanding, bill counts, failed payments, by method, daily, items |

The permission matrix (owner, manager, cashier, kitchen, waiter, accountant)
is in `Domain/Enums.cs` (`RolePermissions`) and mirrors the apps'
`StaffRole.permissions`. The apps only use it to shape their screens; the
server checks it on every request, against the account's **current** role
and active flag in the database.

## Offers

Three kinds, managed in the admin app's **Offers** section (permission
`manageOffers`: owners and managers by default):

- **Special offers**: a percentage (1–100%) or flat amount off each unit of
  chosen dishes, applied with no code. Percentages apply to the dish as
  ordered (add-ons included); a flat amount never exceeds the dish.
- **Combos**: 2 or more dishes (1–10 different ones, up to 10 of each) sold
  as one cart line for a fixed price that must be below what the dishes
  cost separately (their default portion, no add-ons). The kitchen sees the
  dishes; a combo can be ordered only while every dish can.
- **Coupons**: codes guests enter (percent with an optional cap, or flat;
  optional minimum order).

All three have an active switch, optional first and last days (restaurant
days, both included) and an optional usage limit (orders). Code:
`Services/Pricing.cs` (`OfferRules`, `Pricing.Apply`),
`Services/PromotionService.cs`, `Services/OrderService.cs`; the apps mirror
it in dineqr_core `OfferPricing`.

How an order is priced (the server decides; the apps only preview it and
send `expectedTotal`):

1. Every dish line at its full price makes the subtotal; a combo line's
   price is what its dishes cost separately.
2. Each dish line gets the best special offer live today that covers it
   (one per line; the first of equally good offers, by sort order then id,
   wins). Each combo line gets its combo's saving. Combo lines never get a
   special offer as well.
3. The coupon applies to what is left, and its minimum order is checked
   against that. One coupon per order.
4. Service charge and tax follow on the discounted amount, as before.

The order stores each line's saving (`order_lines.discount`,
`discount_label`, `promotion_id`), a combo's dishes
(`order_lines.combo_items`) and the breakdown (`orders.discounts`); the bill
copies the totals, and `DiscountPaise`/`DiscountLabel` stay the sum and a
single label for older apps and reports. Payments are checked against the
bill's discounted total, so paying the undiscounted amount is refused as an
overpayment.

Usage limits: placing an order takes one use of each promotion and coupon
it saved with, inside the order's transaction, with a guarded
`UPDATE … SET used_count = used_count + 1 WHERE used_count < usage_limit`.
That row lock makes concurrent orders take turns, so a limit is never
exceeded: an order that loses the race is refused with `offerUnavailable`
(or, priced after it, simply gets no saving). A replayed order uses
nothing again; a cancelled order gives its uses back. An offer that reaches
its limit disappears from every guest's menu at once (a `menu` or
`settings` live update).

One restaurant per deployment (see Known limitations), so there is no
tenant column: guests read only live offers, and every change needs a
signed-in staff member with `manageOffers`.

## Dine-in Wi-Fi restriction

With it on (Admin → Settings → Dine-in Wi-Fi restriction), guests at a
table can start a session, order, ask for the counter, rate and **start**
payments only from the restaurant's own internet connection. Code:
`Services/NetworkAccess.cs` (`NetworkAccessService`, `DineInNetworkFilter`),
`Services/AuthService.cs`; the apps' side is `DineInAccessController`
(dineqr_core) and `DineInLock` (both customer apps).

**How the server recognises the restaurant.** Not by the Wi-Fi name: no
browser can read it, an app needs location permission for it, and any
phone (or a request sent with curl) can claim any name. A guest on the
restaurant Wi-Fi reaches the internet through the restaurant's router, so
their requests arrive from the restaurant connection's **public address**;
on mobile data or another Wi-Fi they arrive from a different one. The
server compares the address each request comes from with the authorised
networks. Nothing the app sends about its network is used: no Wi-Fi name,
connection type, address or "connected" flag.

What is checked, on every request:

| Refused off the network (`403 networkNotAllowed`) | Never affected |
| --- | --- |
| `POST /guest/sessions` (a covered table), `POST /orders`, `POST /orders/{id}/feedback` | Reading one's own orders and their bills, staff (every admin endpoint, including recording counter payments), the public menu and settings |

So leaving the Wi-Fi never cancels an order or changes a bill; it only
stops the guest starting something new. A failed check records the session as `blocked` in
`guest_sessions`; the next request that passes (the app checks again on
resume, on every network change and every 30 s while locked or in use)
records it `active` again. The menu stays readable because it is public
(takeaway guests need it too); the apps lock the dine-in screens instead.
Takeaway is not covered unless "Include takeaway orders" is on.

**Setting it up.** On the restaurant Wi-Fi, open Admin → Settings → Dine-in
Wi-Fi restriction: "This device" shows the address the server sees. Then
check the same screen **on mobile data**: the two addresses must differ.
Add the restaurant one ("Add this network": the address for IPv4, its /64
for IPv6), add the IPv6 prefix too if the provider gives the restaurant
IPv6 (phones then reach the API over IPv6), switch it on and save. Test with
a guest phone on the Wi-Fi and on mobile data.

- **Dynamic address**: if the provider changes the restaurant's address,
  set up dynamic DNS on the router (most routers support it) and authorise
  the hostname (`cafe.ddns.net`) instead. The server resolves it every
  `Network:HostCacheSeconds` (60) and ignores private answers.
- **Secure gateway or VPN**: if guest Wi-Fi goes out through a VPN or
  gateway with a fixed exit address, authorise that exit address.
- **Refused entries**: private ranges (the server never sees them for a
  guest), carrier-grade NAT `100.64.0.0/10` (shared by many of the
  provider's customers, so it cannot identify the restaurant: ask the
  provider for a public address), and ranges wider than /24 (IPv4) or /48
  (IPv6).

**Where the address comes from** (`Network` in appsettings, environment
variables `Network__…`):

| Setting | Meaning |
| --- | --- |
| `ClientIpSource` | `RemoteAddress` (default): the connection's address. Behind a proxy that is the last `X-Forwarded-For` hop once `ASPNETCORE_FORWARDEDHEADERS_ENABLED=true` (the Dockerfile sets it): the hop the proxy itself appends, which a client cannot forge (tested). `Header`: the single value of `ClientIpHeader`, for an edge that always overwrites that header |
| `ClientIpHeader` | E.g. `CF-Connecting-IP`; only with `ClientIpSource=Header`. A missing header, several values or a list count as unknown |
| `AllowPrivateNetworks` | `false`; `true` only for a local test (phones reach a development API over the LAN). Set in `appsettings.Development.json` |
| `HostCacheSeconds` | How long a dynamic-DNS name's addresses are reused (60) |

An unknown address never passes, and the restriction cannot be switched on
while the server cannot see the saving device's address.

**Render: verify before relying on it.** Render does not document how it
forwards client addresses. Its staff have said the real client is the first
`X-Forwarded-For` entry, users have reported that Render only appends to a
value the client sent, and its Cloudflare edge reportedly adds
`CF-Connecting-IP`. With the default `RemoteAddress`, the API uses the last
hop, which a client cannot forge; but if Render adds more than one hop it
is a proxy's address, the same for every guest. The "This device" panel
shows it: if the address on Wi-Fi and on mobile data is the same, or the
panel warns that a proxy header names a different address, **do not switch
the restriction on**. In that case, if `CF-Connecting-IP` shows the right
addresses, set `Network__ClientIpSource=Header` and
`Network__ClientIpHeader=CF-Connecting-IP`, then confirm that a forged value
is replaced:

```bash
# From a phone on mobile data (or any computer that is not on the restaurant
# network): the address shown must be your own, not 203.0.113.7.
curl -s -H "CF-Connecting-IP: 203.0.113.7" -H "X-Forwarded-For: 203.0.113.7" \
  -H "Authorization: Bearer <owner token>" \
  https://hotelmenuorder.onrender.com/api/v1/admin/network-access
```

**Limits** (inherent in checking addresses; no app or server can do
better without a captive portal or the restaurant's own gateway signing
requests):

- It proves "same internet connection as the restaurant", not "joined this
  Wi-Fi". Anyone sharing that connection passes: a staff network on the same
  line, or a neighbour who knows the Wi-Fi password. Use a separate guest
  network with its own password if that matters.
- A guest using a VPN, iCloud Private Relay or a data-saver proxy arrives
  from that service's address and is refused even on the Wi-Fi.
- One restaurant per deployment (see Known limitations): the configuration
  and `guest_sessions` belong to the settings row (`settings_id`), and a
  session from another deployment is refused because its token is signed
  with another key.

## GPS ordering area (geofence)

An optional second restriction, independent of the dine-in Wi-Fi one (which
is unchanged): guests may place an order only from within a radius of the
restaurant's location. The owner sets it in the admin app (Settings → GPS
Location & Ordering Restrictions): a pin on Google Maps (or coordinates, or
"use this device's location"), a radius of 20, 30, 50 or 100 m or a custom
10–1000 m, the switch, and whether takeaway is included.

- **Enforced on the server.** Every guest `POST /orders` carries the
  device's position (`location`), and `GeofenceService` measures the
  great-circle (Haversine) distance to the restaurant itself; the app's own
  check is never trusted. Refusals are `403` with a code: `locationRequired`
  (no position: permission refused or GPS off), `locationInvalid`
  (coordinates out of range, 0,0), `locationInaccurate` (no accuracy, or
  worse than 100 m), `locationStale` (measured more than 2 minutes ago, or in
  the future), `mockLocation` (Android reports a mock-location app), and
  `outsideRestaurantArea` ("You are outside the restaurant's permitted
  location..."). Up to 20 m of the device's stated accuracy is allowed for,
  so a guest at the edge with a fair reading is not refused.
- **Both restrictions.** The Wi-Fi check (`DineInNetworkFilter`) runs first,
  unchanged; then the order checks the Terms acceptance and the GPS area.
  With both on, an order must pass both. Staff orders and payments for
  orders already placed are not affected.
- **The restaurant of the QR code.** The area is looked up from the guest
  session's own `settings_id` (recorded when the scanned code started the
  session), so an order is measured against the restaurant whose code was
  scanned.
- **Privacy.** Positions are checked and discarded: never stored or logged.
  Guests learn only whether the area is on and its radius.
- **Apps.** The customer apps (Flutter, via Geolocator; the web app, via the
  browser) ask for location only while the area covers the session, check
  when the session starts, when the app resumes and right before an order,
  and lock ordering with the reason until the server accepts the position.
- **Limits.** A position comes from the guest's device, so a determined
  guest can fake one (browsers cannot report mock locations at all); the
  Wi-Fi restriction is the stronger check, and the two together are harder
  to get around than either. Phones are often 10–30 m off indoors: prefer
  30–50 m over 20 m.

## Terms & Conditions and Privacy Policy

Staff write both documents in the admin app (Terms & Privacy); the apps
never hold a copy of the text. Guests have no accounts, so the **customer
is the guest session** (one per QR scan, kept while the guest rescans the
same table, about 4 hours) and the **hotel is the settings row** (one
restaurant per deployment).

- **Versions.** Each kind has numbered versions. A draft can be edited or
  deleted; publishing it retires the previous version; published text is
  never changed (it is what guests accepted). Unpublishing withdraws the
  kind until a new version is published.
- **Accepting.** Before a guest's first order in a session the apps show an
  unticked checkbox per published document ("I have read and accept the
  Terms & Conditions", "I have read and acknowledge the Privacy Policy"),
  each with a link to the full text, and send `POST /guest/legal/acceptances`
  with the versions shown. Each document gets its own record (session,
  table, kind, version, time).
- **Enforced by the server.** Every guest `POST /orders` checks it and
  refuses with `409 legalAcceptanceRequired` (naming the missing documents)
  until the published versions are accepted, so no client, script or older
  app can skip it. Staff-entered orders are not affected. Payments belong to
  orders, so they need no separate check.
- **Updates.** A version published as a *material change*
  (`requiresReacceptance`, the default) must be accepted again by guests
  who accepted an earlier one, before their next order. A minor change
  (wording only) does not ask them again; new guests always accept the
  version published now. The same rule applies to the Privacy Policy, where
  the guest acknowledges the notice: ask again only when the change affects
  how their information is used.
- **Default text.** `Data/Seed/legal/terms.md` and `privacy.md` describe what
  the app actually does (no accounts, no location, no cookies or tracking,
  what is kept on the device, the Wi-Fi check without storing IP addresses,
  what the payment provider receives). Change them in the admin app if your
  set-up differs, and have them reviewed for your restaurant and
  jurisdiction.

## Live updates

SignalR hub `/hubs/events` (token in the `access_token` query parameter).
Connections join `staff` (signed-in staff), `guest:{session}` (one guest's
table session) and `all`. Events only say what changed (`orders`, `bills`,
`menu`, `settings`, `tables`, `inventory`, `staff`); the apps then re-read
the data through the REST API, so every permission check still applies and
nothing private is broadcast. After a reconnect the apps re-read everything,
and while the connection is down they refresh every 30 seconds.

This works while an app is open. Notifications for closed apps would need
push notifications (FCM/APNs), which are not set up.

## Payments: at the billing counter

DineQR takes **no payment online**. Guests order through the app (no
payment step, nothing blocks the kitchen) and pay at the restaurant's
billing counter. There is no gateway, webhook, UPI flow or payment
simulator: `BillingService` keeps only

- bills: created with each order (`GET /orders/{id}/bill` for the guest's
  own order or staff, `GET /admin/bills`);
- **counter payments** (`POST /admin/bills/{id}/payments`, permission
  `collectPayments`): cash, card or UPI taken on the counter's own
  terminal/scanner, recorded by staff as successful, in one payment or
  several, never above what is due, idempotent and audited;
- **refunds** (`POST /admin/payments/{id}/refunds`, `issueRefunds`),
  recorded as returned at the counter.

**History is kept.** Nothing was dropped: `payments`, `refunds`, the UPI
settings columns, `invoices.counter_request*` and the stored UPI QR images
all remain. Payments made while online payment existed (provider
`Cashfree`, `UPI direct`, `Simulator`) still count toward what was paid
and still appear in bills and reports. UPI-direct and simulator payments can
still be refunded (recorded); Cashfree payments are refunded from Cashfree's
dashboard (`409 refundAtProvider`).

The `RetireOnlinePayments` migration (data only, no schema change) switches
off the old online options, closes online payments still pending as
`cancelled` (with a reason telling the cashier to collect at the counter,
and to record it with the UPI reference if the guest had in fact paid), and
clears guests' old "pay at the counter" notices. Production applies it with
`migration-scripts/RetireOnlinePayments.sql` (idempotent).

## Receipts and printing

Receipts are built in the apps (`dineqr_design_system`: PDF for 80 mm, A5
and A4, share and the platform print dialog) from bills read from the API,
so printing never creates a second bill or payment. ESC/POS bytes for
thermal printers are generated (`EscPosReceipt`); no printer driver plugin
is included.

## Database

Tables (snake_case): `users` (adopted), `refresh_tokens`,
`restaurant_settings` (one row), `authorized_networks` and `guest_sessions`
(the dine-in Wi-Fi restriction), `discount_offers` (coupons), `promotions`
and `promotion_items` (special offers and combos), `menu_categories`,
`menu_items`, `menu_item_portions`, `menu_item_add_ons`,
`restaurant_tables`, `orders`, `order_lines`, `order_status_history`,
`invoices`, `payments`, `refunds`, `audit_logs`, `inventory_items`,
`stock_movements`, plus sequences for order (`OD12345`), bill, payment,
refund and stock ids.

- Money columns are `numeric(14,2)` rupees (exact); the code works in integer
  paise.
- UPI to the restaurant (migration `AddUpiPayments`): `restaurant_settings`
  gains `upi_enabled`, `upi_id`, `upi_payee_name`, `upi_qr_image` and
  `upi_verification_mode` (all defaulted, so existing rows stay valid and a
  running older API keeps working), and `payments` gains `claimed_at` plus a
  partial unique index on `reference` for confirmed UPI payments. Payments,
  amounts, statuses and timestamps use the existing `payments` table.
- Takeaway orders and their bills have `table_number = 0` (no table; there
  is no foreign key from orders to tables, so past orders keep their table
  number). The takeaway switch is `restaurant_settings.parcel_orders_enabled`
  (`TakeawayOrdersEnabled` in the code): the column keeps its name from
  before the rename, so the rename needed no migration and a deploy never
  runs an API version against a column it does not know.
- Orders and bills store their own pricing snapshot, so menu changes never
  alter history. Order lines keep the chosen portion, spice and add-ons.
- Dine-in Wi-Fi restriction (migration `WifiRestriction`):
  `restaurant_settings` gains `wifi_restriction_enabled`, `wifi_ssid` and
  `wifi_restrict_takeaway` (off by default); `authorized_networks` (id,
  `settings_id` → `restaurant_settings`, `value` unique per restaurant,
  `label`, who added it and when); `guest_sessions` (the guest token's `sid`
  as id, `settings_id` → `restaurant_settings`, `table_number` →
  `restaurant_tables`, null for takeaway or a removed table, `status`
  `active`/`blocked`, `created_at`, `expires_at`, `verified_at`,
  `status_changed_at`; indexed on expiry and table/status). Guests' IP
  addresses are not stored.
- GPS ordering area (migration `GeofenceRestriction`): `restaurant_geofences`
  (id, `settings_id` → `restaurant_settings`, unique: one area per
  restaurant, `latitude` and `longitude` (checked ranges), `radius_meters`
  (10–1000), `enabled`, `apply_to_takeaway`, `created_at`, `updated_at`,
  `updated_by_name`). Guests' positions are not stored.
- Terms & Conditions and Privacy Policy (migration `LegalDocuments`):
  `legal_documents` (id, `settings_id` → `restaurant_settings`, `kind`
  `terms`/`privacy`, `version` unique per kind, `title`, `body`,
  `change_summary`, `requires_reacceptance`, `status`
  `draft`/`published`/`retired` with at most one `published` per kind
  (partial unique index), who created, edited and published it and when,
  `retired_at`); `legal_acceptances` (id, `settings_id` (the hotel),
  `guest_session_id` → `guest_sessions` (the customer), `table_number`
  (null for takeaway), `document_id` → `legal_documents`, `kind`, `version`,
  `accepted`, `accepted_at`; unique per session and document). Neither a
  session nor a document version can be deleted while an acceptance refers
  to it, and published text is never edited, so each record shows exactly
  what was accepted. On start-up the API publishes version 1 of each kind
  from `Data/Seed/legal/*.md` when that kind has no version yet.
- Offers (migration `Promotions`): `promotions` (id, kind `special`/`combo`,
  title, description, image, `starts_on`/`ends_on` dates, `is_active`,
  `usage_limit`, `used_count`, `discount_type`/`discount_value` for special
  offers, `combo_price` for combos) and `promotion_items` (dish and quantity;
  a foreign key to `menu_items`, which are archived, never deleted).
  `discount_offers` gains `starts_on`, `ends_on`, `usage_limit` and
  `used_count`. `order_lines` gains `combo_id`, `combo_items` (jsonb),
  `discount`, `discount_label` and `promotion_id`; `orders` gains
  `discounts` (jsonb). Every new column is nullable or defaulted, so
  existing orders read as before and the previous API keeps working.
- Unique idempotency keys on orders, payments and refunds; optimistic
  concurrency (`xmin`) on orders and bills; check constraints on amounts,
  quantities, seats and table numbers.
- Timestamps are `timestamptz` (UTC). Reports use the restaurant's UTC
  offset from settings for business days.

New migration: `dotnet ef migrations add <Name> --project src/DineQR.Api --output-dir Data/Migrations -- --environment Development`.
Review it (and back up) before `dotnet ef database update`.

## Tests

```powershell
cd backend
# once: a connection string for a THROWAWAY database (name must contain "test")
dotnet user-secrets set "ConnectionStrings:Tests" "Host=localhost;Port=5432;Database=dineqr_tests;Username=postgres;Password=<password>" --project tests/DineQR.Api.Tests
dotnet test
```

The fixture creates `dineqr_tests`, migrates and seeds it, runs the API in a
`Testing` environment (which never loads the API's user secrets, so it
cannot reach the real database) and drops the database afterwards. The tests
cover pricing and rounding, offers, server-side order pricing, idempotent
replays, price-change refusal, sold-out dishes and inactive tables, guest
isolation, the status workflow per role, cancellation voiding the bill,
ordering with no payment step and the kitchen serving unpaid orders, the
retired online-payment routes answering 404, counter payments (cash, card or
UPI only), refunds and their limits, report figures, sign-in, refresh rotation and reuse detection, lockout,
immediate effect of deactivation, the last-owner rule, table assignments,
stock-driven sold-out dishes, takeaway (the switch and its legacy
`parcel` key, takeaway and legacy codes, the whole workflow from order to
payment, the order type check, idempotent replays, counter takeaway orders,
and dine-in alongside it), and counter billing (`CounterBillingTests`: card
numbers refused, a split bill settled once, concurrent attempts on one bill
never overpaying it, the currency lock, and payments from before online
payment was retired still counting and refunding).

Flutter side (`packages/dineqr_core/test/api_test.dart`): the HTTP client,
token renewal, request shapes (dishes and options, never prices), error
mapping, and guests never fetching a bill list.
`test/live_api_e2e_test.dart` runs the customer and staff wiring against a
running API (an order reaching staff, a status change reaching both apps live,
and the bill settled at the counter); start the API against a throwaway database first:

```powershell
# terminal 1: API on port 5265 with a throwaway database (create it first)
$env:ASPNETCORE_ENVIRONMENT="Testing"; $env:ASPNETCORE_URLS="http://localhost:5265"
$env:ConnectionStrings__DefaultConnection="Host=localhost;Database=dineqr_e2e_test;Username=postgres;Password=<password>"
$env:Jwt__SigningKey="<32+ bytes>"; $env:Database__MigrateOnStartup="true"; $env:Seed__InitialCatalog="true"
$env:Bootstrap__OwnerEmail="owner@e2e.local"; $env:Bootstrap__OwnerPassword="<password>"
dotnet run --project src/DineQR.Api --no-launch-profile

# terminal 2
cd packages/dineqr_core
flutter test test/live_api_e2e_test.dart --dart-define=DINEQR_E2E_API_URL=http://localhost:5265 --dart-define=DINEQR_E2E_OWNER_EMAIL=owner@e2e.local --dart-define=DINEQR_E2E_OWNER_PASSWORD=<password>
```

## Deploying on Render with Supabase

The API runs on Render as a Docker web service built from the root
`Dockerfile`, at `https://hotelmenuorder.onrender.com`, on a Supabase
PostgreSQL database (moved from Neon in December 2026). The image listens on port 10000 and trusts Render's
`X-Forwarded-Proto`/`X-Forwarded-For`, so the API sees `https` and each
caller's own address. Set these in the Render service's **Environment**
(never in the repository):

| Variable | Value |
| --- | --- |
| `ConnectionStrings__DefaultConnection` | Supabase's **session pooler** in Npgsql form: `Host=aws-1-ap-south-1.pooler.supabase.com;Port=5432;Database=postgres;Username=postgres.<project-ref>;Password=<password>;SSL Mode=Require;Maximum Pool Size=10`. Not the `postgresql://` link (Npgsql cannot read it; the API crashes at start), not `SSL Mode=VerifyFull` (Supabase's certificate authority is not in the system store, so the SSL handshake fails), and not the direct `db.<project-ref>.supabase.co` host (IPv6 only, which Render cannot reach). The password goes in as typed: no URL encoding in this form. The pool size stays under the free plan's session pooler limit. |
| `Jwt__SigningKey` | At least 32 random bytes, e.g. base64 of 48 random bytes |
| `ImageStorage__PublicBaseUrl` | `https://hotelmenuorder.onrender.com` |
| `ASPNETCORE_ENVIRONMENT` | `Production` |
| `Bootstrap__OwnerEmail`, `Bootstrap__OwnerPassword` | Only until the first owner exists, then remove |

Everything else defaults correctly from `appsettings.json` (JWT issuer,
audience and lifetimes, `Database:MigrateOnStartup=false`,
`Seed:InitialCatalog=false`,
`OpenApi:Enabled=false`). Do not set `ASPNETCORE_URLS` on Render. Set the
service's **Health Check Path** to `/health`.

Apply migrations from your computer after reviewing them, with the Supabase
connection string in this terminal only:

```powershell
cd backend
dotnet tool restore
$env:ConnectionStrings__DefaultConnection = "<Supabase connection string>"
dotnet ef migrations list --project src/DineQR.Api     # pending ones are marked
dotnet ef migrations script --idempotent --project src/DineQR.Api
dotnet ef database update --project src/DineQR.Api
Remove-Item Env:ConnectionStrings__DefaultConnection
```

The `PaymentModes` migration (payment mode and currency on the settings,
currency and method detail on payments, the counter request on bills) must
be applied **before** deploying the API that uses it. The previous API
works with it applied: every new column has a default (`demo`, `INR`).
After the deploy, guests see the demo payment options at once, since demo
is the default mode.

The `GatewayPayments` migration (`expires_at` and `provider_payment_id` on
payments, two indexes) is history now: online payment was retired. It is
still part of the chain, so apply it like the others.

The `RetireOnlinePayments` migration changes data only (see Payments): apply
`migration-scripts/RetireOnlinePayments.sql` (idempotent, from
`SeparateUpiAndQr`) **before or with** deploying the API that removed online
payment. Old installed apps then find no online option to offer. Remove any
`Payments__*` environment variables from Render: nothing reads them.

The `Promotions` migration (offers, combos, coupon dates and limits, and
the discount breakdown on orders) must be applied **before** deploying the
API that uses it; `migration-scripts/Promotions.sql` does it (idempotent,
from `StaffRoleTitle`, so `StaffCustomAccess.sql` goes first). The previous
API works with it applied. Apps from before it keep working against the new
API (they ignore the new fields, and their settings saves keep each
coupon's dates and limit) with one exception: they do not know special
offers, so the total they expect for a dish on offer is too high and the
server refuses the order with `priceChanged`. Update the customer and admin
apps before creating the first special offer.

The `WifiRestriction` migration (`restaurant_settings.wifi_*`, the
`authorized_networks` and `guest_sessions` tables) must be applied **before**
deploying the API that uses it; `migration-scripts/WifiRestriction.sql`
does it (idempotent, from `Promotions`, so `Promotions.sql` goes first). It
adds the restriction switched **off**, so nothing changes until an owner
sets it up. Apps from before it keep working while it is off; once it is on,
older customer apps cannot show why they are refused (they see a failed
order), so update them first.

The `LegalDocuments` migration (the `legal_documents` and
`legal_acceptances` tables) must be applied **before** deploying the API
that uses it; `migration-scripts/LegalDocuments.sql` does it (idempotent,
from `WifiRestriction`, so `WifiRestriction.sql` goes first). On its first
start the new API publishes the default Terms & Conditions and Privacy
Policy (version 1), and from then on **every guest order needs them
accepted** (`409 legalAcceptanceRequired`). Customer apps from before it
cannot ask for that, so their orders are refused: deploy the web app with
the API (the image does) and update the mobile customer app first. Read
the default texts and adapt them in the admin app (Terms & Privacy) before
going live; have them reviewed for your restaurant.

The `GeofenceRestriction` migration (the `restaurant_geofences` table) must
be applied **before** deploying the API that uses it;
`migration-scripts/GeofenceRestriction.sql` does it (idempotent, from
`LegalDocuments`, so `LegalDocuments.sql` goes first). Nothing changes until
an owner sets a location and switches the area on. Customer apps from
before it cannot send a position, so update them (the web app ships with
the API) before switching it on. A restaurant whose Privacy Policy was
published before this feature should publish a new version describing the
location check (the default text in `Data/Seed/legal/privacy.md` does).

The `SeparateUpiAndQr` migration changes data only: every restaurant that
offered "UPI and QR Payment" (`upi`) gets `qr` too, and payments the removed
simulator left pending are closed as failed (no money moved). Apply it with
`migration-scripts/SeparateUpiAndQr.sql` (idempotent, from
`GeofenceRestriction`) **before** deploying this API, then update the admin
app. Without it, a restaurant keeps UPI from an app but loses QR Code
Payment until an owner ticks it again. Nothing is dropped:
`restaurant_settings.payment_mode` stays (unused).

Renaming "parcel" to "takeaway" needed no migration, and either side can be
updated first: the API still accepts and serves the old `parcel` setting
and `DINEQR:PARCEL` code, and the apps send both setting keys and fall back
to the old code when an older API does not know `DINEQR:TAKEAWAY`. Printed
`DINEQR:PARCEL` codes keep working; reprint from **Tables & QR** whenever
convenient.

### Dish photos

Render's disk is ephemeral, so photos are **not** kept on disk: every upload
is converted and stored in PostgreSQL (table `stored_images`), and served
from `GET /api/v1/images/{id}.webp` with a one-year `immutable` cache. They
survive redeploys and restarts, and cost the database roughly 50-500 KB each.
The `StoredImages` migration must be applied **before** deploying an API that
uses it; the previous API keeps working with it applied.

What an upload goes through:

1. The format is decided by the file's leading bytes, never its name or
   declared type: JPEG, PNG, GIF, WebP, BMP, TIFF, ICO, AVIF and HEIC/HEIF.
2. The whole file is decoded (Magick.NET, with the format named explicitly,
   and pixel/memory limits). A file that merely starts like a photo is
   refused as damaged, and anything else (PDF, SVG, executables) as
   unsupported.
3. It is turned upright (EXIF orientation), converted to sRGB, stripped of
   metadata such as GPS, scaled to fit `MaxDimension` and stored as WebP,
   which every app can draw. Animated images keep their first frame.

Settings (`ImageStorage__*` environment variables):

| Setting | Default | |
| --- | --- | --- |
| `MaxBytes` | 10485760 | Largest upload. Keep in step with `DishImageUploader.maxBytes` in the apps |
| `AllowedFormats` | all nine | Comma-separated, e.g. `jpeg,png,webp` to restrict. The apps keep no list of their own |
| `MaxDimension` / `Quality` | 1600 / 82 | Size and WebP quality of the stored photo |
| `MaxSourcePixels` / `MaxDecodeMemoryMb` | 30000000 / 320 | Decoding limits; raise them only with the host's memory |
| `PublicBaseUrl` | | Absolute base for returned URLs |

At start-up the API logs which formats it accepts and warns if the host's
image library cannot read one of them. Older photos uploaded to
`wwwroot/uploads` are still served if the file survived (on Render it does
not; re-upload those dishes' photos). Replaced or abandoned photos are not
deleted automatically.

## Performance

What keeps the API and the web apps fast, and what to keep in mind:

- **Compression.** API JSON is compressed (Brotli or gzip, fastest level:
  the orders and bills lists shrink by about 98%). The web apps' hashed
  assets are compressed at build time at maximum level
  (`tools/precompress.mjs`, run by the Dockerfile) and served ready-made.
  Responses that carry tokens (`/auth/*`, `/guest/sessions`) and the
  SignalR hub are never compressed.
- **Staff lists by index.** `GET /admin/orders` and `GET /admin/bills` load
  their rows, then lines, history, payments and refunds by id
  (`ListLoading`), and the partial index `ix_orders_open_created_at`
  serves "still open" orders: neither scans the whole history any more.
  Migration `OpenOrdersIndex`; production applies
  `migration-scripts/OpenOrdersIndex.sql` (idempotent, after
  `RetireOnlinePayments.sql`; on a large `orders` table it briefly locks
  writes while the index builds, so run it outside service hours).
- **Live updates.** `orders` and `bills` events name the record, and the
  admin apps (web and Flutter) re-read only that order or bill, not every
  order or bill of the last 90 days.
- **Startup.** The image is built for linux-x64 with ReadyToRun (compiled
  ahead of time), so a restarted service answers sooner; startup tasks
  already open the database before the first request.
- **Hosting.** Three settings matter more than any code:
  - Put the Render service and the database in the **same region**. Every
    request makes several database round trips. The Supabase project is in
    ap-south-1 (Mumbai); a Render service in Singapore adds roughly a
    Singapore-Mumbai round trip to each of them.
  - Render's free instances sleep after 15 minutes without traffic, and
    the first request then waits for a cold start; Supabase's free plan
    pauses a project after a week without activity. A paid instance avoids
    both; otherwise an uptime monitor calling `/health` every 5 minutes
    keeps both awake (`/health` checks the database).
  - Use Supabase's **session pooler** connection string (host
    `*.pooler.supabase.com`, port 5432), as above.

## Production checklist

- [ ] HTTPS in front of the API (reverse proxy or Kestrel certificate);
      release app builds use the `https://` URL.
- [ ] `ConnectionStrings__DefaultConnection`, a long random `Jwt__SigningKey`,
      and `ASPNETCORE_ENVIRONMENT=Production` as environment variables.
- [ ] A database user with only the rights the API needs; regular `pg_dump`
      backups and a tested restore.
- [ ] Migrations applied with `dotnet ef database update` (or a migration
      bundle) after review; `Database__MigrateOnStartup=false`. **Apply
      `AddUpiPayments` before (or with) deploying an API that includes it**:
      with `MigrateOnStartup=false` the new API does not apply it, and without
      its columns the settings queries fail.
- [ ] First owner created, then the `Bootstrap__*` values removed.
- [ ] `Seed__InitialCatalog` only on the first run, then false (it never
      overwrites, but the real menu should replace the sample one).
- [ ] `OpenOrdersIndex` applied (`migration-scripts/OpenOrdersIndex.sql`).
- [ ] Render and Supabase in the same region; Supabase's session pooler
      connection string with `SSL Mode=Require`.
- [ ] `RetireOnlinePayments` applied; staff trained to record each bill's
      payment at the counter (Bills → Record payment).
- [ ] The published Terms & Conditions and Privacy Policy describe paying at
      the counter (republish if an older version mentions online payment).
- [ ] Before switching on the dine-in Wi-Fi restriction: the "This device"
      panel shows different addresses on the restaurant Wi-Fi and on mobile
      data, with no proxy warning (see Dine-in Wi-Fi restriction).
- [ ] `Cors__AllowedOrigins` for web builds; Swagger off (`OpenApi__Enabled=false`).
- [ ] Release signing for both Android apps and Apple provisioning for iOS.
- [ ] Push notifications if staff need alerts while the app is closed.

## Known limitations

- One restaurant per deployment: settings are a single row. Guests reach
  only their own session's bills and staff are checked per role, but there
  is no multi-restaurant (tenant) separation inside one database.
- Reports count old demo payments as collected, like any other recorded
  payment.
- Staff screens load the last 90 days of orders and bills (plus everything
  still open); reports for older ranges should use
  `GET /admin/reports/summary`, which the admin app does not call yet.
- Waiters' "my tables" sections are still saved per device; the server's
  table assignments (`server` field) are not yet used by the admin app.
- Live updates need the app to be open; there are no push notifications.
