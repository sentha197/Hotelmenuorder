using DineQR.Api.Contracts;
using DineQR.Api.Infrastructure;
using DineQR.Api.Services.Delivery;

namespace DineQR.Api.Endpoints;

/// Delivery endpoints (`/api/v1`): partner sign-in and work, live location,
/// the customer's tracking, and staff delivery management. As elsewhere,
/// handlers only translate HTTP; every check is in the services.
public static class DeliveryEndpoints
{
    public static void MapDeliveryApi(this IEndpointRouteBuilder app)
    {
        var api = app.MapGroup("/api/v1");
        MapPartners(api.MapGroup("/delivery-partners").WithTags("Delivery partners"));
        MapTracking(api.MapGroup("/delivery-tracking").WithTags("Delivery tracking"));
        MapCustomer(api);
        MapAdmin(api.MapGroup("/admin/delivery").RequireAuthorization(Policies.Staff).WithTags("Admin delivery"));
    }

    private static void MapPartners(RouteGroupBuilder partners)
    {
        // Sign-in by SMS code. Rate-limited per client like staff sign-in, and
        // per number in the service (resend wait, codes per hour, attempts).
        partners.MapPost("/otp", (PartnerOtpRequest request, PartnerAuthService service, CancellationToken ct) =>
                service.RequestCodeAsync(request, ct))
            .AllowAnonymous().RequireRateLimiting(RateLimits.Login);
        partners.MapPost("/login", async (PartnerLoginRequest request, PartnerAuthService service, HttpContext http,
                CancellationToken ct) =>
            {
                var result = await service.LoginAsync(request, ct);
                return result.Auth == null ? result : result with { Auth = PartnerCookies.Issue(http, result.Auth) };
            })
            .AllowAnonymous().RequireRateLimiting(RateLimits.Login);
        partners.MapPost("/register", async (PartnerRegisterRequest request, PartnerAuthService service,
                HttpContext http, CancellationToken ct) =>
                PartnerCookies.Issue(http, await service.RegisterAsync(request, ct)))
            .AllowAnonymous().RequireRateLimiting(RateLimits.Login);
        partners.MapPost("/refresh", async (PartnerRefreshRequest? request, PartnerAuthService service,
                HttpContext http, CancellationToken ct) =>
                PartnerCookies.Issue(http, await service.RefreshAsync(
                    PartnerCookies.TokenFrom(http.Request, request?.RefreshToken), ct)))
            .AllowAnonymous().RequireRateLimiting(RateLimits.Login);
        partners.MapPost("/logout", async (PartnerRefreshRequest? request, PartnerAuthService service,
                CurrentCaller caller, HttpContext http, CancellationToken ct) =>
            {
                await service.LogoutAsync(PartnerCookies.TokenFrom(http.Request, request?.RefreshToken),
                    caller.PartnerSessionId, ct);
                PartnerCookies.Clear(http);
                return Results.NoContent();
            })
            .AllowAnonymous();

        var me = partners.MapGroup("").RequireAuthorization(Policies.Partner);
        me.MapGet("/profile", (DeliveryService service, CancellationToken ct) => service.ProfileAsync(ct));
        me.MapPut("/profile", (PartnerProfileRequest request, DeliveryService service, CancellationToken ct) =>
            service.UpdateProfileAsync(request, ct));
        me.MapPut("/availability", (AvailabilityChangeRequest request, DeliveryService service,
            CancellationToken ct) => service.SetAvailabilityAsync(request, ct));
        me.MapGet("/summary", (DeliveryService service, CancellationToken ct) => service.SummaryAsync(ct));
        me.MapGet("/available-orders", (DeliveryService service, CancellationToken ct) => service.OffersAsync(ct));
        me.MapGet("/active-orders", (DeliveryService service, CancellationToken ct) => service.ActiveAsync(ct));
        me.MapGet("/history", (DateTime? from, DateTime? to, DeliveryService service, CancellationToken ct) =>
            service.HistoryAsync(from?.ToUniversalTime(), to?.ToUniversalTime(), ct));
        me.MapGet("/orders/{orderId}", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.PartnerOrderAsync(orderId, ct));
        me.MapPost("/orders/{orderId}/accept", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.AcceptAsync(orderId, ct));
        me.MapPost("/orders/{orderId}/reject", async (string orderId, RejectOfferRequest? request,
            DeliveryService service, CancellationToken ct) =>
        {
            await service.RejectAsync(orderId, request ?? new RejectOfferRequest(null), ct);
            return Results.NoContent();
        });
        me.MapPost("/orders/{orderId}/arrived", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.ArrivedAtRestaurantAsync(orderId, ct));
        me.MapPost("/orders/{orderId}/pickup", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.PickUpAsync(orderId, ct));
        me.MapPost("/orders/{orderId}/arrived-at-customer", (string orderId, DeliveryService service,
            CancellationToken ct) => service.ArrivedAtCustomerAsync(orderId, ct));
        me.MapPost("/orders/{orderId}/complete", (string orderId, CompleteDeliveryRequest request,
            DeliveryService service, CancellationToken ct) => service.CompleteAsync(orderId, request, ct));
        me.MapGet("/orders/{orderId}/messages", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.MessagesAsync(orderId, ct));
        me.MapPost("/orders/{orderId}/messages", (string orderId, SendMessageRequest request,
            DeliveryService service, CancellationToken ct) => service.SendMessageAsync(orderId, request, "chat", ct));
    }

