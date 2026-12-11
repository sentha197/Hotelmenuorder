using System.Security.Claims;
using DineQR.Api.Contracts;
using DineQR.Api.Data;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.IdentityModel.JsonWebTokens;

namespace DineQR.Api.Services.Delivery;

/// Live delivery tracking (`/hubs/delivery-tracking`).
///
/// Groups:
/// - `track:{orderId}`: the customer of that order, staff with
///   viewDeliveries and the partner delivering it. Joined only through
///   [TrackOrder], which checks the caller may see that order; positions are
///   sent to it only while the delivery is being tracked.
/// - `partner:{id}`: one partner's devices (offers, withdrawals).
/// - `delivery-staff`: staff with viewDeliveries (the live map).
///
/// Partners send positions with [UpdateLocation] (REST fallback:
/// POST /api/v1/delivery-tracking/location).
[Authorize]
public sealed class DeliveryHub(AppDbContext db, TrackingService tracking) : Hub
{
    public const string StaffGroup = "delivery-staff";

    public static string OrderGroup(string orderId) => $"track:{orderId}";

    public static string PartnerGroup(long partnerId) => $"partner:{partnerId}";

    private ClaimsPrincipal User => Context.User!;

    private string? Kind => User.FindFirst(ClaimNames.TokenType)?.Value;

    private long? PartnerId =>
        Kind == ClaimNames.Partner && long.TryParse(User.FindFirst(JwtRegisteredClaimNames.Sub)?.Value, out var id)
            ? id
            : null;

    public override async Task OnConnectedAsync()
    {
        if (PartnerId is { } partner)
        {
            if (!await db.DeliveryPartners.AnyAsync(p => p.Id == partner && p.IsActive))
            {
                Context.Abort();
                return;
            }
            await Groups.AddToGroupAsync(Context.ConnectionId, PartnerGroup(partner));
        }
        else if (await StaffCanViewAsync())
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, StaffGroup);
        }
        await base.OnConnectedAsync();
    }

    /// Starts receiving one order's positions and status changes. False
    /// (and no group) when the caller may not see that order.
    public async Task<bool> TrackOrder(string orderId)
    {
        if (string.IsNullOrWhiteSpace(orderId) || orderId.Length > 20) return false;
        var order = await db.Orders.AsNoTracking().Where(o => o.Id == orderId)
            .Select(o => new { o.TableNumber, o.GuestSessionId }).FirstOrDefaultAsync();
        if (order == null || !OrderTables.IsDelivery(order.TableNumber)) return false;
        var allowed = Kind switch
        {
            ClaimNames.Guest => Guid.TryParse(User.FindFirst(ClaimNames.Session)?.Value, out var session) &&
                                order.GuestSessionId == session,
            ClaimNames.Partner => PartnerId is { } partner && await db.DeliveryAssignments.AnyAsync(a =>
                a.OrderId == orderId && a.PartnerId == partner &&
                (a.Status == AssignmentStatus.Accepted || a.Status == AssignmentStatus.Offered)),
            ClaimNames.Staff => await StaffCanViewAsync(),
            _ => false,
        };
        if (!allowed) return false;
        await Groups.AddToGroupAsync(Context.ConnectionId, OrderGroup(orderId));
        return true;
    }

    public Task StopTracking(string orderId) =>
        Groups.RemoveFromGroupAsync(Context.ConnectionId, OrderGroup(orderId ?? ""));

    /// A partner's GPS reading (or several buffered ones).
    public async Task<LocationAckDto> UpdateLocation(LocationUpdateDto point)
    {
        var partner = PartnerId ?? throw new HubException("Only delivery partners send locations.");
        return await tracking.IngestAsync(partner, [point], Context.ConnectionAborted);
    }

    public async Task<LocationAckDto> UpdateLocations(LocationBatchDto batch)
    {
        var partner = PartnerId ?? throw new HubException("Only delivery partners send locations.");
        return await tracking.IngestAsync(partner, batch.Points ?? [], Context.ConnectionAborted);
    }

    private async Task<bool> StaffCanViewAsync()
    {
        if (Kind != ClaimNames.Staff ||
            !long.TryParse(User.FindFirst(JwtRegisteredClaimNames.Sub)?.Value, out var id))
        {
            return false;
        }
        var staff = await db.Users.AsNoTracking().FirstOrDefaultAsync(u => u.Id == id && u.IsActive);
        return staff != null && RolePermissions.Can(staff, Permission.ViewDeliveries);
    }
}

