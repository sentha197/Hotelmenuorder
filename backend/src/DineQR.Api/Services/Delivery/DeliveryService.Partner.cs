using DineQR.Api.Contracts;
using DineQR.Api.Data;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using Microsoft.EntityFrameworkCore;

namespace DineQR.Api.Services.Delivery;

// The partner's side of a delivery.
public sealed partial class DeliveryService
{
    /// A pickup or handover claimed from further away than this (with a
    /// fresh position) is refused: the partner is not there.
    private const double PresenceMeters = 1000;

    public async Task<PartnerDto> ProfileAsync(CancellationToken ct) => (await caller.RequirePartnerAsync(ct)).ToDto();

    public async Task<PartnerDto> UpdateProfileAsync(PartnerProfileRequest request, CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        var (name, vehicle, number) = DeliveryValidation.Profile(
            request.Name ?? partner.Name,
            request.VehicleType ?? EnumNames.ToName(partner.VehicleType),
            request.VehicleNumber ?? partner.VehicleNumber);
        partner.Name = name;
        partner.VehicleType = vehicle;
        partner.VehicleNumber = number;
        if (request.ProfileImage != null) partner.ProfileImage = DeliveryAdminService.ValidImageUrl(request.ProfileImage);
        partner.UpdatedAt = Now;
        await db.SaveChangesAsync(ct);
        await notifier.PartnersChangedAsync();
        return partner.ToDto();
    }

    /// Online or offline. Only verified partners go online; nobody goes
    /// offline in the middle of a delivery (the customer is waiting).
    public async Task<PartnerDto> SetAvailabilityAsync(AvailabilityChangeRequest request, CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        if (request.Online && !partner.IsVerified)
        {
            throw ApiException.Conflict("notVerified",
                "The restaurant has not verified your account yet. You can go online once it has.");
        }
        if (!request.Online)
        {
            var live = await db.DeliveryAssignments.Where(a => a.PartnerId == partner.Id &&
                    (a.Status == AssignmentStatus.Accepted || a.Status == AssignmentStatus.Offered))
                .ToListAsync(ct);
            if (live.Any(a => a.Status == AssignmentStatus.Accepted))
            {
                throw ApiException.Conflict("deliveryInProgress", "Finish your current delivery before going offline.");
            }
            // Going offline declines a pending offer.
            foreach (var offer in live) await DeclineAsync(offer, partner, "Went offline", ct);
        }
        partner.IsAvailable = request.Online;
        partner.UpdatedAt = Now;
        await db.SaveChangesAsync(ct);
        await notifier.FlushAsync(ct);
        await notifier.PartnersChangedAsync();
        return partner.ToDto();
    }

    public async Task<List<PartnerDeliveryDto>> OffersAsync(CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        var now = Now;
        var ids = await db.DeliveryAssignments.AsNoTracking()
            .Where(a => a.PartnerId == partner.Id && a.Status == AssignmentStatus.Offered && a.ExpiresAt > now)
            .Select(a => a.OrderId).ToListAsync(ct);
        return await PartnerDtosAsync(partner, ids, ct);
    }

    public async Task<List<PartnerDeliveryDto>> ActiveAsync(CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        var ids = await db.DeliveryAssignments.AsNoTracking()
            .Where(a => a.PartnerId == partner.Id && a.Status == AssignmentStatus.Accepted)
            .Select(a => a.OrderId).ToListAsync(ct);
        return await PartnerDtosAsync(partner, ids, ct);
    }

    public async Task<List<PartnerDeliveryDto>> HistoryAsync(DateTime? from, DateTime? to, CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        var start = from ?? Now.AddDays(-30);
        var end = to ?? DateTime.MaxValue;
        var ids = await db.DeliveryAssignments.AsNoTracking()
            .Where(a => a.PartnerId == partner.Id && a.Status == AssignmentStatus.Completed &&
                        a.DeliveredAt >= start && a.DeliveredAt < end)
            .OrderByDescending(a => a.DeliveredAt)
            .Take(200)
            .Select(a => a.OrderId).ToListAsync(ct);
        return await PartnerDtosAsync(partner, ids, ct);
    }

    public async Task<PartnerDeliveryDto> PartnerOrderAsync(string orderId, CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        var list = await PartnerDtosAsync(partner, [orderId], ct);
        return list.FirstOrDefault() ?? throw ApiException.NotFound("Delivery not found.");
    }