    private static void MapTracking(RouteGroupBuilder tracking)
    {
        // The REST fallback for partners when the live connection is down,
        // and for sending positions buffered while offline.
        tracking.MapPost("/location", (LocationBatchDto batch, TrackingService service, CurrentCaller caller,
                CancellationToken ct) =>
                service.IngestAsync(caller.PartnerId!.Value, batch.Points ?? [], ct))
            .RequireAuthorization(Policies.Partner);
        tracking.MapGet("/{orderId}/location", async (string orderId, DeliveryAccess access, CancellationToken ct) =>
            (await access.TrackingAsync(orderId, ct)).PartnerLocation)
            .RequireAuthorization();
        tracking.MapGet("/{orderId}/route", async (string orderId, DeliveryAccess access, CancellationToken ct) =>
            (await access.TrackingAsync(orderId, ct)).Route)
            .RequireAuthorization();
        // The stored trail: staff only (customers see the live position, not
        // where the partner has been).
        tracking.MapGet("/{orderId}/history", async (string orderId, DeliveryAdminService service,
                CancellationToken ct) =>
                (await service.TrailAsync(orderId, ct)).Select(l =>
                    new LocationDto(l.Latitude, l.Longitude, l.Accuracy, l.Speed, l.Heading, l.RecordedAt, false)))
            .RequireAuthorization(Policies.Staff);
    }

    private static void MapCustomer(RouteGroupBuilder api)
    {
        var guest = api.MapGroup("/orders/{orderId}").RequireAuthorization(Policies.Guest).WithTags("Delivery tracking");
        guest.MapGet("/tracking", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.TrackingAsync(orderId, ct));
        guest.MapGet("/delivery-partner", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.PartnerForCustomerAsync(orderId, ct));
        // The customer confirms the order reached them and rates the partner.
        guest.MapPost("/delivery-confirmation", (string orderId, DeliveryRatingRequest request,
            DeliveryService service, CancellationToken ct) => service.ConfirmAndRateAsync(orderId, request, ct));
        guest.MapGet("/messages", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.MessagesAsync(orderId, ct));
        guest.MapPost("/messages", (string orderId, SendMessageRequest request, DeliveryService service,
            CancellationToken ct) => service.SendMessageAsync(orderId, request, "chat", ct))
            .RequireRateLimiting(RateLimits.Guest);
        guest.MapPost("/delivery-issues", (string orderId, SendMessageRequest request, DeliveryService service,
            CancellationToken ct) => service.SendMessageAsync(orderId, request, "issue", ct))
            .RequireRateLimiting(RateLimits.Guest);
    }

