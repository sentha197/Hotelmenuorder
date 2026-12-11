using System.Net;
using System.Net.Http.Json;
using DineQR.Api.Contracts;
using DineQR.Api.Infrastructure;
using DineQR.Api.Services.Delivery;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace DineQR.Api.Tests;

/// Delivery orders end to end against the real API and database: partner
/// sign-in by SMS code, assignment (by hand and automatic), live GPS
/// tracking, the handover with the customer's code and cash on delivery,
/// and who may see what.
[Collection(ApiCollection.Name)]
public class DeliveryTests(ApiFactory api)
{
    // Chennai: the restaurant, and a customer about 3.3 km away.
    private const double RestaurantLat = 13.0827, RestaurantLng = 80.2707;
    private const double CustomerLat = 13.0604, CustomerLng = 80.2496;

    private static readonly SemaphoreSlim Serial = new(1, 1);

    private static string NewPhone() => "98" + Random.Shared.Next(10_000_000, 99_999_999);

    private async Task<HttpClient> EnableDeliveryAsync(bool autoAssign = false, int maxDistance = 10_000)
    {
        var owner = await api.OwnerAsync();
        var saved = await owner.PutAsJsonAsync("/api/v1/admin/delivery/settings", new DeliverySettingsDto(
            true, RestaurantLat, RestaurantLng, maxDistance, autoAssign, 8000, 60, 3000, 800), Json.Options);
        await saved.ReadAsync<DeliverySettingsDto>();
        return owner;
    }

    /// A verified partner added by the owner, signed in by SMS code.
    private async Task<(HttpClient Client, PartnerDto Partner)> PartnerAsync(HttpClient owner, string? name = null)
    {
        var phone = NewPhone();
        var created = await (await owner.PostJsonAsync("/api/v1/admin/delivery/partners", new
        {
            name = name ?? "Ravi Kumar",
            phone,
            vehicleType = "motorbike",
            vehicleNumber = "TN 01 AB 1234",
        })).ReadAsync<PartnerDto>();
        var client = await SignInAsync(phone);
        return (client, created);
    }

    private async Task<HttpClient> SignInAsync(string phone)
    {
        var sent = await (await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/otp", new { phone }))
            .ReadAsync<PartnerOtpResponse>();
        Assert.DoesNotContain(phone[^6..^4], sent.Phone); // masked
        var code = api.Services.GetRequiredService<TestSms>().Codes["+91" + phone];
        var login = await (await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/login",
            new { phone, code })).ReadAsync<PartnerLoginResponse>();
        Assert.Equal("signedIn", login.Status);
        return api.WithToken(login.Auth!.AccessToken);
    }

    private static object Point(double lat, double lng, double accuracy = 8, double? speed = 6, bool mocked = false,
        DateTime? at = null) =>
        new { latitude = lat, longitude = lng, accuracy, speed, heading = 90.0, recordedAt = at ?? DateTime.UtcNow, mocked };

    private static async Task<LocationAckDto> SendAsync(HttpClient partner, params object[] points) =>
        await (await partner.PostJsonAsync("/api/v1/delivery-tracking/location", new { points }))
            .ReadAsync<LocationAckDto>();

    private async Task<HttpClient> DeliveryGuestAsync()
    {
        var session = await (await api.Anonymous().PostJsonAsync("/api/v1/guest/sessions",
            new { qrPayload = "DINEQR:DELIVERY" })).ReadAsync<GuestSessionResponse>();
        Assert.Equal("delivery", session.OrderType);
        Assert.Equal(-1, session.TableNumber);
        var guest = api.WithToken(session.GuestToken);
        await ApiFactory.AcceptLegalAsync(guest);
        return guest;
    }

    private static Task<HttpResponseMessage> PlaceAsync(HttpClient guest, double lat = CustomerLat,
        double lng = CustomerLng) =>
        guest.PostJsonAsync("/api/v1/orders", new
        {
            lines = new[] { new { itemId = "chicken_65", quantity = 2, options = (object?)null } },
            idempotencyKey = HttpTestExtensions.Key(),
            orderType = "delivery",
            delivery = new
            {
                name = "Priya",
                phone = "98400 12345",
                address = "12, 3rd Cross Street, Kodambakkam, Chennai",
                landmark = "Opposite the park",
                latitude = lat,
                longitude = lng,
            },
        });