    public async Task<PartnerSummaryDto> SummaryAsync(CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        var settings = await db.Settings.AsNoTracking().SingleAsync(ct);
        var now = Now;
        var localToday = now.AddMinutes(settings.UtcOffsetMinutes).Date;
        var startOfToday = localToday.AddMinutes(-settings.UtcOffsetMinutes);
        var done = await db.OrderDeliveries.AsNoTracking()
            .Where(d => d.PartnerId == partner.Id && d.Status == DeliveryStatus.Delivered)
            .Select(d => new { d.DeliveredAt, d.PartnerPayPaise, d.CollectedPaise, d.CollectedMethod })
            .ToListAsync(ct);
        var today = done.Where(d => d.DeliveredAt >= startOfToday).ToList();
        var active = await db.DeliveryAssignments.CountAsync(
            a => a.PartnerId == partner.Id && a.Status == AssignmentStatus.Accepted, ct);
        var offers = await db.DeliveryAssignments.CountAsync(
            a => a.PartnerId == partner.Id && a.Status == AssignmentStatus.Offered && a.ExpiresAt > now, ct);
        return new PartnerSummaryDto(
            partner.IsAvailable,
            partner.IsVerified,
            today.Count,
            today.Sum(d => d.PartnerPayPaise ?? 0),
            today.Where(d => d.CollectedMethod == PaymentMethod.Cash).Sum(d => d.CollectedPaise ?? 0),
            done.Count,
            done.Sum(d => d.PartnerPayPaise ?? 0),
            active,
            offers);
    }

    private async Task<List<PartnerDeliveryDto>> PartnerDtosAsync(DeliveryPartner partner, List<string> ids,
        CancellationToken ct)
    {
        if (ids.Count == 0) return [];
        var deliveries = await Full.AsNoTracking().Where(d => ids.Contains(d.OrderId)).ToListAsync(ct);
        var settings = await SettingsAsync(ct);
        var restaurant = await db.Settings.AsNoTracking().SingleAsync(ct);
        var live = tracking.PositionOf(partner);
        var result = new List<PartnerDeliveryDto>();
        foreach (var d in deliveries.OrderBy(d => ids.IndexOf(d.OrderId)))
        {
            var assignment = d.Assignments.Where(a => a.PartnerId == partner.Id)
                .OrderByDescending(a => a.AssignedAt).FirstOrDefault();
            if (assignment == null) continue;
            var accepted = assignment.Status is AssignmentStatus.Accepted or AssignmentStatus.Completed;
            var route = assignment.Status == AssignmentStatus.Accepted
                ? await tracking.RouteFor(d, partner.VehicleType, live,
                    d.Order.Status == OrderStatus.ReadyToServe ? null : d.Order.EstimatedReadyAt, ct)
                : null;
            int? toPickup = live == null
                ? null
                : (int)Math.Round(GeofenceRules.Distance(live.Latitude, live.Longitude, d.PickupLatitude, d.PickupLongitude));
            var travelMetres = (toPickup ?? 0) * DeliveryRules.RoadFactor + d.DistanceMeters * DeliveryRules.RoadFactor;
            var minutes = route != null
                ? (int)Math.Ceiling(route.EtaSeconds / 60.0)
                : (int)Math.Ceiling(travelMetres / DeliveryRules.AssumedSpeed(partner.VehicleType) / 60.0);
            var due = AmountDue(d);
            result.Add(new PartnerDeliveryDto(
                d.OrderId,
                EnumNames.ToName(assignment.Status),
                EnumNames.ToName(d.Status),
                EnumNames.ToName(d.Order.Status),
                assignment.Status == AssignmentStatus.Offered ? assignment.ExpiresAt : null,
                new PlaceDto(restaurant.Name, d.PickupLatitude, d.PickupLongitude, restaurant.Address,
                    string.IsNullOrWhiteSpace(restaurant.Phone) ? null : restaurant.Phone),
                // Before accepting, the partner sees the area, not the door.
                accepted
                    ? Destination(d)
                    : new DestinationDto("Customer", d.Latitude, d.Longitude, AreaOf(d.Address), d.Landmark),
                accepted && assignment.Status == AssignmentStatus.Accepted ? d.CustomerPhone : null,
                d.DistanceMeters,
                toPickup,
                Math.Max(1, minutes),
                due,
                d.Order.TotalPaise,
                due > 0 ? "cashOnDelivery" : "paid",
                d.Order.Lines.Sum(l => l.Quantity),
                [.. d.Order.Lines.OrderBy(l => l.LineNo).Select(l => $"{l.Quantity} × {l.Name}")],
                accepted ? d.Order.SpecialInstructions : "",
                d.PartnerPayPaise ?? DeliveryRules.PartnerPay(settings, d.DistanceMeters),
                d.Order.CreatedAt,
                d.Order.Status == OrderStatus.ReadyToServe || DeliveryRules.IsPickedUp(d.Status)
                    ? d.Order.History.Where(h => h.Status == OrderStatus.ReadyToServe).Select(h => (DateTime?)h.At).Max()
                    : d.Order.EstimatedReadyAt,
                d.PickedUpAt,
                d.DeliveredAt,
                route));
        }
        return result;
    }