    private static void MapAdmin(RouteGroupBuilder admin)
    {
        admin.MapGet("/settings", (DeliveryAdminService service, CancellationToken ct) => service.SettingsAsync(ct));
        admin.MapPut("/settings", (DeliverySettingsDto dto, DeliveryAdminService service, CancellationToken ct) =>
            service.SaveSettingsAsync(dto, ct));
        admin.MapGet("/partners", (DeliveryAdminService service, CancellationToken ct) => service.PartnersAsync(ct));
        admin.MapPost("/partners", async (CreatePartnerRequest request, DeliveryAdminService service,
            CancellationToken ct) =>
        {
            var partner = await service.CreatePartnerAsync(request, ct);
            return Results.Created($"/api/v1/admin/delivery/partners/{partner.Id}", partner);
        });
        admin.MapPatch("/partners/{id:long}", (long id, UpdatePartnerRequest request, DeliveryAdminService service,
            CancellationToken ct) => service.UpdatePartnerAsync(id, request, ct));
        admin.MapGet("/active", (DeliveryAdminService service, CancellationToken ct) => service.ActiveAsync(ct));
        admin.MapGet("/history", (DateTime? from, DateTime? to, DeliveryAdminService service, CancellationToken ct) =>
            service.HistoryAsync(from?.ToUniversalTime(), to?.ToUniversalTime(), ct));
        admin.MapGet("/orders/{orderId}", (string orderId, DeliveryAdminService service, CancellationToken ct) =>
            service.DeliveryAsync(orderId, ct));
        admin.MapPost("/orders/{orderId}/assign", (string orderId, AssignPartnerRequest request,
            DeliveryAdminService service, CancellationToken ct) => service.AssignAsync(orderId, request, ct));
        admin.MapPost("/orders/{orderId}/auto-assign", (string orderId, DeliveryAdminService service,
            CancellationToken ct) => service.AutoAssignNowAsync(orderId, ct));
        admin.MapPost("/orders/{orderId}/unassign", (string orderId, DeliveryAdminService service,
            CancellationToken ct) => service.UnassignAsync(orderId, ct));
        admin.MapGet("/orders/{orderId}/messages", (string orderId, DeliveryService service, CancellationToken ct) =>
            service.MessagesAsync(orderId, ct));
    }
}

/// Reads a delivery's tracking view for whoever may see it: its customer, or
/// staff with viewDeliveries.
public sealed class DeliveryAccess(CurrentCaller caller, DeliveryService deliveries)
{
    public async Task<TrackingDto> TrackingAsync(string orderId, CancellationToken ct)
    {
        if (caller.IsGuest) return await deliveries.TrackingAsync(orderId, ct);
        if (caller.IsStaff)
        {
            await caller.RequireAsync(Domain.Permission.ViewDeliveries, ct);
            return await deliveries.StaffTrackingAsync(orderId, ct);
        }
        throw ApiException.Forbidden();
    }
}

/// The partner refresh token for browsers (the partner web pages), as an
/// HttpOnly cookie: the same arrangement as [AuthCookies] for staff, on its
/// own name and path.
public static class PartnerCookies
{
    public const string Name = "dineqr_partner_refresh";
    public const string Path = "/api/v1/delivery-partners";

    public static string? TokenFrom(HttpRequest request, string? bodyToken) =>
        !string.IsNullOrEmpty(bodyToken) ? bodyToken
        : AuthCookies.Wanted(request) ? request.Cookies[Name]
        : null;

    public static PartnerAuthDto Issue(HttpContext http, PartnerAuthDto auth)
    {
        if (!AuthCookies.Wanted(http.Request) || auth.RefreshToken == null) return auth;
        http.Response.Cookies.Append(Name, auth.RefreshToken, Options(auth.SessionExpiresAt));
        return auth with { RefreshToken = null };
    }

    public static void Clear(HttpContext http)
    {
        if (AuthCookies.Wanted(http.Request)) http.Response.Cookies.Delete(Name, Options(null));
    }

    private static CookieOptions Options(DateTime? expires) => new()
    {
        HttpOnly = true,
        Secure = true,
        SameSite = SameSiteMode.Strict,
        Path = Path,
        IsEssential = true,
        Expires = expires == null ? null : new DateTimeOffset(DateTime.SpecifyKind(expires.Value, DateTimeKind.Utc)),
    };
}
