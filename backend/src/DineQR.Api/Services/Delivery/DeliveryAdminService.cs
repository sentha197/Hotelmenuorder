using DineQR.Api.Contracts;
using DineQR.Api.Data;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using Microsoft.EntityFrameworkCore;
using Npgsql;

namespace DineQR.Api.Services.Delivery;

/// The restaurant's side of delivery: settings, delivery partners, the board
/// of open deliveries, assigning (by hand or automatically) and history.
public sealed class DeliveryAdminService(
    AppDbContext db,
    CurrentCaller caller,
    DeliveryService deliveries,
    TrackingService tracking,
    PartnerAuthService partnerAuth,
    DeliveryNotifier notifier,
    DeliveryOptions options,
    IRouteProvider routes,
    ISmsSender sms,
    AuditTrail audit,
    TimeProvider clock,
    ILogger<DeliveryAdminService> logger)
{
    private DateTime Now => clock.GetUtcNow().UtcDateTime;

    // ------------------------------------------------------------ settings

    public async Task<DeliverySettingsDto> SettingsAsync(CancellationToken ct)
    {
        await caller.RequireAsync(Permission.ViewDeliveries, ct);
        return ToDto(await deliveries.SettingsAsync(ct));
    }

    private DeliverySettingsDto ToDto(DeliverySettings s) => new(
        s.Enabled, s.PickupLatitude, s.PickupLongitude, s.MaxDistanceMeters, s.AutoAssign,
        s.AssignmentRadiusMeters, s.OfferTimeoutSeconds, s.PartnerBasePayPaise, s.PartnerPerKmPaise,
        s.UpdatedAt == default ? null : s.UpdatedAt, s.UpdatedByName, routes.Configured, sms.CanSend);

    public async Task<DeliverySettingsDto> SaveSettingsAsync(DeliverySettingsDto dto, CancellationToken ct)
    {
        var staff = await caller.RequireAsync(Permission.ManageDeliveries, ct);
        var hasPoint = dto.PickupLatitude != null || dto.PickupLongitude != null;
        if (hasPoint && !GeofenceRules.IsValidPoint(dto.PickupLatitude, dto.PickupLongitude))
        {
            throw ApiException.Validation("pickup", "Choose a valid pickup location.");
        }
        if (dto.Enabled && !hasPoint)
        {
            throw ApiException.Validation("pickup", "Set the restaurant's pickup location before switching delivery on.");
        }
        if (dto.MaxDistance is < 500 or > 50_000)
        {
            throw ApiException.Validation("maxDistance", "The delivery distance must be between 0.5 and 50 km.");
        }
        if (dto.AssignmentRadius is < 500 or > 50_000)
        {
            throw ApiException.Validation("assignmentRadius", "The partner search radius must be between 0.5 and 50 km.");
        }
        if (dto.OfferTimeout is < 20 or > 600)
        {
            throw ApiException.Validation("offerTimeout", "Partners must have between 20 seconds and 10 minutes to accept.");
        }
        if (dto.PartnerBasePay is < 0 or > 1_000_000 || dto.PartnerPerKm is < 0 or > 100_000)
        {
            throw ApiException.Validation("partnerPay", "Enter a valid partner pay.");
        }
        var settings = await db.DeliverySettings.FirstOrDefaultAsync(ct);
        if (settings == null)
        {
            settings = new DeliverySettings();
            db.DeliverySettings.Add(settings);
        }
        settings.Enabled = dto.Enabled;
        settings.PickupLatitude = dto.PickupLatitude;
        settings.PickupLongitude = dto.PickupLongitude;
        settings.MaxDistanceMeters = dto.MaxDistance;
        settings.AutoAssign = dto.AutoAssign;
        settings.AssignmentRadiusMeters = dto.AssignmentRadius;
        settings.OfferTimeoutSeconds = dto.OfferTimeout;
        settings.PartnerBasePayPaise = dto.PartnerBasePay;
        settings.PartnerPerKmPaise = dto.PartnerPerKm;
        settings.UpdatedAt = Now;
        settings.UpdatedByName = staff.FullName;
        audit.Record(staff, "delivery.settings",
            $"Delivery {(dto.Enabled ? "on" : "off")}, up to {dto.MaxDistance / 1000.0:0.#} km, " +
            $"automatic assignment {(dto.AutoAssign ? "on" : "off")}");
        await db.SaveChangesAsync(ct);
        return ToDto(settings);
    }

    // ------------------------------------------------------------ partners

    public async Task<List<StaffPartnerDto>> PartnersAsync(CancellationToken ct)
    {
        await caller.RequireAsync(Permission.ViewDeliveries, ct);
        var partners = await db.DeliveryPartners.AsNoTracking().OrderBy(p => p.Name).ToListAsync(ct);
        var live = await db.DeliveryAssignments.AsNoTracking()
            .Where(a => a.Status == AssignmentStatus.Accepted)
            .Join(db.OrderDeliveries, a => a.OrderId, d => d.OrderId, (a, d) => new { a.PartnerId, a.OrderId, d.Status })
            .ToListAsync(ct);
        var settings = await db.Settings.AsNoTracking().SingleAsync(ct);
        var startOfToday = Now.AddMinutes(settings.UtcOffsetMinutes).Date.AddMinutes(-settings.UtcOffsetMinutes);
        var today = await db.OrderDeliveries.AsNoTracking()
            .Where(d => d.Status == DeliveryStatus.Delivered && d.DeliveredAt >= startOfToday && d.PartnerId != null)
            .GroupBy(d => d.PartnerId!.Value)
            .Select(g => new { g.Key, Count = g.Count() })
            .ToDictionaryAsync(g => g.Key, g => g.Count, ct);
        var now = Now;
        return partners.Select(p =>
        {
            var active = live.FirstOrDefault(l => l.PartnerId == p.Id);
            return new StaffPartnerDto(p.ToDto(), tracking.PositionOf(p)?.ToDto(now), active?.OrderId,
                active == null ? null : EnumNames.ToName(active.Status), today.GetValueOrDefault(p.Id));
        }).ToList();
    }

    public async Task<PartnerDto> CreatePartnerAsync(CreatePartnerRequest request, CancellationToken ct)
    {
        var staff = await caller.RequireAsync(Permission.ManageDeliveries, ct);
        var (name, vehicle, number) = DeliveryValidation.Profile(request.Name, request.VehicleType, request.VehicleNumber);
        var phone = partnerAuth.Normalize(request.Phone);
        if (await db.DeliveryPartners.AnyAsync(p => p.PhoneNumber == phone, ct))
        {
            throw ApiException.Conflict("phoneTaken", "A delivery partner with this number already exists.");
        }
        var now = Now;
        var partner = new DeliveryPartner
        {
            Name = name,
            PhoneNumber = phone,
            VehicleType = vehicle,
            VehicleNumber = number,
            IsVerified = request.Verified,
            CreatedAt = now,
            UpdatedAt = now,
            CreatedByName = staff.FullName,
        };
        db.DeliveryPartners.Add(partner);
        audit.Record(staff, "delivery.partner_create", $"Added delivery partner {name}");
        await db.SaveChangesAsync(ct);
        await notifier.PartnersChangedAsync();
        return partner.ToDto();
    }

    public async Task<PartnerDto> UpdatePartnerAsync(long id, UpdatePartnerRequest request, CancellationToken ct)
    {
        var staff = await caller.RequireAsync(Permission.ManageDeliveries, ct);
        var partner = await db.DeliveryPartners.FirstOrDefaultAsync(p => p.Id == id, ct)
                      ?? throw ApiException.NotFound("Delivery partner not found.");
        var (name, vehicle, number) = DeliveryValidation.Profile(
            request.Name ?? partner.Name,
            request.VehicleType ?? EnumNames.ToName(partner.VehicleType),
            request.VehicleNumber ?? partner.VehicleNumber);
        var changes = new List<string>();
        partner.Name = name;
        partner.VehicleType = vehicle;
        partner.VehicleNumber = number;
        if (request.ProfileImage != null) partner.ProfileImage = ValidImageUrl(request.ProfileImage);
        if (request.Verified is { } verified && verified != partner.IsVerified)
        {
            partner.IsVerified = verified;
            if (!verified) partner.IsAvailable = false;
            changes.Add(verified ? "verified" : "unverified");
        }
        var deactivated = false;
        if (request.Active is { } active && active != partner.IsActive)
        {
            if (!active && await db.DeliveryAssignments.AnyAsync(
                    a => a.PartnerId == id && a.Status == AssignmentStatus.Accepted, ct))
            {
                throw ApiException.Conflict("deliveryInProgress",
                    "This partner is delivering an order. Reassign it before deactivating them.");
            }
            partner.IsActive = active;
            if (!active) partner.IsAvailable = false;
            deactivated = !active;
            changes.Add(active ? "reactivated" : "deactivated");
        }
        partner.UpdatedAt = Now;
        if (deactivated || !partner.IsVerified)
        {
            // Pending offers to them are withdrawn.
            var offers = await db.DeliveryAssignments
                .Where(a => a.PartnerId == id && a.Status == AssignmentStatus.Offered).ToListAsync(ct);
            foreach (var offer in offers) await WithdrawAsync(offer, staff.FullName, "Partner unavailable", ct);
        }
        audit.Record(staff, "delivery.partner_update",
            $"Updated delivery partner {partner.Name}{(changes.Count > 0 ? $" ({string.Join(", ", changes)})" : "")}");
        await db.SaveChangesAsync(ct);
        if (deactivated) await partnerAuth.RevokeAllAsync(id, ct);
        await notifier.FlushAsync(ct);
        await notifier.PartnersChangedAsync();
        return partner.ToDto();
    }

    public static string ValidImageUrl(string url)
    {
        var value = url.Trim();
        if (value.Length == 0) return "";
        if (value.Length > 500 || !Uri.TryCreate(value, UriKind.Absolute, out var uri) || uri.Scheme != "https")
        {
            throw ApiException.Validation("profileImage", "Use an https:// photo link.");
        }
        return value;
    }

    // --------------------------------------------------------------- board

    public async Task<List<StaffDeliveryDto>> ActiveAsync(CancellationToken ct)
    {
        await caller.RequireAsync(Permission.ViewDeliveries, ct);
        var ids = await db.OrderDeliveries.AsNoTracking()
            .Where(d => d.Status != DeliveryStatus.Delivered && d.Status != DeliveryStatus.Cancelled)
            .OrderBy(d => d.CreatedAt).Select(d => d.OrderId).Take(300).ToListAsync(ct);
        return await StaffDtosAsync(ids, ct);
    }

    public async Task<List<StaffDeliveryDto>> HistoryAsync(DateTime? from, DateTime? to, CancellationToken ct)
    {
        await caller.RequireAsync(Permission.ViewDeliveries, ct);
        var start = from ?? Now.AddDays(-7);
        var end = to ?? DateTime.MaxValue;
        var ids = await db.OrderDeliveries.AsNoTracking()
            .Where(d => (d.Status == DeliveryStatus.Delivered || d.Status == DeliveryStatus.Cancelled) &&
                        d.CreatedAt >= start && d.CreatedAt < end)
            .OrderByDescending(d => d.CreatedAt).Select(d => d.OrderId).Take(500).ToListAsync(ct);
        return await StaffDtosAsync(ids, ct);
    }

    public async Task<StaffDeliveryDto> DeliveryAsync(string orderId, CancellationToken ct)
    {
        await caller.RequireAsync(Permission.ViewDeliveries, ct);
        return (await StaffDtosAsync([orderId], ct)).FirstOrDefault()
               ?? throw ApiException.NotFound("Delivery not found.");
    }

    public async Task<List<DeliveryPartnerLocation>> TrailAsync(string orderId, CancellationToken ct)
    {
        await caller.RequireAsync(Permission.ViewDeliveries, ct);
        return await tracking.TrailAsync(orderId, ct);
    }

    private async Task<List<StaffDeliveryDto>> StaffDtosAsync(List<string> ids, CancellationToken ct)
    {
        if (ids.Count == 0) return [];
        var list = await db.OrderDeliveries.AsNoTracking()
            .Include(d => d.Order).ThenInclude(o => o.Invoice!).ThenInclude(i => i.Payments)
            .Include(d => d.Partner)
            .Include(d => d.Assignments).ThenInclude(a => a.Partner)
            .Include(d => d.History)
            .AsSplitQuery()
            .Where(d => ids.Contains(d.OrderId))
            .ToListAsync(ct);
        var issues = await db.DeliveryMessages.AsNoTracking()
            .Where(m => ids.Contains(m.OrderId) && m.Kind == "issue")
            .GroupBy(m => m.OrderId).Select(g => new { g.Key, Count = g.Count() })
            .ToDictionaryAsync(g => g.Key, g => g.Count, ct);
        var now = Now;
        var result = new List<StaffDeliveryDto>();
        foreach (var d in list.OrderBy(d => ids.IndexOf(d.OrderId)))
        {
            var tracked = DeliveryRules.IsTracked(d.Status) && d.Partner != null;
            var live = tracked ? tracking.PositionOf(d.Partner!) : null;
            var route = tracked
                ? await tracking.RouteFor(d, d.Partner!.VehicleType, live,
                    d.Order.Status == OrderStatus.ReadyToServe ? null : d.Order.EstimatedReadyAt, ct)
                : null;
            result.Add(new StaffDeliveryDto(
                d.OrderId,
                EnumNames.ToName(d.Status),
                DeliveryRules.Label(d.Status),
                EnumNames.ToName(d.Order.Status),
                d.Order.CreatedAt,
                d.Order.TotalPaise,
                d.Order.Invoice?.OutstandingPaise ?? 0,
                new DestinationDto(d.CustomerName, d.Latitude, d.Longitude, d.Address, d.Landmark),
                d.CustomerPhone,
                d.DistanceMeters,
                d.Partner?.ToDto(),
                live?.ToDto(now),
                route,
                [.. d.Assignments.OrderByDescending(a => a.AssignedAt).Select(a => a.ToDto())],
                [.. d.History.OrderBy(h => h.UpdatedAt).Select(h => h.ToDto())],
                issues.GetValueOrDefault(d.OrderId),
                d.DeliveredAt,
                d.CollectedPaise,
                d.CollectedMethod is { } m ? EnumNames.ToName(m) : null,
                d.NoPartnerSince != null && d.Status == DeliveryStatus.Pending));
        }
        return result;
    }

    // ---------------------------------------------------------- assigning

    /// Offers [orderId] to the chosen partner (who must accept), replacing
    /// any partner it was offered or given to who has not picked it up yet.
    public async Task<StaffDeliveryDto> AssignAsync(string orderId, AssignPartnerRequest request, CancellationToken ct)
    {
        var staff = await caller.RequireAsync(Permission.ManageDeliveries, ct);
        if (!long.TryParse(request.PartnerId, out var partnerId))
        {
            throw ApiException.Validation("partnerId", "Choose a delivery partner.");
        }
        var delivery = await db.OrderDeliveries.Include(d => d.Order).Include(d => d.Assignments).Include(d => d.History)
                           .FirstOrDefaultAsync(d => d.OrderId == orderId, ct)
                       ?? throw ApiException.NotFound("Delivery not found.");
        RequireAssignable(delivery);
        var partner = await db.DeliveryPartners.FirstOrDefaultAsync(p => p.Id == partnerId, ct)
                      ?? throw ApiException.NotFound("Delivery partner not found.");
        if (!partner.IsActive || !partner.IsVerified)
        {
            throw ApiException.Conflict("partnerUnavailable", $"{partner.Name} is not verified or not active.");
        }
        if (!partner.IsAvailable)
        {
            throw ApiException.Conflict("partnerOffline", $"{partner.Name} is offline. Choose an online partner.");
        }
        var current = delivery.Assignments.FirstOrDefault(a =>
            a.Status is AssignmentStatus.Offered or AssignmentStatus.Accepted);
        if (current?.PartnerId == partnerId)
        {
            throw ApiException.Conflict("alreadyAssigned", $"This delivery is already with {partner.Name}.");
        }
        if (await db.DeliveryAssignments.AnyAsync(a => a.PartnerId == partnerId &&
                (a.Status == AssignmentStatus.Offered || a.Status == AssignmentStatus.Accepted), ct))
        {
            throw ApiException.Conflict("partnerBusy", $"{partner.Name} already has a delivery or a pending request.");
        }
        if (current != null) await WithdrawAsync(current, staff.FullName, "Reassigned by the restaurant", ct);
        var settings = await deliveries.SettingsAsync(ct);
        // Someone chose this partner: give them at least two minutes.
        Offer(delivery, partner, automatic: false, staff.FullName, Math.Max(settings.OfferTimeoutSeconds, 120));
        audit.Record(staff, "delivery.assign", $"Offered order {orderId} to {partner.Name}", orderId);
        await SaveAssignmentAsync(ct);
        return await DeliveryAsync(orderId, ct);
    }

    /// Takes the delivery back from its partner (before pickup).
    public async Task<StaffDeliveryDto> UnassignAsync(string orderId, CancellationToken ct)
    {
        var staff = await caller.RequireAsync(Permission.ManageDeliveries, ct);
        var delivery = await db.OrderDeliveries.Include(d => d.Assignments).Include(d => d.History)
                           .FirstOrDefaultAsync(d => d.OrderId == orderId, ct)
                       ?? throw ApiException.NotFound("Delivery not found.");
        if (DeliveryRules.IsPickedUp(delivery.Status) || DeliveryRules.IsFinished(delivery.Status))
        {
            throw ApiException.Conflict("pickedUp", "The partner already has the order: it cannot be taken back now.");
        }
        var current = delivery.Assignments.FirstOrDefault(a =>
            a.Status is AssignmentStatus.Offered or AssignmentStatus.Accepted)
            ?? throw ApiException.Conflict("notAssigned", "No partner has this delivery.");
        await WithdrawAsync(current, staff.FullName, "Taken back by the restaurant", ct);
        // Automatic assignment waits a moment before trying again.
        delivery.NoPartnerSince = Now;
        audit.Record(staff, "delivery.unassign", $"Took order {orderId} back from its delivery partner", orderId);
        await SaveAssignmentAsync(ct);
        return await DeliveryAsync(orderId, ct);
    }

    /// Asks automatic assignment to look for a partner now.
    public async Task<StaffDeliveryDto> AutoAssignNowAsync(string orderId, CancellationToken ct)
    {
        var staff = await caller.RequireAsync(Permission.ManageDeliveries, ct);
        var delivery = await db.OrderDeliveries.Include(d => d.Order).Include(d => d.Assignments).Include(d => d.History)
                           .FirstOrDefaultAsync(d => d.OrderId == orderId, ct)
                       ?? throw ApiException.NotFound("Delivery not found.");
        RequireAssignable(delivery);
        if (delivery.Status != DeliveryStatus.Pending)
        {
            throw ApiException.Conflict("alreadyAssigned", "A partner has already been asked. Take it back first.");
        }
        var settings = await deliveries.SettingsAsync(ct);
        if (!await OfferToBestAsync(delivery, settings, staff.FullName, ct))
        {
            throw ApiException.Conflict("noPartnerAvailable",
                "No online delivery partner is close enough right now. Try again soon or assign one yourself.");
        }
        await SaveAssignmentAsync(ct);
        return await DeliveryAsync(orderId, ct);
    }

    private static void RequireAssignable(OrderDelivery delivery)
    {
        if (delivery.Order.Status is OrderStatus.Cancelled or OrderStatus.Served || DeliveryRules.IsFinished(delivery.Status))
        {
            throw ApiException.Conflict("deliveryClosed", "This delivery is finished.");
        }
        if (delivery.Order.Status == OrderStatus.Placed)
        {
            throw ApiException.Conflict("notConfirmed", "Accept the order before assigning a delivery partner.");
        }
        if (DeliveryRules.IsPickedUp(delivery.Status))
        {
            throw ApiException.Conflict("pickedUp", "The partner already has the order: it cannot be reassigned now.");
        }
    }

    private void Offer(OrderDelivery delivery, DeliveryPartner partner, bool automatic, string by, int seconds)
    {
        var now = Now;
        delivery.Assignments.Add(new OrderDeliveryAssignment
        {
            OrderId = delivery.OrderId,
            PartnerId = partner.Id,
            Status = AssignmentStatus.Offered,
            IsAutomatic = automatic,
            AssignedByName = by,
            AssignedAt = now,
            ExpiresAt = now.AddSeconds(seconds),
        });
        delivery.Status = DeliveryStatus.Offered;
        delivery.NoPartnerSince = null;
        delivery.UpdatedAt = now;
        delivery.History.Add(new OrderDeliveryStatusChange
        {
            OrderId = delivery.OrderId,
            Status = DeliveryStatus.Offered,
            UpdatedBy = by,
            UpdatedAt = now,
            Remarks = $"Offered to {partner.Name}{(automatic ? " (automatic)" : "")}",
        });
        notifier.Queue(delivery.OrderId, DeliveryStatus.Offered, "assignment");
        notifier.QueuePartner(partner.Id, "offer", delivery.OrderId);
    }

    /// Ends [assignment] because the restaurant took it back (not saved).
    private async Task WithdrawAsync(OrderDeliveryAssignment assignment, string by, string reason, CancellationToken ct)
    {
        var now = Now;
        var wasAccepted = assignment.Status == AssignmentStatus.Accepted;
        assignment.Status = AssignmentStatus.Withdrawn;
        assignment.EndedAt = now;
        assignment.Remarks = reason;
        var delivery = await db.OrderDeliveries.Include(d => d.History).FirstAsync(d => d.OrderId == assignment.OrderId, ct);
        if (wasAccepted)
        {
            delivery.PartnerId = null;
            delivery.AssignedAt = null;
            await deliveries.EndTrackingAsync(assignment.OrderId, "reassigned", ct);
            tracking.Forget(assignment.OrderId, assignment.PartnerId);
        }
        delivery.Status = DeliveryStatus.Pending;
        delivery.UpdatedAt = now;
        delivery.History.Add(new OrderDeliveryStatusChange
        {
            OrderId = delivery.OrderId,
            Status = DeliveryStatus.Pending,
            UpdatedBy = by,
            UpdatedAt = now,
            Remarks = reason,
        });
        notifier.Queue(delivery.OrderId, DeliveryStatus.Pending, "assignment");
        notifier.QueuePartner(assignment.PartnerId, "offerWithdrawn", assignment.OrderId);
    }

    private async Task SaveAssignmentAsync(CancellationToken ct)
    {
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException error) when (error.InnerException is PostgresException
                                              { SqlState: PostgresErrorCodes.UniqueViolation })
        {
            // Two people (or the dispatcher) assigned at the same moment.
            throw ApiException.Conflict("assignmentConflict",
                "This delivery or partner was just assigned by someone else. Refresh and try again.");
        }
        catch (DbUpdateConcurrencyException)
        {
            throw ApiException.Conflict("conflict", "This delivery just changed. Refresh and try again.");
        }
        await notifier.FlushAsync(ct);
    }

    // ----------------------------------------------- automatic assignment

    /// The nearest suitable partners to the restaurant, best first: active,
    /// verified, online, free, seen recently, within the search radius, and
    /// not one who declined this order (or let its request expire in the last
    /// few minutes). Ranked by estimated travel time, then by how many
    /// deliveries they did today (spreads the work).
    private async Task<List<DeliveryPartner>> CandidatesAsync(OrderDelivery delivery, DeliverySettings settings,
        CancellationToken ct)
    {
        var now = Now;
        var busy = db.DeliveryAssignments
            .Where(a => a.Status == AssignmentStatus.Offered || a.Status == AssignmentStatus.Accepted)
            .Select(a => a.PartnerId);
        var declined = await db.DeliveryAssignments.AsNoTracking()
            .Where(a => a.OrderId == delivery.OrderId && (a.Status == AssignmentStatus.Rejected ||
                        (a.Status == AssignmentStatus.Expired && a.EndedAt > now.AddMinutes(-3))))
            .Select(a => a.PartnerId).ToListAsync(ct);
        var partners = await db.DeliveryPartners
            .Where(p => p.IsActive && p.IsVerified && p.IsAvailable && !busy.Contains(p.Id))
            .ToListAsync(ct);
        var startOfDay = now.AddHours(-24);
        var load = await db.OrderDeliveries.AsNoTracking()
            .Where(d => d.Status == DeliveryStatus.Delivered && d.DeliveredAt >= startOfDay && d.PartnerId != null)
            .GroupBy(d => d.PartnerId!.Value).Select(g => new { g.Key, Count = g.Count() })
            .ToDictionaryAsync(g => g.Key, g => g.Count, ct);
        return partners
            .Where(p => !declined.Contains(p.Id))
            .Select(p => (Partner: p, Position: tracking.PositionOf(p)))
            .Where(c => c.Position != null && now - c.Position.RecordedAt <= DeliveryRules.FreshForAssignment)
            .Select(c => (c.Partner, Distance: GeofenceRules.Distance(c.Position!.Latitude, c.Position.Longitude,
                delivery.PickupLatitude, delivery.PickupLongitude)))
            .Where(c => c.Distance <= settings.AssignmentRadiusMeters)
            .OrderBy(c => c.Distance * DeliveryRules.RoadFactor / DeliveryRules.AssumedSpeed(c.Partner.VehicleType))
            .ThenBy(c => load.GetValueOrDefault(c.Partner.Id))
            .Select(c => c.Partner)
            .ToList();
    }

    /// Offers the delivery to the best candidate. False when there is none.
    private async Task<bool> OfferToBestAsync(OrderDelivery delivery, DeliverySettings settings, string by,
        CancellationToken ct)
    {
        var candidate = (await CandidatesAsync(delivery, settings, ct)).FirstOrDefault();
        if (candidate == null) return false;
        Offer(delivery, candidate, automatic: true, by, settings.OfferTimeoutSeconds);
        return true;
    }

    /// One pass of the dispatcher: expires unanswered offers, then offers
    /// waiting deliveries to the next partner when automatic assignment is
    /// on. Each delivery is saved on its own, so one conflict (a staff member
    /// assigning at the same moment) never holds up the others.
    public async Task DispatchAsync(CancellationToken ct)
    {
        var now = Now;
        var expired = await db.DeliveryAssignments
            .Where(a => a.Status == AssignmentStatus.Offered && a.ExpiresAt <= now)
            .Include(a => a.Partner)
            .ToListAsync(ct);
        foreach (var offer in expired)
        {
            offer.Status = AssignmentStatus.Expired;
            offer.EndedAt = now;
            offer.Remarks = "No answer in time";
            var delivery = await db.OrderDeliveries.Include(d => d.History)
                .FirstAsync(d => d.OrderId == offer.OrderId, ct);
            if (delivery.Status == DeliveryStatus.Offered)
            {
                delivery.Status = DeliveryStatus.Pending;
                delivery.UpdatedAt = now;
                delivery.History.Add(new OrderDeliveryStatusChange
                {
                    OrderId = delivery.OrderId,
                    Status = DeliveryStatus.Pending,
                    UpdatedBy = "System",
                    UpdatedAt = now,
                    Remarks = $"{offer.Partner.Name} did not answer in time",
                });
                notifier.Queue(delivery.OrderId, DeliveryStatus.Pending, "assignment");
            }
            notifier.QueuePartner(offer.PartnerId, "offerWithdrawn", offer.OrderId);
            await TrySaveAsync(ct);
        }

        var settings = await deliveries.SettingsAsync(ct);
        if (!settings.Enabled || !settings.AutoAssign) return;
        var retryBefore = now.AddSeconds(-30);
        var waiting = await db.OrderDeliveries
            .Include(d => d.Order).Include(d => d.Assignments).Include(d => d.History)
            .Where(d => d.Status == DeliveryStatus.Pending &&
                        (d.Order.Status == OrderStatus.Accepted || d.Order.Status == OrderStatus.Preparing ||
                         d.Order.Status == OrderStatus.ReadyToServe) &&
                        (d.NoPartnerSince == null || d.NoPartnerSince < retryBefore))
            .OrderBy(d => d.CreatedAt)
            .Take(50)
            .ToListAsync(ct);
        foreach (var delivery in waiting)
        {
            if (!await OfferToBestAsync(delivery, settings, "Automatic assignment", ct))
            {
                var first = delivery.NoPartnerSince == null;
                delivery.NoPartnerSince = now;
                if (first) notifier.Queue(delivery.OrderId, DeliveryStatus.Pending, "noPartner");
            }
            await TrySaveAsync(ct);
        }
    }

    private async Task TrySaveAsync(CancellationToken ct)
    {
        try
        {
            await db.SaveChangesAsync(ct);
            await notifier.FlushAsync(ct);
        }
        catch (DbUpdateException error)
        {
            logger.LogInformation("Dispatcher skipped a delivery that changed meanwhile: {Message}",
                error.InnerException?.Message ?? error.Message);
            db.ChangeTracker.Clear();
        }
    }

    /// Deletes GPS points older than the retention period, and spent sign-in
    /// codes and sessions.
    public async Task PurgeAsync(CancellationToken ct)
    {
        var now = Now;
        var points = await db.PartnerLocations
            .Where(l => l.RecordedAt < now.AddDays(-options.LocationRetentionDays))
            .ExecuteDeleteAsync(ct);
        var codes = await db.DeliveryOtpChallenges.Where(c => c.ExpiresAt < now.AddDays(-1)).ExecuteDeleteAsync(ct);
        var sessions = await db.DeliveryPartnerSessions
            .Where(s => s.SessionExpiresAt < now.AddDays(-7) || (s.RevokedAt != null && s.RevokedAt < now.AddDays(-7)))
            .ExecuteDeleteAsync(ct);
        if (points + codes + sessions > 0)
        {
            logger.LogInformation("Delivery clean-up: {Points} GPS points, {Codes} codes, {Sessions} sessions removed",
                points, codes, sessions);
        }
    }

    /// The restaurant cancelled the order: the delivery ends too (not saved;
    /// called inside the order's cancellation).
    public async Task CancelForOrderAsync(Order order, string reason, string by, CancellationToken ct)
    {
        var delivery = await db.OrderDeliveries.Include(d => d.Assignments).Include(d => d.History)
            .FirstOrDefaultAsync(d => d.OrderId == order.Id, ct);
        if (delivery == null || DeliveryRules.IsFinished(delivery.Status)) return;
        var now = Now;
        foreach (var assignment in delivery.Assignments.Where(a =>
                     a.Status is AssignmentStatus.Offered or AssignmentStatus.Accepted))
        {
            assignment.Status = AssignmentStatus.Cancelled;
            assignment.EndedAt = now;
            assignment.Remarks = "Order cancelled";
            notifier.QueuePartner(assignment.PartnerId, "offerWithdrawn", order.Id);
        }
        delivery.Status = DeliveryStatus.Cancelled;
        delivery.CancelledAt = now;
        delivery.UpdatedAt = now;
        delivery.History.Add(new OrderDeliveryStatusChange
        {
            OrderId = order.Id,
            Status = DeliveryStatus.Cancelled,
            UpdatedBy = by,
            UpdatedAt = now,
            Remarks = reason,
        });
        notifier.Queue(order.Id, DeliveryStatus.Cancelled);
        await deliveries.EndTrackingAsync(order.Id, "cancelled", ct);
        tracking.Forget(order.Id, delivery.PartnerId);
    }
}