    /// The last parts of an address (area, city), without the house number.
    private static string AreaOf(string address)
    {
        var parts = address.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return parts.Length <= 2 ? "Address shown after you accept" : string.Join(", ", parts.TakeLast(2));
    }

    // ------------------------------------------------------------- actions

    /// The partner's live assignment on [orderId], tracked, with its delivery.
    private async Task<(DeliveryPartner Partner, OrderDelivery Delivery, OrderDeliveryAssignment Assignment)>
        PartnerAssignmentAsync(string orderId, AssignmentStatus expected, CancellationToken ct)
    {
        var partner = await caller.RequirePartnerAsync(ct);
        var delivery = await LoadAsync(orderId, ct, track: true);
        var assignment = delivery.Assignments.FirstOrDefault(a => a.PartnerId == partner.Id && a.Status == expected);
        if (assignment == null)
        {
            var had = delivery.Assignments.Where(a => a.PartnerId == partner.Id)
                .OrderByDescending(a => a.AssignedAt).FirstOrDefault();
            throw had switch
            {
                null => ApiException.NotFound("Delivery not found."),
                { Status: AssignmentStatus.Expired } => ApiException.Conflict("offerExpired", "This request has expired."),
                { Status: AssignmentStatus.Withdrawn } => ApiException.Conflict("offerWithdrawn",
                    "The restaurant gave this delivery to another partner."),
                { Status: AssignmentStatus.Cancelled } => ApiException.Conflict("deliveryCancelled",
                    "This order was cancelled."),
                _ => ApiException.Conflict("invalidStep", "This delivery is not at that step."),
            };
        }
        return (partner, delivery, assignment);
    }

    private void AddHistory(OrderDelivery delivery, DeliveryStatus status, string by, string remarks = "")
    {
        var now = Now;
        delivery.Status = status;
        delivery.UpdatedAt = now;
        delivery.History.Add(new OrderDeliveryStatusChange
        {
            OrderId = delivery.OrderId,
            Status = status,
            UpdatedBy = by,
            UpdatedAt = now,
            Remarks = remarks,
        });
        notifier.Queue(delivery.OrderId, status);
    }