/// Sends delivery events. Scoped: status changes made inside a request are
/// queued with [Queue] and sent by [FlushAsync] once saved, so nobody hears
/// of a change that was then rolled back.
public sealed class DeliveryNotifier(
    IHubContext<DeliveryHub> hub,
    Notifier events,
    AppDbContext db,
    TimeProvider clock,
    ILogger<DeliveryNotifier> logger)
{
    private readonly List<(string OrderId, DeliveryStatus? Status, string Change)> _queued = [];
    private readonly List<(long PartnerId, string Event, string OrderId)> _partnerQueued = [];

    public void Queue(string orderId, DeliveryStatus? status, string change = "status") =>
        _queued.Add((orderId, status, change));

    public void QueuePartner(long partnerId, string name, string orderId) =>
        _partnerQueued.Add((partnerId, name, orderId));

    /// Sends what was queued: to the order's tracking group, its customer's
    /// and staff's ordinary live updates (so order lists refresh), and the
    /// staff board.
    public async Task FlushAsync(CancellationToken ct = default)
    {
        var queued = _queued.ToList();
        var partners = _partnerQueued.ToList();
        _queued.Clear();
        _partnerQueued.Clear();
        foreach (var group in queued.GroupBy(q => q.OrderId))
        {
            var orderId = group.Key;
            var last = group.Last();
            var order = await db.Orders.AsNoTracking().FirstOrDefaultAsync(o => o.Id == orderId, ct);
            var status = last.Status;
            if (status == null)
            {
                status = await db.OrderDeliveries.AsNoTracking().Where(d => d.OrderId == orderId)
                    .Select(d => (DeliveryStatus?)d.Status).FirstOrDefaultAsync(ct);
            }
            var payload = new
            {
                orderId,
                status = status is { } s ? EnumNames.ToName(s) : null,
                label = status is { } l ? DeliveryRules.Label(l) : null,
                orderStatus = order == null ? null : EnumNames.ToName(order.Status),
                change = last.Change,
                message = status is { } m ? CustomerMessage(m) : null,
                at = clock.GetUtcNow().UtcDateTime,
            };
            await Send(c => c.Group(DeliveryHub.OrderGroup(orderId)).SendAsync("delivery", payload, ct), "delivery");
            await Send(c => c.Group(DeliveryHub.StaffGroup).SendAsync("deliveries", payload, ct), "deliveries");
            if (order != null) await events.OrderChanged(order, "delivery");
        }
        foreach (var (partnerId, name, orderId) in partners)
        {
            await Send(c => c.Group(DeliveryHub.PartnerGroup(partnerId)).SendAsync(name, new { orderId }, ct), name);
        }
    }

    /// The customer-facing notification text for a delivery status, or null
    /// when the change is not worth a notification.
    public static object? CustomerMessage(DeliveryStatus status) => status switch
    {
        DeliveryStatus.Assigned => new { title = "Delivery partner assigned", body = "Your delivery partner is heading to the restaurant." },
        DeliveryStatus.ArrivedAtRestaurant => new { title = "Partner at the restaurant", body = "Your delivery partner is waiting for your order." },
        DeliveryStatus.PickedUp => new { title = "Order picked up", body = "Your order is on its way to you." },
        DeliveryStatus.ArrivingSoon => new { title = "Arriving soon", body = "Your delivery partner is nearby." },
        DeliveryStatus.ArrivedAtCustomer => new { title = "Your delivery partner has arrived", body = "Share your delivery code to collect your order." },
        DeliveryStatus.Delivered => new { title = "Order delivered", body = "Enjoy your meal!" },
        DeliveryStatus.Cancelled => new { title = "Delivery cancelled", body = "Your delivery was cancelled." },
        _ => null,
    };

    public Task LocationAsync(string orderId, LocationDto location, RouteDto? route) =>
        Send(c => c.Group(DeliveryHub.OrderGroup(orderId)).SendAsync("location", new { orderId, location, route }),
            "location");

    public Task PartnerLocationAsync(long partnerId, LocationDto location, string? orderId) =>
        Send(c => c.Group(DeliveryHub.StaffGroup).SendAsync("partnerLocation",
            new { partnerId = partnerId.ToString(), location, orderId }), "partnerLocation");

    public Task MessageAsync(string orderId, DeliveryMessageDto message) =>
        Send(c => c.Group(DeliveryHub.OrderGroup(orderId)).SendAsync("message", new { orderId, message }), "message");

    public Task IssueAsync(string orderId, DeliveryMessageDto message) =>
        Send(c => c.Group(DeliveryHub.StaffGroup).SendAsync("issue", new { orderId, message }), "issue");

    public Task PartnersChangedAsync() =>
        Send(c => c.Group(DeliveryHub.StaffGroup).SendAsync("partners", new { }), "partners");

    private async Task Send(Func<IHubClients, Task> send, string name)
    {
        try
        {
            await send(hub.Clients);
        }
        catch (Exception error)
        {
            // A lost notification never fails the change: clients re-read on
            // reconnect and every screen can refresh over REST.
            logger.LogWarning(error, "Could not send the {Event} delivery event", name);
        }
    }
}
