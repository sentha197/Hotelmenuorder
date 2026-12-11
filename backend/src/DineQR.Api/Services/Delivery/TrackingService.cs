using System.Collections.Concurrent;
using DineQR.Api.Contracts;
using DineQR.Api.Data;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using Microsoft.EntityFrameworkCore;

namespace DineQR.Api.Services.Delivery;

/// A partner's latest accepted position.
public sealed record LivePosition(
    double Latitude,
    double Longitude,
    double Accuracy,
    double? Speed,
    double? Heading,
    DateTime RecordedAt,
    DateTime ReceivedAt)
{
    public RoutePoint Point => new(Latitude, Longitude);

    public LocationDto ToDto(DateTime now) =>
        new(Latitude, Longitude, Accuracy, Speed, Heading, RecordedAt, now - RecordedAt > DeliveryRules.StaleAfter);
}

/// The road route cached for one order (see [TrackingService.RouteFor]).
public sealed class CachedRoute
{
    public required List<RoutePoint> Points { get; init; }
    public required int DistanceMeters { get; init; }
    public required int DurationSeconds { get; init; }
    public required DateTime ComputedAt { get; init; }
    public required string Leg { get; init; }
}

/// What is kept in memory between GPS updates: every partner's live
/// position (the database gets one at most every few seconds), when each
/// was last stored, and each order's road route. One API instance (Render);
/// after a restart the positions come back from the database.
public sealed class TrackingState
{
    public ConcurrentDictionary<long, LivePosition> Positions { get; } = new();
    public ConcurrentDictionary<long, (LivePosition Point, DateTime At)> Stored { get; } = new();
    public ConcurrentDictionary<long, DateTime> PartnerRowWritten { get; } = new();
    public ConcurrentDictionary<long, DateTime> StaffBroadcast { get; } = new();
    public ConcurrentDictionary<string, CachedRoute> Routes { get; } = new();
    public ConcurrentDictionary<string, DateTime> RouteRequested { get; } = new();
    public ConcurrentDictionary<string, SemaphoreSlim> RouteLocks { get; } = new();

    public void Forget(string orderId)
    {
        Routes.TryRemove(orderId, out _);
        RouteRequested.TryRemove(orderId, out _);
        RouteLocks.TryRemove(orderId, out _);
    }
}