    private static async Task<OrderDto> MoveAsync(HttpClient staff, string id, string target) =>
        await (await staff.PostJsonAsync($"/api/v1/admin/orders/{id}/status", new { target }))
            .ReadAsync<OrderDto>();

    private static async Task<TrackingDto> TrackingAsync(HttpClient guest, string id) =>
        await (await guest.GetAsync($"/api/v1/orders/{id}/tracking")).ReadAsync<TrackingDto>();

    /// Other tests leave deliveries waiting: automatic assignment would hand
    /// them out first.
    private async Task CloseOpenDeliveriesAsync()
    {
        using var scope = api.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<DineQR.Api.Data.AppDbContext>();
        await db.DeliveryAssignments
            .Where(a => a.Status == DineQR.Api.Domain.AssignmentStatus.Offered ||
                        a.Status == DineQR.Api.Domain.AssignmentStatus.Accepted)
            .ExecuteUpdateAsync(s => s.SetProperty(a => a.Status, DineQR.Api.Domain.AssignmentStatus.Cancelled));
        await db.OrderDeliveries
            .Where(d => d.Status != DineQR.Api.Domain.DeliveryStatus.Delivered)
            .ExecuteUpdateAsync(s => s.SetProperty(d => d.Status, DineQR.Api.Domain.DeliveryStatus.Cancelled));
    }

    private async Task DispatchAsync()
    {
        using var scope = api.Services.CreateScope();
        await scope.ServiceProvider.GetRequiredService<DeliveryAdminService>().DispatchAsync(CancellationToken.None);
    }

    /// Partners stay busy between tests otherwise (one live delivery each).
    private async Task ResetPartnersAsync(HttpClient owner)
    {
        var partners = await (await owner.GetAsync("/api/v1/admin/delivery/partners"))
            .ReadAsync<List<StaffPartnerDto>>();
        foreach (var p in partners.Where(p => p.Partner.Online && p.ActiveOrderId == null))
        {
            await owner.PatchAsJsonAsync($"/api/v1/admin/delivery/partners/{p.Partner.Id}",
                new { verified = false }, Json.Options);
        }
    }

    // ------------------------------------------------------------- flows

    [Fact]
    public async Task A_delivery_goes_from_order_to_doorstep_with_live_tracking_and_cash_on_delivery()
    {
        await Serial.WaitAsync();
        try
        {
            var owner = await EnableDeliveryAsync();
            await ResetPartnersAsync(owner);
            var (partner, profile) = await PartnerAsync(owner);
            await (await partner.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = true },
                Json.Options)).ReadAsync<PartnerDto>();
            // A realistic ride: readings spaced in time (the server refuses jumps
            // faster than a vehicle), all within the last two minutes.
            var t0 = DateTime.UtcNow.AddSeconds(-95);
            var idle = await SendAsync(partner, Point(13.0830, 80.2712, at: t0));
            Assert.Equal(1, idle.Accepted);
            Assert.Null(idle.OrderId);

            var guest = await DeliveryGuestAsync();
            var order = await (await PlaceAsync(guest)).ReadAsync<OrderDto>();
            Assert.Equal("delivery", order.Type);
            Assert.Equal("pending", order.Delivery!.Status);

            // Before a partner: no position, no code.
            var tracking = await TrackingAsync(guest, order.Id);
            Assert.False(tracking.Tracking);
            Assert.Null(tracking.PartnerLocation);
            Assert.Null(tracking.HandoverCode);
            Assert.Equal("cashOnDelivery", tracking.PaymentMethod);

            // Assigning needs the restaurant to accept first.
            var early = await owner.PostJsonAsync($"/api/v1/admin/delivery/orders/{order.Id}/assign",
                new { partnerId = profile.Id });
            Assert.Equal("notConfirmed", await early.ErrorCodeAsync());
            await MoveAsync(owner, order.Id, "accepted");
            var board = await (await owner.PostJsonAsync($"/api/v1/admin/delivery/orders/{order.Id}/assign",
                new { partnerId = profile.Id })).ReadAsync<StaffDeliveryDto>();
            Assert.Equal("offered", board.Status);