    private async Task SaveAsync(CancellationToken ct)
    {
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateConcurrencyException)
        {
            throw ApiException.Conflict("conflict", "This delivery just changed. Refresh and try again.");
        }
        await notifier.FlushAsync(ct);
    }

    public async Task<PartnerDeliveryDto> AcceptAsync(string orderId, CancellationToken ct)
    {
        var (partner, delivery, assignment) = await PartnerAssignmentAsync(orderId, AssignmentStatus.Offered, ct);
        var now = Now;
        if (assignment.ExpiresAt <= now) throw ApiException.Conflict("offerExpired", "This request has expired.");
        if (delivery.Order.Status == OrderStatus.Cancelled)
        {
            throw ApiException.Conflict("deliveryCancelled", "This order was cancelled.");
        }
        assignment.Status = AssignmentStatus.Accepted;
        assignment.RespondedAt = now;
        assignment.AcceptedAt = now;
        delivery.PartnerId = partner.Id;
        delivery.AssignedAt = now;
        delivery.NoPartnerSince = null;
        AddHistory(delivery, DeliveryStatus.Assigned, partner.Name, $"Accepted by {partner.Name}");
        db.TrackingSessions.Add(new DeliveryTrackingSession
        {
            OrderId = orderId,
            PartnerId = partner.Id,
            StartedAt = now,
            IsActive = true,
        });
        await SaveAsync(ct);
        return await PartnerOrderAsync(orderId, ct);
    }

    public async Task RejectAsync(string orderId, RejectOfferRequest request, CancellationToken ct)
    {
        var (partner, _, assignment) = await PartnerAssignmentAsync(orderId, AssignmentStatus.Offered, ct);
        var reason = (request.Reason ?? "").Trim();
        if (reason.Length > 120) reason = reason[..120];
        await DeclineAsync(assignment, partner, reason.Length == 0 ? "Declined" : reason, ct);
        await SaveAsync(ct);
    }

    /// Marks [offer] declined and puts its delivery back to waiting for a
    /// partner (automatic assignment then asks the next one). Not saved.
    private async Task DeclineAsync(OrderDeliveryAssignment offer, DeliveryPartner partner, string reason,
        CancellationToken ct)
    {
        var now = Now;
        offer.Status = AssignmentStatus.Rejected;
        offer.RespondedAt = now;
        offer.EndedAt = now;
        offer.Remarks = reason;
        var delivery = await db.OrderDeliveries.Include(d => d.History)
            .FirstAsync(d => d.OrderId == offer.OrderId, ct);
        if (delivery.Status == DeliveryStatus.Offered)
        {
            AddHistory(delivery, DeliveryStatus.Pending, partner.Name, $"Declined by {partner.Name}: {reason}");
        }
    }

    public async Task<PartnerDeliveryDto> ArrivedAtRestaurantAsync(string orderId, CancellationToken ct)
    {
        var (partner, delivery, assignment) = await PartnerAssignmentAsync(orderId, AssignmentStatus.Accepted, ct);
        if (delivery.Status != DeliveryStatus.Assigned)
        {
            throw ApiException.Conflict("invalidStep", "You have already marked your arrival.");
        }
        RequireNear(partner, delivery.PickupLatitude, delivery.PickupLongitude, "notAtRestaurant",
            "You are not at the restaurant yet.");
        assignment.ArrivedAtRestaurantAt = Now;
        AddHistory(delivery, DeliveryStatus.ArrivedAtRestaurant, partner.Name);
        await SaveAsync(ct);
        return await PartnerOrderAsync(orderId, ct);
    }

    public async Task<PartnerDeliveryDto> PickUpAsync(string orderId, CancellationToken ct)
    {
        var (partner, delivery, assignment) = await PartnerAssignmentAsync(orderId, AssignmentStatus.Accepted, ct);
        if (delivery.Status is not (DeliveryStatus.Assigned or DeliveryStatus.ArrivedAtRestaurant))
        {
            throw ApiException.Conflict("invalidStep", "This order was already picked up.");
        }
        if (delivery.Order.Status != OrderStatus.ReadyToServe)
        {
            throw ApiException.Conflict("notReady",
                "The kitchen has not marked this order ready yet. Ask the restaurant staff.");
        }
        RequireNear(partner, delivery.PickupLatitude, delivery.PickupLongitude, "notAtRestaurant",
            "You are not at the restaurant yet.");
        var now = Now;
        assignment.ArrivedAtRestaurantAt ??= now;
        assignment.PickedUpAt = now;
        delivery.PickedUpAt = now;
        AddHistory(delivery, DeliveryStatus.PickedUp, partner.Name);
        // The next route goes to the customer.
        tracking.Forget(orderId, null);
        await SaveAsync(ct);
        return await PartnerOrderAsync(orderId, ct);
    }

    public async Task<PartnerDeliveryDto> ArrivedAtCustomerAsync(string orderId, CancellationToken ct)
    {
        var (partner, delivery, assignment) = await PartnerAssignmentAsync(orderId, AssignmentStatus.Accepted, ct);
        if (delivery.Status is not (DeliveryStatus.PickedUp or DeliveryStatus.OnTheWay or DeliveryStatus.ArrivingSoon))
        {
            throw ApiException.Conflict("invalidStep", "Pick up the order first.");
        }
        RequireNear(partner, delivery.Latitude, delivery.Longitude, "notAtCustomer",
            "You are not at the delivery address yet.");
        assignment.ArrivedAtCustomerAt = Now;
        AddHistory(delivery, DeliveryStatus.ArrivedAtCustomer, partner.Name);
        await SaveAsync(ct);
        return await PartnerOrderAsync(orderId, ct);
    }

    /// The handover: the customer's code, the money taken at the door (cash
    /// on delivery, recorded on the bill under the partner's name), then the
    /// order is delivered and tracking stops.
    public async Task<PartnerDeliveryDto> CompleteAsync(string orderId, CompleteDeliveryRequest request,
        CancellationToken ct)
    {
        var (partner, delivery, assignment) = await PartnerAssignmentAsync(orderId, AssignmentStatus.Accepted, ct);
        if (!DeliveryRules.IsPickedUp(delivery.Status) || delivery.Status == DeliveryStatus.Delivered)
        {
            throw ApiException.Conflict("invalidStep", "Pick up the order first.");
        }
        RequireNear(partner, delivery.Latitude, delivery.Longitude, "notAtCustomer",
            "You are not at the delivery address yet.");
        if (delivery.HandoverAttempts >= DeliveryRules.MaxHandoverAttempts)
        {
            throw new ApiException(StatusCodes.Status429TooManyRequests, "codeLocked",
                "Too many wrong codes. Call the restaurant to complete this delivery.");
        }
        var code = new string((request.Code ?? "").Where(char.IsAsciiDigit).ToArray());
        if (code != delivery.HandoverCode)
        {
            delivery.HandoverAttempts++;
            await db.SaveChangesAsync(ct);
            var left = DeliveryRules.MaxHandoverAttempts - delivery.HandoverAttempts;
            throw ApiException.BadRequest("invalidCode",
                left > 0 ? $"That code is not correct. {left} attempt{(left == 1 ? "" : "s")} left."
                    : "That code is not correct. Call the restaurant to complete this delivery.");
        }

        var now = Now;
        var invoice = delivery.Order.Invoice;
        var due = invoice?.OutstandingPaise ?? 0;
        if (due > 0)
        {
            if (!EnumNames.TryParse<PaymentMethod>(request.Method, out var method) ||
                method is not (PaymentMethod.Cash or PaymentMethod.Upi))
            {
                throw ApiException.Validation("method", "Choose how the customer paid: cash or UPI.");
            }
            if (request.Amount != due)
            {
                throw ApiException.Validation("amount",
                    $"Collect the full amount due ({Currencies.Format(due, invoice!.Payments.FirstOrDefault()?.Currency ?? Currencies.Default)}).");
            }
            var settings = await db.Settings.AsNoTracking().SingleAsync(ct);
            var number = await db.NextValueAsync(Data.AppDbContext.PaymentSequence, ct);
            invoice!.Payments.Add(new Payment
            {
                Id = $"PAY{number:D6}",
                InvoiceId = invoice.Id,
                OrderId = invoice.OrderId,
                AmountPaise = due,
                Currency = settings.Currency,
                Method = method,
                MethodDetail = method == PaymentMethod.Cash ? "Cash on delivery" : "UPI on delivery",
                Status = PaymentStatus.Succeeded,
                Provider = DeliveryProvider,
                Reference = "",
                IdempotencyKey = $"delivery-{orderId}",
                RecordedByName = $"{partner.Name} (delivery partner)",
                CreatedAt = now,
                UpdatedAt = now,
                ConfirmedAt = now,
            });
            invoice.UpdatedAt = now;
            invoice.UpdateSettled();
            delivery.CollectedPaise = due;
            delivery.CollectedMethod = method;
        }

        var deliverySettings = await SettingsAsync(ct);
        delivery.DeliveredAt = now;
        delivery.PartnerPayPaise = DeliveryRules.PartnerPay(deliverySettings, delivery.DistanceMeters);
        AddHistory(delivery, DeliveryStatus.Delivered, partner.Name, "Handover code confirmed");
        assignment.Status = AssignmentStatus.Completed;
        assignment.ArrivedAtCustomerAt ??= now;
        assignment.DeliveredAt = now;
        assignment.EndedAt = now;
        // The kitchen flow ends too: the order is served.
        delivery.Order.Status = OrderStatus.Served;
        delivery.Order.History.Add(new OrderStatusChange
        {
            OrderId = orderId,
            Status = OrderStatus.Served,
            At = now,
            ChangedByName = $"{partner.Name} (delivery partner)",
            Reason = "Delivered",
        });
        await EndTrackingAsync(orderId, "delivered", ct);
        await SaveAsync(ct);
        tracking.Forget(orderId, partner.Id);
        if (invoice != null) await events.BillChanged(invoice, delivery.Order.GuestSessionId);
        return await PartnerOrderAsync(orderId, ct);
    }

    /// Ends the active tracking session of [orderId] (not saved).
    public async Task EndTrackingAsync(string orderId, string reason, CancellationToken ct)
    {
        var now = Now;
        var sessions = await db.TrackingSessions.Where(s => s.OrderId == orderId && s.IsActive).ToListAsync(ct);
        foreach (var session in sessions)
        {
            session.IsActive = false;
            session.EndedAt = now;
            session.EndReason = reason;
        }
    }

    /// Refuses a step claimed far from where it happens, when the partner's
    /// position is fresh. A partner without a recent position is not
    /// blocked (GPS can drop out indoors).
    private void RequireNear(DeliveryPartner partner, double lat, double lng, string code, string message)
    {
        var live = tracking.PositionOf(partner);
        if (live == null || Now - live.RecordedAt > DeliveryRules.StaleAfter) return;
        var distance = GeofenceRules.Distance(live.Latitude, live.Longitude, lat, lng);
        if (distance - live.Accuracy > PresenceMeters)
        {
            throw ApiException.Conflict(code, $"{message} You are about {distance / 1000:0.#} km away.");
        }
    }
}
