using System.Security.Cryptography;
using DineQR.Api.Contracts;
using DineQR.Api.Data;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using Microsoft.EntityFrameworkCore;
using Npgsql;

namespace DineQR.Api.Services.Delivery;

/// Delivery orders from the customer's and the partner's side: placing one,
/// the customer's tracking view, chat, rating, and every step the partner
/// takes (accept, reject, arrive, pick up, hand over with the customer's
/// code and record the money taken at the door). Staff operations are in
/// [DeliveryAdminService]. Every check is here, so no endpoint can skip one.
public sealed partial class DeliveryService(
    AppDbContext db,
    CurrentCaller caller,
    TrackingService tracking,
    DeliveryNotifier notifier,
    Notifier events,
    DeliveryOptions options,
    AuditTrail audit,
    TimeProvider clock)
{
    public const string DeliveryProvider = "Delivery";

    private DateTime Now => clock.GetUtcNow().UtcDateTime;

    /// The settings row (defaults, unsaved, when none exists yet).
    public async Task<DeliverySettings> SettingsAsync(CancellationToken ct)
    {
        try
        {
            return await db.DeliverySettings.AsNoTracking().FirstOrDefaultAsync(ct) ?? new DeliverySettings();
        }
        catch (PostgresException error) when (error.SqlState == PostgresErrorCodes.UndefinedTable)
        {
            // The delivery tables are not created yet (DeliveryTracking.sql not
            // run): delivery is off, and everything else (menu, settings,
            // table orders) keeps working.
            return new DeliverySettings();
        }
    }

    public async Task<PublicDeliveryDto> PublicAsync(CancellationToken ct)
    {
        var settings = await SettingsAsync(ct);
        var enabled = settings is { Enabled: true, PickupLatitude: not null, PickupLongitude: not null };
        return new PublicDeliveryDto(enabled, settings.MaxDistanceMeters,
            enabled ? settings.PickupLatitude : null, enabled ? settings.PickupLongitude : null);
    }

    /// Throws unless delivery orders are being taken right now.
    public async Task<DeliverySettings> RequireEnabledAsync(CancellationToken ct)
    {
        var settings = await SettingsAsync(ct);
        if (settings is not { Enabled: true, PickupLatitude: not null, PickupLongitude: not null })
        {
            throw ApiException.Conflict("deliveryUnavailable",
                "Delivery orders are not being taken right now. Please try again later.");
        }
        return settings;
    }

    // ------------------------------------------------------------ ordering

    /// Checks the address of a new delivery order and returns its delivery
    /// row (the order id is filled in by the caller). The address must be
    /// within the restaurant's delivery distance.
    public async Task<OrderDelivery> PrepareAsync(DeliveryDetailsDto? details, CancellationToken ct)
    {
        var settings = await RequireEnabledAsync(ct);
        if (details == null)
        {
            throw ApiException.BadRequest("deliveryDetailsRequired", "Add your delivery address to place the order.");
        }
        var name = (details.Name ?? "").Trim();
        if (name.Length is < 2 or > 80) throw ApiException.Validation("delivery.name", "Enter your name (2 to 80 characters).");
        var phone = PartnerAuthService.NormalizePhone(details.Phone, options.DefaultCountryCode, "delivery.phone");
        var address = (details.Address ?? "").Trim();
        if (address.Length is < 8 or > 300)
        {
            throw ApiException.Validation("delivery.address", "Enter the full delivery address (8 to 300 characters).");
        }
        var landmark = (details.Landmark ?? "").Trim();
        if (landmark.Length > 120) throw ApiException.Validation("delivery.landmark", "The landmark can be at most 120 characters.");
        if (!GeofenceRules.IsValidPoint(details.Latitude, details.Longitude))
        {
            throw ApiException.Validation("delivery.location", "Pin the delivery location on the map.");
        }
        var lat = details.Latitude!.Value;
        var lng = details.Longitude!.Value;
        var distance = GeofenceRules.Distance(settings.PickupLatitude!.Value, settings.PickupLongitude!.Value, lat, lng);
        if (distance > settings.MaxDistanceMeters)
        {
            throw ApiException.Conflict("outsideDeliveryArea",
                $"This address is {distance / 1000:0.#} km away. The restaurant delivers up to " +
                $"{settings.MaxDistanceMeters / 1000.0:0.#} km.");
        }
        var now = Now;
        return new OrderDelivery
        {
            CustomerName = name,
            CustomerPhone = phone,
            Address = address,
            Landmark = landmark,
            Latitude = lat,
            Longitude = lng,
            PickupLatitude = settings.PickupLatitude.Value,
            PickupLongitude = settings.PickupLongitude.Value,
            DistanceMeters = (int)Math.Round(distance),
            Status = DeliveryStatus.Pending,
            HandoverCode = RandomNumberGenerator.GetInt32(0, 10_000).ToString("D4"),
            CreatedAt = now,
            UpdatedAt = now,
            History =
            [
                new OrderDeliveryStatusChange
                {
                    Status = DeliveryStatus.Pending,
                    UpdatedBy = "System",
                    UpdatedAt = now,
                    Remarks = "Order placed for delivery",
                },
            ],
        };
    }

    // ------------------------------------------------------------- loading

    private IQueryable<OrderDelivery> Full => db.OrderDeliveries
        .Include(d => d.Order).ThenInclude(o => o.Lines)
        .Include(d => d.Order).ThenInclude(o => o.History)
        .Include(d => d.Order).ThenInclude(o => o.Invoice!).ThenInclude(i => i.Payments)
        .Include(d => d.Partner)
        .Include(d => d.Assignments)
        .Include(d => d.History)
        .AsSplitQuery();

    private async Task<OrderDelivery> LoadAsync(string orderId, CancellationToken ct, bool track = false)
    {
        var query = track ? Full : Full.AsNoTracking();
        return await query.FirstOrDefaultAsync(d => d.OrderId == orderId, ct)
               ?? throw ApiException.NotFound("Delivery not found.");
    }

    /// The customer's own delivery: other customers get "not found".
    private async Task<OrderDelivery> LoadForGuestAsync(string orderId, CancellationToken ct, bool track = false)
    {
        var session = caller.GuestSessionId ?? throw ApiException.Forbidden();
        var delivery = await LoadAsync(orderId, ct, track);
        if (delivery.Order.GuestSessionId != session) throw ApiException.NotFound("Delivery not found.");
        return delivery;
    }

    private async Task<PlaceDto> RestaurantAsync(OrderDelivery delivery, CancellationToken ct)
    {
        var settings = await db.Settings.AsNoTracking().SingleAsync(ct);
        return new PlaceDto(settings.Name, delivery.PickupLatitude, delivery.PickupLongitude, settings.Address,
            string.IsNullOrWhiteSpace(settings.Phone) ? null : settings.Phone);
    }

    private static DestinationDto Destination(OrderDelivery d) =>
        new(d.CustomerName, d.Latitude, d.Longitude, d.Address, d.Landmark);

    private static long AmountDue(OrderDelivery d) => d.Order.Invoice?.OutstandingPaise ?? 0;

    // ------------------------------------------------------------ customer

    public async Task<TrackingDto> TrackingAsync(string orderId, CancellationToken ct)
    {
        var delivery = await LoadForGuestAsync(orderId, ct);
        return await TrackingDtoAsync(delivery, forCustomer: true, ct);
    }

    /// The tracking view: the partner's position and route only while the
    /// delivery is tracked (never before a partner accepts or after the
    /// handover).
    public async Task<TrackingDto> TrackingDtoAsync(OrderDelivery delivery, bool forCustomer, CancellationToken ct)
    {
        var now = Now;
        var tracked = DeliveryRules.IsTracked(delivery.Status) && delivery.Partner != null;
        LivePosition? live = tracked ? tracking.PositionOf(delivery.Partner!) : null;
        var route = tracked
            ? await tracking.RouteFor(delivery, delivery.Partner!.VehicleType, live,
                delivery.Order.Status == OrderStatus.ReadyToServe ? null : delivery.Order.EstimatedReadyAt, ct)
            : null;
        var partner = delivery.Partner is { } p && (tracked || delivery.Status == DeliveryStatus.Delivered)
            ? new CustomerPartnerDto(p.Name, p.ProfileImage, EnumNames.ToName(p.VehicleType), p.VehicleNumber,
                p.Rating, p.RatingCount, tracked ? p.PhoneNumber : null)
            : null;
        var due = AmountDue(delivery);
        return new TrackingDto(
            delivery.OrderId,
            EnumNames.ToName(delivery.Status),
            DeliveryRules.Label(delivery.Status),
            EnumNames.ToName(delivery.Order.Status),
            tracked,
            Timeline(delivery),
            partner,
            live?.ToDto(now),
            route,
            await RestaurantAsync(delivery, ct),
            Destination(delivery),
            forCustomer && tracked ? delivery.HandoverCode : null,
            due,
            due > 0 ? "cashOnDelivery" : "paid",
            delivery.PartnerRating,
            forCustomer && delivery.Status == DeliveryStatus.Delivered && delivery.PartnerRating == null &&
            delivery.PartnerId != null,
            delivery.Status == DeliveryStatus.Cancelled ? delivery.Order.CancelReason : null,
            delivery.DeliveredAt,
            delivery.UpdatedAt);
    }

    private static readonly (string Key, string Label)[] Steps =
    [
        ("placed", "Order placed"),
        ("confirmed", "Order confirmed"),
        ("preparing", "Preparing your order"),
        ("ready", "Ready for pickup"),
        ("assigned", "Delivery partner assigned"),
        ("arrivedAtRestaurant", "Delivery partner arrived at restaurant"),
        ("pickedUp", "Picked up"),
        ("onTheWay", "On the way"),
        ("arrivingSoon", "Arriving soon"),
        ("delivered", "Delivered"),
    ];

    /// The customer's timeline: a step is `done` once reached, the furthest
    /// one reached is `current` (until delivered), steps not reached are
    /// `upcoming`. Kitchen and delivery progress run side by side (a partner
    /// may arrive before the food is ready), so a step can stay upcoming
    /// after a later one is done.
    public static List<TimelineStepDto> Timeline(OrderDelivery d)
    {
        DateTime? Kitchen(OrderStatus status) =>
            d.Order.History.Where(h => h.Status == status).Select(h => (DateTime?)h.At).Max();
        DateTime? Delivery(DeliveryStatus status) =>
            d.History.Where(h => h.Status == status).Select(h => (DateTime?)h.UpdatedAt).Max();
        var kitchenIndex = Array.IndexOf(OrderStatusRules.Flow, d.Order.Status);
        var times = new DateTime?[]
        {
            d.Order.CreatedAt,
            Kitchen(OrderStatus.Accepted) ?? (kitchenIndex >= 1 ? d.Order.CreatedAt : null),
            Kitchen(OrderStatus.Preparing),
            Kitchen(OrderStatus.ReadyToServe),
            Delivery(DeliveryStatus.Assigned),
            Delivery(DeliveryStatus.ArrivedAtRestaurant),
            Delivery(DeliveryStatus.PickedUp),
            Delivery(DeliveryStatus.OnTheWay),
            Delivery(DeliveryStatus.ArrivingSoon),
            Delivery(DeliveryStatus.Delivered),
        };
        // Steps implied by where things are now (e.g. a reassignment cleared
        // nothing but the kitchen skipped "preparing").
        var reached = times.Select(t => t != null).ToArray();
        if (kitchenIndex >= 2) reached[2] = true;
        if (kitchenIndex >= 3 || DeliveryRules.IsPickedUp(d.Status)) reached[3] = true;
        if (DeliveryRules.IsPickedUp(d.Status)) reached[4] = reached[6] = true;
        if (d.Status is DeliveryStatus.ArrivingSoon or DeliveryStatus.ArrivedAtCustomer or DeliveryStatus.Delivered)
        {
            reached[7] = true;
        }
        if (d.Status is DeliveryStatus.Assigned or DeliveryStatus.ArrivedAtRestaurant) reached[4] = true;
        // A reassignment sends the delivery back: later delivery steps of the
        // previous partner no longer hold.
        if (DeliveryRules.NeedsPartner(d.Status))
        {
            for (var i = 4; i < reached.Length; i++) reached[i] = false;
        }
        var furthest = Array.LastIndexOf(reached, true);
        var steps = new List<TimelineStepDto>();
        for (var i = 0; i < Steps.Length; i++)
        {
            var state = !reached[i] ? "upcoming"
                : i == furthest && d.Status != DeliveryStatus.Delivered ? "current"
                : "done";
            if (d.Status == DeliveryStatus.Cancelled && state == "current") state = "done";
            steps.Add(new TimelineStepDto(Steps[i].Key, Steps[i].Label, reached[i] ? times[i] : null, state));
        }
        if (d.Status == DeliveryStatus.Cancelled)
        {
            steps.Add(new TimelineStepDto("cancelled", "Cancelled", d.CancelledAt, "cancelled"));
        }
        return steps;
    }

    /// Staff viewing a delivery the way its customer does (no handover code).
    public async Task<TrackingDto> StaffTrackingAsync(string orderId, CancellationToken ct) =>
        await TrackingDtoAsync(await LoadAsync(orderId, ct), forCustomer: false, ct);

    public async Task<CustomerPartnerDto?> PartnerForCustomerAsync(string orderId, CancellationToken ct) =>
        (await TrackingAsync(orderId, ct)).Partner;

    /// The customer confirms the delivery reached them and rates the partner
    /// (once, after the handover).
    public async Task<TrackingDto> ConfirmAndRateAsync(string orderId, DeliveryRatingRequest request,
        CancellationToken ct)
    {
        if (request.Rating is < 1 or > 5) throw ApiException.Validation("rating", "Ratings go from 1 to 5 stars.");
        var comment = (request.Comment ?? "").Trim();
        if (comment.Length > 300) throw ApiException.Validation("comment", "Feedback can be at most 300 characters.");
        var delivery = await LoadForGuestAsync(orderId, ct, track: true);
        if (delivery.Status != DeliveryStatus.Delivered)
        {
            throw ApiException.Conflict("notDelivered", "You can rate the delivery once it has been delivered.");
        }
        if (delivery.PartnerRating != null) throw ApiException.Conflict("alreadyRated", "You already rated this delivery.");
        if (delivery.Partner == null) throw ApiException.Conflict("noPartner", "There is no delivery partner to rate.");
        delivery.PartnerRating = request.Rating;
        delivery.PartnerRatingComment = comment;
        delivery.UpdatedAt = Now;
        delivery.Partner.RatingTotal += request.Rating;
        delivery.Partner.RatingCount++;
        await db.SaveChangesAsync(ct);
        return await TrackingDtoAsync(delivery, forCustomer: true, ct);
    }

    // ------------------------------------------------------------ messages

    /// Who is asking about [orderId]'s messages, and whether they may.
    private async Task<(OrderDelivery Delivery, string Sender, string Name)> MessageAccessAsync(string orderId,
        bool write, CancellationToken ct)
    {
        if (caller.IsGuest)
        {
            var d = await LoadForGuestAsync(orderId, ct);
            return (d, "customer", d.CustomerName);
        }
        if (caller.IsPartner)
        {
            var partner = await caller.RequirePartnerAsync(ct);
            var d = await LoadAsync(orderId, ct);
            if (!d.Assignments.Any(a => a.PartnerId == partner.Id && a.Status is AssignmentStatus.Accepted
                    or AssignmentStatus.Completed))
            {
                throw ApiException.NotFound("Delivery not found.");
            }
            return (d, "partner", partner.Name);
        }
        var staff = await caller.RequireAsync(write ? Permission.ManageDeliveries : Permission.ViewDeliveries, ct);
        return (await LoadAsync(orderId, ct), "staff", staff.FullName);
    }

    public async Task<List<DeliveryMessageDto>> MessagesAsync(string orderId, CancellationToken ct)
    {
        var (_, sender, _) = await MessageAccessAsync(orderId, write: false, ct);
        var query = db.DeliveryMessages.AsNoTracking().Where(m => m.OrderId == orderId);
        // Issues go to the restaurant: the partner does not see them.
        if (sender == "partner") query = query.Where(m => m.Kind == "chat");
        return (await query.OrderBy(m => m.CreatedAt).Take(500).ToListAsync(ct)).Select(m => m.ToDto()).ToList();
    }

    public async Task<DeliveryMessageDto> SendMessageAsync(string orderId, SendMessageRequest request, string kind,
        CancellationToken ct)
    {
        var body = (request.Body ?? "").Trim();
        if (body.Length is < 1 or > 500) throw ApiException.Validation("body", "Write a message of up to 500 characters.");
        var (delivery, sender, name) = await MessageAccessAsync(orderId, write: true, ct);
        if (kind == "issue" && sender != "customer") throw ApiException.Forbidden();
        if (kind == "chat" && !DeliveryRules.IsTracked(delivery.Status))
        {
            throw ApiException.Conflict("chatClosed", "Chat is open only while the delivery is on its way.");
        }
        if (kind == "issue" && body.Length < 5)
        {
            throw ApiException.Validation("body", "Describe the problem in a few words.");
        }
        var message = new DeliveryMessage
        {
            OrderId = orderId,
            Sender = sender,
            SenderName = name,
            Kind = kind,
            Body = body,
            CreatedAt = Now,
        };
        db.DeliveryMessages.Add(message);
        if (kind == "issue")
        {
            audit.Record(null, "delivery.issue", $"Customer reported a delivery issue on order {orderId}", orderId);
        }
        await db.SaveChangesAsync(ct);
        var dto = message.ToDto();
        if (kind == "chat") await notifier.MessageAsync(orderId, dto);
        else await notifier.IssueAsync(orderId, dto);
        return dto;
    }
}