            var offers = await (await partner.GetAsync("/api/v1/delivery-partners/available-orders"))
                .ReadAsync<List<PartnerDeliveryDto>>();
            var offer = Assert.Single(offers);
            Assert.Null(offer.CustomerPhone); // not before accepting
            Assert.Equal(order.Total, offer.AmountDue);
            var accepted = await (await partner.PostAsync($"/api/v1/delivery-partners/orders/{order.Id}/accept", null))
                .ReadAsync<PartnerDeliveryDto>();
            Assert.Equal("+919840012345", accepted.CustomerPhone);

            // The customer now sees the partner moving.
            await SendAsync(partner, Point(13.0829, 80.2709, at: t0.AddSeconds(5)));
            tracking = await TrackingAsync(guest, order.Id);
            Assert.True(tracking.Tracking);
            Assert.Equal("assigned", tracking.Status);
            Assert.Equal("Ravi Kumar", tracking.Partner!.Name);
            Assert.NotNull(tracking.Partner.Phone);
            Assert.Equal(13.0829, tracking.PartnerLocation!.Latitude, 4);
            Assert.Equal("estimate", tracking.Route!.Source); // no Google key in tests
            Assert.True(tracking.Route.EtaSeconds > 0);
            Assert.Matches("^[0-9]{4}$", tracking.HandoverCode!);
            Assert.Contains(tracking.Timeline, s => s.Key == "assigned" && s.State == "current");

            // Pickup waits for the kitchen.
            await (await partner.PostAsync($"/api/v1/delivery-partners/orders/{order.Id}/arrived", null))
                .ReadAsync<PartnerDeliveryDto>();
            var notReady = await partner.PostAsync($"/api/v1/delivery-partners/orders/{order.Id}/pickup", null);
            Assert.Equal("notReady", await notReady.ErrorCodeAsync());
            await MoveAsync(owner, order.Id, "preparing");
            await MoveAsync(owner, order.Id, "readyToServe");
            await (await partner.PostAsync($"/api/v1/delivery-partners/orders/{order.Id}/pickup", null))
                .ReadAsync<PartnerDeliveryDto>();

            // Riding away, then close to the customer.
            await SendAsync(partner, Point(13.0810, 80.2700, at: t0.AddSeconds(25)));
            Assert.Equal("onTheWay", (await TrackingAsync(guest, order.Id)).Status);
            await SendAsync(partner, Point(13.0630, 80.2520, at: t0.AddSeconds(80)));
            tracking = await TrackingAsync(guest, order.Id);
            Assert.Equal("arrivingSoon", tracking.Status);
            Assert.True(tracking.Route!.DistanceMeters < 1500);

            await SendAsync(partner, Point(CustomerLat, CustomerLng, speed: 0, at: t0.AddSeconds(93)));
            await (await partner.PostAsync($"/api/v1/delivery-partners/orders/{order.Id}/arrived-at-customer", null))
                .ReadAsync<PartnerDeliveryDto>();

            // Wrong code, then the money must be the full amount due.
            var wrong = await partner.PostJsonAsync($"/api/v1/delivery-partners/orders/{order.Id}/complete",
                new { code = tracking.HandoverCode == "0000" ? "1111" : "0000", method = "cash", amount = order.Total });
            Assert.Equal("invalidCode", await wrong.ErrorCodeAsync());
            var short_ = await partner.PostJsonAsync($"/api/v1/delivery-partners/orders/{order.Id}/complete",
                new { code = tracking.HandoverCode, method = "cash", amount = order.Total - 100 });
            Assert.Equal("validation", await short_.ErrorCodeAsync());
            var done = await (await partner.PostJsonAsync($"/api/v1/delivery-partners/orders/{order.Id}/complete",
                new { code = tracking.HandoverCode, method = "cash", amount = order.Total })).ReadAsync<PartnerDeliveryDto>();
            Assert.Equal("delivered", done.Status);
            Assert.Equal("completed", done.AssignmentStatus);