/// Receives partners' GPS readings: checks each one, keeps the latest in
/// memory, stores a thinned-out trail while a delivery is active, works out
/// the route and arrival time, moves the delivery to "on the way" and
/// "arriving soon" by itself, and sends the position to the people allowed
/// to see it (the customer of that delivery and staff).
public sealed class TrackingService(
    AppDbContext db,
    TrackingState state,
    IRouteProvider routes,
    GoogleMapsOptions maps,
    DeliveryNotifier notifier,
    TimeProvider clock,
    ILogger<TrackingService> logger)
{
    private DateTime Now => clock.GetUtcNow().UtcDateTime;

    /// Buffered readings older than this are dropped.
    private static readonly TimeSpan MaxAge = TimeSpan.FromMinutes(30);

    /// A reading this old still goes into the trail but no longer moves the
    /// live marker.
    private static readonly TimeSpan LiveAge = TimeSpan.FromMinutes(2);

    private static readonly TimeSpan MaxFuture = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan StoreEvery = TimeSpan.FromSeconds(15);
    private const double StoreMeters = 25;
    private static readonly TimeSpan PartnerRowEvery = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan IdleStaffEvery = TimeSpan.FromSeconds(15);

    /// The live position of [partner]: in memory, else the last stored one.
    public LivePosition? PositionOf(DeliveryPartner partner)
    {
        if (state.Positions.TryGetValue(partner.Id, out var live)) return live;
        return partner is { LastLatitude: { } lat, LastLongitude: { } lng, LastLocationAt: { } at }
            ? new LivePosition(lat, lng, partner.LastAccuracy ?? 0, null, null, at, at)
            : null;
    }

    public async Task<LocationAckDto> IngestAsync(long partnerId, IReadOnlyList<LocationUpdateDto> points,
        CancellationToken ct)
    {
        if (points.Count == 0) throw ApiException.Validation("points", "Send at least one position.");
        if (points.Count > 500) throw ApiException.Validation("points", "Send at most 500 positions at once.");
        var partner = await db.DeliveryPartners.FirstOrDefaultAsync(p => p.Id == partnerId, ct);
        if (partner is not { IsActive: true })
        {
            throw ApiException.Unauthorized("inactive", "Your partner account is not active. Contact the restaurant.");
        }
        var assignment = await db.DeliveryAssignments.AsNoTracking()
            .Where(a => a.PartnerId == partnerId && a.Status == AssignmentStatus.Accepted)
            .Select(a => new { a.OrderId })
            .FirstOrDefaultAsync(ct);
        var delivery = assignment == null
            ? null
            : await db.OrderDeliveries.FirstOrDefaultAsync(d => d.OrderId == assignment.OrderId, ct);
        if (delivery != null && !DeliveryRules.IsTracked(delivery.Status)) delivery = null;
        // An offline partner with nothing to deliver is not tracked at all.
        if (delivery == null && !(partner.IsAvailable && partner.IsVerified))
        {
            return new LocationAckDto(0, points.Count, "offline", 60, null);
        }

        var now = Now;
        var accepted = 0;
        string? reason = null;
        state.Positions.TryGetValue(partnerId, out var live);
        var previous = live;
        var liveChanged = false;
        foreach (var point in points.Where(p => p.RecordedAt != null).OrderBy(p => p.RecordedAt))
        {
            var problem = Validate(point, previous, now);
            if (problem != null)
            {
                reason = problem;
                continue;
            }
            var reading = new LivePosition(point.Latitude!.Value, point.Longitude!.Value, point.Accuracy!.Value,
                point.Speed is >= 0 ? point.Speed : null,
                point.Heading is >= 0 and <= 360 ? point.Heading : null,
                point.RecordedAt!.Value.ToUniversalTime(), now);
            accepted++;
            previous = reading;
            if (delivery != null) Store(partnerId, delivery.OrderId, reading, now);
            if ((live == null || reading.RecordedAt > live.RecordedAt) && now - reading.RecordedAt <= LiveAge)
            {
                live = reading;
                liveChanged = true;
            }
        }
        if (liveChanged) state.Positions[partnerId] = live!;
        partner.LastSeenAt = now;
        if (liveChanged && (!state.PartnerRowWritten.TryGetValue(partnerId, out var written) ||
                            now - written >= PartnerRowEvery || delivery != null))
        {
            partner.LastLatitude = live!.Latitude;
            partner.LastLongitude = live.Longitude;
            partner.LastAccuracy = live.Accuracy;
            partner.LastLocationAt = live.RecordedAt;
            state.PartnerRowWritten[partnerId] = now;
        }
        if (delivery != null && accepted > 0)
        {
            await db.TrackingSessions
                .Where(s => s.OrderId == delivery.OrderId && s.IsActive)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.LastLocationAt, now), ct);
        }

        RouteDto? route = null;
        if (liveChanged && delivery != null)
        {
            route = await AdvanceAsync(delivery, partner, live!, ct);
        }
        await db.SaveChangesAsync(ct);
        await notifier.FlushAsync(ct);

        if (liveChanged)
        {
            if (delivery != null)
            {
                await notifier.LocationAsync(delivery.OrderId, live!.ToDto(now), route);
                await notifier.PartnerLocationAsync(partnerId, live.ToDto(now), delivery.OrderId);
            }
            else if (!state.StaffBroadcast.TryGetValue(partnerId, out var sent) || now - sent >= IdleStaffEvery)
            {
                state.StaffBroadcast[partnerId] = now;
                await notifier.PartnerLocationAsync(partnerId, live!.ToDto(now), null);
            }
        }
        var moving = (live?.Speed ?? 0) > 1.5;
        var interval = delivery == null ? 30 : moving ? 4 : 12;
        return new LocationAckDto(accepted, points.Count - accepted, accepted == points.Count ? null : reason,
            interval, delivery?.OrderId);
    }

    /// Why [point] is refused, or null when it is usable.
    private static string? Validate(LocationUpdateDto point, LivePosition? previous, DateTime now)
    {
        if (!GeofenceRules.IsValidPoint(point.Latitude, point.Longitude)) return "invalid";
        if (point.Accuracy is not { } accuracy || !double.IsFinite(accuracy) || accuracy < 0) return "invalid";
        if (accuracy > DeliveryRules.MaxAccuracyMeters) return "inaccurate";
        if (point.Mocked == true) return "mocked";
        var at = point.RecordedAt!.Value.ToUniversalTime();
        if (at > now + MaxFuture || at < now - MaxAge) return "stale";
        if (previous != null && at > previous.RecordedAt)
        {
            var seconds = (at - previous.RecordedAt).TotalSeconds;
            var metres = GeofenceRules.Distance(previous.Latitude, previous.Longitude, point.Latitude!.Value,
                point.Longitude!.Value);
            // Jumps shorter than the readings' own uncertainty are GPS noise.
            if (metres > accuracy + previous.Accuracy + 50 &&
                metres / Math.Max(seconds, 1) > DeliveryRules.MaxSpeedMetersPerSecond)
            {
                return "implausible";
            }
        }
        return null;
    }

    /// Adds [reading] to the stored trail when it is far enough (in time or
    /// distance) from the last stored point: the trail stays useful without
    /// a database row every few seconds.
    private void Store(long partnerId, string orderId, LivePosition reading, DateTime now)
    {
        if (state.Stored.TryGetValue(partnerId, out var last))
        {
            var metres = GeofenceRules.Distance(last.Point.Latitude, last.Point.Longitude,
                reading.Latitude, reading.Longitude);
            var gap = reading.RecordedAt - last.Point.RecordedAt;
            if (gap.Duration() < StoreEvery && metres < StoreMeters) return;
        }
        state.Stored[partnerId] = (reading, now);
        db.PartnerLocations.Add(new DeliveryPartnerLocation
        {
            PartnerId = partnerId,
            OrderId = orderId,
            Latitude = reading.Latitude,
            Longitude = reading.Longitude,
            Accuracy = reading.Accuracy,
            Speed = reading.Speed,
            Heading = reading.Heading,
            RecordedAt = reading.RecordedAt,
            ReceivedAt = now,
        });
    }

    /// Moves a picked-up delivery to "on the way" and "arriving soon" as the
    /// partner travels, and returns the current route.
    private async Task<RouteDto?> AdvanceAsync(OrderDelivery delivery, DeliveryPartner partner, LivePosition live,
        CancellationToken ct)
    {
        var toCustomer = GeofenceRules.Distance(live.Latitude, live.Longitude, delivery.Latitude, delivery.Longitude);
        var fromPickup = GeofenceRules.Distance(live.Latitude, live.Longitude, delivery.PickupLatitude,
            delivery.PickupLongitude);
        DeliveryStatus? next = null;
        if (delivery.Status is DeliveryStatus.PickedUp or DeliveryStatus.OnTheWay &&
            toCustomer <= DeliveryRules.ArrivingSoonMeters)
        {
            next = DeliveryStatus.ArrivingSoon;
        }
        else if (delivery.Status == DeliveryStatus.PickedUp && fromPickup >= DeliveryRules.OnTheWayMeters)
        {
            next = DeliveryStatus.OnTheWay;
        }
        if (next is { } status)
        {
            var now = Now;
            delivery.Status = status;
            delivery.UpdatedAt = now;
            db.DeliveryStatusChanges.Add(new OrderDeliveryStatusChange
            {
                OrderId = delivery.OrderId,
                Status = status,
                UpdatedBy = "System",
                UpdatedAt = now,
                Remarks = status == DeliveryStatus.ArrivingSoon ? $"{Math.Round(toCustomer)} m away" : "",
            });
            notifier.Queue(delivery.OrderId, status);
        }
        var order = await db.Orders.AsNoTracking().Where(o => o.Id == delivery.OrderId)
            .Select(o => new { o.EstimatedReadyAt, o.Status }).FirstAsync(ct);
        return await RouteFor(delivery, partner.VehicleType, live,
            order.Status == OrderStatus.ReadyToServe ? null : order.EstimatedReadyAt, ct);
    }

    /// The route still to travel and the arrival time. A road route from
    /// Google is asked for only when there is none for this leg yet, when the
    /// partner has left it, or when it is old, and never more often than
    /// [GoogleMapsOptions.MinRecomputeSeconds]; otherwise the cached route is
    /// measured against the partner's position. Without a key (or when Google
    /// fails) the distance is the straight line times a road factor, and the
    /// time comes from a typical speed for the vehicle.
    public async Task<RouteDto?> RouteFor(OrderDelivery delivery, VehicleType vehicle, LivePosition? live,
        DateTime? readyAt, CancellationToken ct)
    {
        if (live == null || !DeliveryRules.IsTracked(delivery.Status)) return null;
        var now = Now;
        var pickedUp = DeliveryRules.IsPickedUp(delivery.Status);
        var leg = pickedUp ? "toCustomer" : "toRestaurant";
        var origin = live.Point;
        var pickup = new RoutePoint(delivery.PickupLatitude, delivery.PickupLongitude);
        var destination = new RoutePoint(delivery.Latitude, delivery.Longitude);
        // Waiting at the restaurant for the food also delays the customer.
        var untilReady = readyAt is { } ready && !pickedUp ? Math.Max(0, (ready - now).TotalSeconds) : 0;

        if (routes.Configured)
        {
            state.Routes.TryGetValue(delivery.OrderId, out var cached);
            var off = cached == null ? double.MaxValue : Polyline.Project(cached.Points, origin).OffLine;
            var stale = cached == null || cached.Leg != leg || off > maps.OffRouteMeters ||
                        (now - cached.ComputedAt).TotalSeconds > maps.MaxRouteAgeSeconds;
            var mayAsk = cached == null || cached.Leg != leg ||
                         !state.RouteRequested.TryGetValue(delivery.OrderId, out var asked) ||
                         (now - asked).TotalSeconds >= maps.MinRecomputeSeconds;
            if (stale && mayAsk)
            {
                var gate = state.RouteLocks.GetOrAdd(delivery.OrderId, _ => new SemaphoreSlim(1, 1));
                // Another update is already asking: use what is cached.
                if (await gate.WaitAsync(0, ct))
                {
                    try
                    {
                        state.RouteRequested[delivery.OrderId] = now;
                        var road = await routes.RouteAsync(origin, pickedUp ? null : pickup, destination, ct);
                        if (road != null)
                        {
                            cached = new CachedRoute
                            {
                                Points = road.Points,
                                DistanceMeters = road.DistanceMeters,
                                DurationSeconds = road.DurationSeconds,
                                ComputedAt = now,
                                Leg = leg,
                            };
                            state.Routes[delivery.OrderId] = cached;
                        }
                    }
                    finally
                    {
                        gate.Release();
                    }
                }
            }
            if (cached != null && cached.Leg == leg && cached.Points.Count > 1)
            {
                var (offLine, along, total) = Polyline.Project(cached.Points, origin);
                var remaining = Math.Max(0, total - along) + Math.Min(offLine, 500);
                var share = total <= 0 ? 0 : remaining / total;
                var seconds = cached.DurationSeconds * share;
                seconds = Math.Max(seconds, untilReady + (pickedUp ? 0 : RoadSecondsFromPickup(cached, pickup, share)));
                var line = Polyline.Encode(Polyline.Remaining(cached.Points, origin));
                return new RouteDto(line, (int)Math.Round(remaining), (int)Math.Round(seconds), "google",
                    cached.ComputedAt, leg);
            }
        }

        var speed = DeliveryRules.AssumedSpeed(vehicle);
        double metres;
        double travel;
        if (pickedUp)
        {
            metres = Polyline.Distance(origin, destination) * DeliveryRules.RoadFactor;
            travel = metres / speed;
        }
        else
        {
            var toPickup = Polyline.Distance(origin, pickup) * DeliveryRules.RoadFactor;
            var onward = Polyline.Distance(pickup, destination) * DeliveryRules.RoadFactor;
            metres = toPickup + onward;
            travel = Math.Max(toPickup / speed, untilReady) + onward / speed;
        }
        return new RouteDto(null, (int)Math.Round(metres), (int)Math.Round(travel), "estimate", now, leg);
    }

    /// Of a road route through the restaurant, roughly how long the part after
    /// the restaurant takes (assumed proportional to its share of the line).
    private static double RoadSecondsFromPickup(CachedRoute route, RoutePoint pickup, double share)
    {
        var (_, alongPickup, total) = Polyline.Project(route.Points, pickup);
        if (total <= 0) return 0;
        var after = Math.Max(0, total - alongPickup) / total;
        return route.DurationSeconds * Math.Min(after, share);
    }

    /// The stored trail of a delivery (staff, and the assigned partner).
    public Task<List<DeliveryPartnerLocation>> TrailAsync(string orderId, CancellationToken ct) =>
        db.PartnerLocations.AsNoTracking()
            .Where(l => l.OrderId == orderId)
            .OrderBy(l => l.RecordedAt)
            .Take(5000)
            .ToListAsync(ct);

    public void Forget(string orderId, long? partnerId)
    {
        state.Forget(orderId);
        if (partnerId is { } id) state.Stored.TryRemove(id, out _);
        logger.LogDebug("Stopped tracking order {Order}", orderId);
    }
}