/// Runs [DeliveryAdminService.DispatchAsync] every few seconds and the
/// clean-up every hour.
public sealed class DeliveryDispatcher(IServiceScopeFactory scopes, DeliveryOptions options,
    ILogger<DeliveryDispatcher> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        var interval = TimeSpan.FromSeconds(Math.Clamp(options.DispatchIntervalSeconds, 1, 60));
        var lastPurge = DateTime.MinValue;
        var lastWarning = DateTime.MinValue;
        using var timer = new PeriodicTimer(interval);
        while (await timer.WaitForNextTickAsync(stoppingToken))
        {
            try
            {
                using var scope = scopes.CreateScope();
                var service = scope.ServiceProvider.GetRequiredService<DeliveryAdminService>();
                await service.DispatchAsync(stoppingToken);
                if (DateTime.UtcNow - lastPurge > TimeSpan.FromHours(1))
                {
                    lastPurge = DateTime.UtcNow;
                    await service.PurgeAsync(stoppingToken);
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception error)
            {
                // Pending migrations, a database restart...: try again next tick,
                // and say so at most every ten minutes.
                if (DateTime.UtcNow - lastWarning > TimeSpan.FromMinutes(10))
                {
                    lastWarning = DateTime.UtcNow;
                    logger.LogWarning(error, "Delivery dispatcher pass failed (is the DeliveryTracking migration applied?)");
                }
            }
        }
    }
}