            // Paid, served, and no more position for the customer.
            var bill = await (await owner.GetAsync($"/api/v1/admin/bills/{order.InvoiceId}")).ReadAsync<InvoiceDto>();
            Assert.Equal("paid", bill.Status);
            var payment = Assert.Single(bill.Payments);
            Assert.Equal("Delivery", payment.Provider);
            Assert.Equal("cash", payment.Method);
            Assert.Contains("Ravi Kumar", payment.By);
            var served = await (await owner.GetAsync($"/api/v1/admin/orders/{order.Id}")).ReadAsync<OrderDto>();
            Assert.Equal("served", served.Status);
            tracking = await TrackingAsync(guest, order.Id);
            Assert.False(tracking.Tracking);
            Assert.Null(tracking.PartnerLocation);
            Assert.Null(tracking.HandoverCode);
            Assert.True(tracking.CanRate);
            var ack = await SendAsync(partner, Point(13.0610, 80.2500, at: DateTime.UtcNow.AddSeconds(5)));
            Assert.Null(ack.OrderId);

            var rated = await (await guest.PostJsonAsync($"/api/v1/orders/{order.Id}/delivery-confirmation",
                new { rating = 5, comment = "Quick" })).ReadAsync<TrackingDto>();
            Assert.Equal(5, rated.Rating);
            var summary = await (await partner.GetAsync("/api/v1/delivery-partners/summary"))
                .ReadAsync<PartnerSummaryDto>();
            Assert.Equal(1, summary.DeliveredToday);
            Assert.Equal(order.Total, summary.CashToday);
            Assert.True(summary.EarnedToday >= 3000);

