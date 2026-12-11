# DineQR Delivery

The delivery partner app (Android). Partners:

1. Sign in with a code sent by SMS (MSG91 on the server). A new number registers with a name and vehicle, then waits for the restaurant to verify it in the admin app (Deliveries › Partners).
2. Go online. This needs location access. While online, the app shares the phone's GPS position.
3. Accept or reject offers before the countdown runs out. The admin either offers an order to a chosen partner or auto-assigns the nearest free one.
4. Deliver the order:
   - Arrived at restaurant.
   - Picked up. The server allows this only once the kitchen marks the order ready.
   - Arrived at customer.
   - Complete, with the customer's 4-digit code. If money is due, the partner records cash or UPI for the full amount, and it is saved as a bill payment under their name.
5. Chat with the customer and the restaurant, call them, or hand off to Google Maps navigation.

## Location

- The GPS is read only while the partner is online or holding a delivery.
- Readings come from Android's fused provider every few seconds. A foreground service with a visible notification keeps them coming while the app is in the background.
- The server sets the send interval: about 4 s while moving on a delivery, 12 s when stopped, 30 s while waiting for offers.
- Readings go over the live SignalR connection (`/hubs/delivery-tracking`). REST (`POST /api/v1/delivery-tracking/location`) is the fallback.
- Without a connection, readings are kept and sent later. The limit is 500 readings, and anything older than 29 minutes is dropped, because the server refuses readings older than 30 minutes.
- Mock-location readings and fixes worse than 150 m are never sent. The app shows a warning instead.

## Run

```
cd apps/dineqr_delivery
flutter run --dart-define=DINEQR_API_URL=http://<computer LAN IP>:5264 \
  --dart-define=GOOGLE_MAPS_API_KEY=<Maps SDK for Android key>
```

- Without `DINEQR_API_URL`, a debug build uses the API on this computer and a release build uses the deployed API (`https://hotelmenuorder.onrender.com`).
- Without `GOOGLE_MAPS_API_KEY`, the map shows the real positions to scale but no streets. "Navigate" still opens Google Maps.

## Notifications

- Offers and order changes notify the phone while the app is running in the background.
- There is no push service (no Firebase project). A partner who has fully closed the app sees new offers only when they open it again.

## Tests

```
flutter test
```

The tests cover:

- The full delivery: offer, pickup, then handover with the wrong code and the right one, paid in cash.
- UPI collection.
- Orders already paid online.
- Registration.
- Going online without location access.
- Withdrawn and rejected offers.
- The location tracker: send intervals, offline buffering, and dropping readings the server would refuse.