            // The stored trail is thinned out but present.
            var trail = await (await owner.GetAsync($"/api/v1/delivery-tracking/{order.Id}/history"))
                .ReadAsync<List<LocationDto>>();
            Assert.NotEmpty(trail);
            await (await partner.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = false },
                Json.Options)).ReadAsync<PartnerDto>();
        }
        finally
        {
            Serial.Release();
        }
    }

    [Fact]
    public async Task Nobody_else_can_see_a_delivery_or_act_for_its_partner()
    {
        await Serial.WaitAsync();
        try
        {
            var owner = await EnableDeliveryAsync();
            var guest = await DeliveryGuestAsync();
            var order = await (await PlaceAsync(guest)).ReadAsync<OrderDto>();

            var otherCustomer = await DeliveryGuestAsync();
            Assert.Equal(HttpStatusCode.NotFound,
                (await otherCustomer.GetAsync($"/api/v1/orders/{order.Id}/tracking")).StatusCode);
            Assert.Equal(HttpStatusCode.NotFound,
                (await otherCustomer.GetAsync($"/api/v1/delivery-tracking/{order.Id}/location")).StatusCode);
            var tableGuest = await api.GuestAsync(3);
            Assert.Equal(HttpStatusCode.NotFound,
                (await tableGuest.GetAsync($"/api/v1/orders/{order.Id}/tracking")).StatusCode);
            Assert.Equal(HttpStatusCode.Unauthorized,
                (await api.Anonymous().GetAsync($"/api/v1/orders/{order.Id}/tracking")).StatusCode);

            // A partner token is not a staff or guest token, and a partner sees
            // only deliveries offered to them.
            var (partner, _) = await PartnerAsync(owner, "Arun");
            Assert.Equal(HttpStatusCode.Forbidden, (await partner.GetAsync("/api/v1/admin/delivery/active")).StatusCode);
            Assert.Equal(HttpStatusCode.Forbidden, (await partner.GetAsync($"/api/v1/orders/{order.Id}/tracking")).StatusCode);
            Assert.Equal(HttpStatusCode.NotFound,
                (await partner.PostAsync($"/api/v1/delivery-partners/orders/{order.Id}/accept", null)).StatusCode);
            Assert.Equal(HttpStatusCode.NotFound,
                (await partner.GetAsync($"/api/v1/delivery-partners/orders/{order.Id}")).StatusCode);
            // Guests cannot send positions.
            Assert.Equal(HttpStatusCode.Forbidden, (await guest.PostJsonAsync("/api/v1/delivery-tracking/location",
                new { points = new[] { Point(13.08, 80.27) } })).StatusCode);

            // Staff need the delivery permissions.
            var waiter = await api.NewStaffAsync("waiter");
            Assert.Equal(HttpStatusCode.Forbidden, (await waiter.GetAsync("/api/v1/admin/delivery/active")).StatusCode);
            var kitchen = await api.NewStaffAsync("kitchen");
            Assert.Equal(HttpStatusCode.OK, (await kitchen.GetAsync("/api/v1/admin/delivery/active")).StatusCode);
            Assert.Equal(HttpStatusCode.Forbidden, (await kitchen.PostJsonAsync("/api/v1/admin/delivery/partners",
                new { name = "X", phone = NewPhone(), vehicleType = "bicycle" })).StatusCode);

            // Staff never mark a delivery order served: the partner does.
            await MoveAsync(owner, order.Id, "accepted");
            await MoveAsync(owner, order.Id, "preparing");
            await MoveAsync(owner, order.Id, "readyToServe");
            var served = await owner.PostJsonAsync($"/api/v1/admin/orders/{order.Id}/status", new { target = "served" });
            Assert.Equal("deliveredByPartner", await served.ErrorCodeAsync());
        }
        finally
        {
            Serial.Release();
        }
    }

    [Fact]
    public async Task Bad_positions_are_refused_and_offline_partners_are_not_tracked()
    {
        await Serial.WaitAsync();
        try
        {
            var owner = await EnableDeliveryAsync();
            var (partner, _) = await PartnerAsync(owner, "Meena");
            var offline = await SendAsync(partner, Point(13.08, 80.27));
            Assert.Equal(0, offline.Accepted);
            Assert.Equal("offline", offline.Reason);

            await (await partner.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = true },
                Json.Options)).ReadAsync<PartnerDto>();
            Assert.Equal("inaccurate", (await SendAsync(partner, Point(13.08, 80.27, accuracy: 400))).Reason);
            Assert.Equal("mocked", (await SendAsync(partner, Point(13.08, 80.27, mocked: true))).Reason);
            Assert.Equal("stale", (await SendAsync(partner, Point(13.08, 80.27, at: DateTime.UtcNow.AddHours(-2)))).Reason);
            Assert.Equal(1, (await SendAsync(partner, Point(13.0800, 80.2700))).Accepted);
            // 50 km in two seconds.
            var jump = await SendAsync(partner, Point(13.5, 80.27, at: DateTime.UtcNow.AddSeconds(2)));
            Assert.Equal("implausible", jump.Reason);
            await (await partner.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = false },
                Json.Options)).ReadAsync<PartnerDto>();
        }
        finally
        {
            Serial.Release();
        }
    }

    [Fact]
    public async Task Automatic_assignment_offers_the_nearest_partner_and_moves_on_when_declined()
    {
        await Serial.WaitAsync();
        try
        {
            await CloseOpenDeliveriesAsync();
            var owner = await EnableDeliveryAsync(autoAssign: true);
            await ResetPartnersAsync(owner);
            var (near, nearProfile) = await PartnerAsync(owner, "Near");
            var (far, farProfile) = await PartnerAsync(owner, "Far");
            var (outside, _) = await PartnerAsync(owner, "Outside");
            foreach (var p in new[] { near, far, outside })
            {
                await (await p.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = true },
                    Json.Options)).ReadAsync<PartnerDto>();
            }
            await SendAsync(near, Point(13.0840, 80.2720));
            await SendAsync(far, Point(13.1000, 80.2900));
            await SendAsync(outside, Point(13.3000, 80.2700)); // ~24 km: beyond the 8 km search radius

            var guest = await DeliveryGuestAsync();
            var order = await (await PlaceAsync(guest)).ReadAsync<OrderDto>();
            await DispatchAsync();
            // Not before the restaurant accepts.
            Assert.Empty(await (await near.GetAsync("/api/v1/delivery-partners/available-orders"))
                .ReadAsync<List<PartnerDeliveryDto>>());
            await MoveAsync(owner, order.Id, "accepted");
            await DispatchAsync();
            Assert.Single(await (await near.GetAsync("/api/v1/delivery-partners/available-orders"))
                .ReadAsync<List<PartnerDeliveryDto>>());
            Assert.Empty(await (await far.GetAsync("/api/v1/delivery-partners/available-orders"))
                .ReadAsync<List<PartnerDeliveryDto>>());

            // The near partner is busy with this offer: nobody can hand them another.
            var guest2 = await DeliveryGuestAsync();
            var order2 = await (await PlaceAsync(guest2)).ReadAsync<OrderDto>();
            await MoveAsync(owner, order2.Id, "accepted");
            var busy = await owner.PostJsonAsync($"/api/v1/admin/delivery/orders/{order2.Id}/assign",
                new { partnerId = nearProfile.Id });
            Assert.Equal("partnerBusy", await busy.ErrorCodeAsync());

            await (await near.PostJsonAsync($"/api/v1/delivery-partners/orders/{order.Id}/reject",
                new { reason = "Tyre puncture" })).EnsureSuccessStatusCodeAsync();
            await DispatchAsync();
            var farOffers = await (await far.GetAsync("/api/v1/delivery-partners/available-orders"))
                .ReadAsync<List<PartnerDeliveryDto>>();
            Assert.Contains(farOffers, o => o.OrderId == order.Id || o.OrderId == order2.Id);
            var delivery = await (await owner.GetAsync($"/api/v1/admin/delivery/orders/{order.Id}"))
                .ReadAsync<StaffDeliveryDto>();
            Assert.Contains(delivery.Assignments, a => a.PartnerId == nearProfile.Id && a.Status == "rejected");
            Assert.True(delivery.Assignments.Count(a => a.Status is "offered" or "accepted") <= 1);

            // Cancelling the order withdraws whatever offer is out.
            await owner.PostJsonAsync($"/api/v1/admin/orders/{order.Id}/status",
                new { target = "cancelled", reason = "Customer called to cancel" });
            await owner.PostJsonAsync($"/api/v1/admin/orders/{order2.Id}/status",
                new { target = "cancelled", reason = "Customer called to cancel" });
            delivery = await (await owner.GetAsync($"/api/v1/admin/delivery/orders/{order.Id}"))
                .ReadAsync<StaffDeliveryDto>();
            Assert.Equal("cancelled", delivery.Status);
            Assert.DoesNotContain(delivery.Assignments, a => a.Status is "offered" or "accepted");
            Assert.Equal("cancelled", (await TrackingAsync(guest, order.Id)).Status);
            await EnableDeliveryAsync(autoAssign: false);
            foreach (var p in new[] { near, far, outside })
            {
                await p.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = false }, Json.Options);
            }
            _ = farProfile;
        }
        finally
        {
            Serial.Release();
        }
    }

    [Fact]
    public async Task Delivery_orders_need_delivery_on_and_an_address_in_range()
    {
        await Serial.WaitAsync();
        try
        {
            var owner = await api.OwnerAsync();
            var settings = await (await owner.GetAsync("/api/v1/admin/delivery/settings")).ReadAsync<DeliverySettingsDto>();
            await owner.PutAsJsonAsync("/api/v1/admin/delivery/settings", settings with { Enabled = false }, Json.Options);
            var refused = await api.Anonymous().PostJsonAsync("/api/v1/guest/sessions", new { qrPayload = "DINEQR:DELIVERY" });
            Assert.Equal("deliveryUnavailable", await refused.ErrorCodeAsync());
            var published = await (await api.Anonymous().GetAsync("/api/v1/settings")).ReadAsync<SettingsDto>();
            Assert.False(published.Delivery!.Enabled);

            await EnableDeliveryAsync(maxDistance: 2000);
            published = await (await api.Anonymous().GetAsync("/api/v1/settings")).ReadAsync<SettingsDto>();
            Assert.True(published.Delivery!.Enabled);
            var guest = await DeliveryGuestAsync();
            var far = await PlaceAsync(guest); // 3.3 km > 2 km
            Assert.Equal("outsideDeliveryArea", await far.ErrorCodeAsync());
            var noAddress = await guest.PostJsonAsync("/api/v1/orders", new
            {
                lines = new[] { new { itemId = "chicken_65", quantity = 1, options = (object?)null } },
                idempotencyKey = HttpTestExtensions.Key(),
                orderType = "delivery",
            });
            Assert.Equal("deliveryDetailsRequired", await noAddress.ErrorCodeAsync());
            // A delivery session cannot order for a table or takeaway.
            var mismatch = await guest.PostJsonAsync("/api/v1/orders", new
            {
                lines = new[] { new { itemId = "chicken_65", quantity = 1, options = (object?)null } },
                idempotencyKey = HttpTestExtensions.Key(),
                orderType = "takeaway",
            });
            Assert.Equal("orderTypeMismatch", await mismatch.ErrorCodeAsync());
            var ok = await PlaceAsync(guest, 13.0750, 80.2650); // ~1 km
            Assert.Equal(HttpStatusCode.Created, ok.StatusCode);
            await EnableDeliveryAsync();
        }
        finally
        {
            Serial.Release();
        }
    }

    [Fact]
    public async Task A_new_number_registers_and_waits_for_verification()
    {
        var phone = NewPhone();
        await (await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/otp", new { phone }))
            .ReadAsync<PartnerOtpResponse>();
        var code = api.Services.GetRequiredService<TestSms>().Codes["+91" + phone];

        var wrong = await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/login",
            new { phone, code = code == "000000" ? "111111" : "000000" });
        Assert.Equal("invalidCode", await wrong.ErrorCodeAsync());
        var tooSoon = await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/otp", new { phone });
        Assert.Equal("otpTooSoon", await tooSoon.ErrorCodeAsync());

        var login = await (await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/login",
            new { phone, code })).ReadAsync<PartnerLoginResponse>();
        Assert.Equal("registrationRequired", login.Status);
        // The code is spent.
        var reused = await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/login", new { phone, code });
        Assert.Equal("codeExpired", await reused.ErrorCodeAsync());
        var forged = await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/register", new
        {
            registrationToken = login.RegistrationToken + "x",
            name = "Self Signup",
            vehicleType = "scooter",
            vehicleNumber = "TN 09 ZZ 9999",
        });
        Assert.Equal("registrationExpired", await forged.ErrorCodeAsync());

        var auth = await (await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/register", new
        {
            registrationToken = login.RegistrationToken,
            name = "Self Signup",
            vehicleType = "scooter",
            vehicleNumber = "TN 09 ZZ 9999",
        })).ReadAsync<PartnerAuthDto>();
        Assert.False(auth.Partner.Verified);
        var partner = api.WithToken(auth.AccessToken);
        var online = await partner.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = true }, Json.Options);
        Assert.Equal("notVerified", await online.ErrorCodeAsync());

        // Refresh tokens rotate, and a reused one ends the session.
        var refreshed = await (await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/refresh",
            new { refreshToken = auth.RefreshToken })).ReadAsync<PartnerAuthDto>();
        Assert.NotEqual(auth.RefreshToken, refreshed.RefreshToken);
        var replay = await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/refresh",
            new { refreshToken = auth.RefreshToken });
        Assert.Equal(HttpStatusCode.Unauthorized, replay.StatusCode);
        var afterReplay = await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/refresh",
            new { refreshToken = refreshed.RefreshToken });
        Assert.Equal(HttpStatusCode.Unauthorized, afterReplay.StatusCode);
    }

    [Fact]
    public void Polylines_round_trip_and_positions_project_onto_them()
    {
        // Google's documented example.
        var points = Polyline.Decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@");
        Assert.Equal(3, points.Count);
        Assert.Equal(38.5, points[0].Latitude, 5);
        Assert.Equal(-120.2, points[0].Longitude, 5);
        Assert.Equal(-126.453, points[2].Longitude, 5);
        Assert.Equal("_p~iF~ps|U_ulLnnqC_mqNvxq`@", Polyline.Encode(points));

        var line = new List<RoutePoint> { new(13.0, 80.0), new(13.0, 80.01), new(13.01, 80.01) };
        var (off, along, total) = Polyline.Project(line, new RoutePoint(13.0001, 80.005));
        Assert.True(off < 20);
        Assert.InRange(along, 500, 590);
        Assert.InRange(total, 2150, 2250);
        Assert.Equal("+919876543210", PartnerAuthService.NormalizePhone("098765 43210", "91"));
        Assert.Equal("+447700900123", PartnerAuthService.NormalizePhone("+44 7700 900123", "91"));
    }
}

internal static class ResponseExtensions
{
    public static async Task EnsureSuccessStatusCodeAsync(this HttpResponseMessage response)
    {
        var body = await response.Content.ReadAsStringAsync();
        Assert.True(response.IsSuccessStatusCode, $"{(int)response.StatusCode}: {body}");
    }
}
