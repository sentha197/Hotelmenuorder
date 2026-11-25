using DineQR.Api.Contracts;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using DineQR.Api.Services;

namespace DineQR.Api.Endpoints;

/// The HTTP API (`/api/v1`). Handlers only translate HTTP; every rule and
/// permission check lives in the services, so no endpoint can skip one.
public static class ApiEndpoints
{
    public static void MapDineQrApi(this IEndpointRouteBuilder app)
    {
        var api = app.MapGroup("/api/v1");
        MapAuth(api);
        MapPublic(api);
        MapGuestAndShared(api);
        MapAdmin(api.MapGroup("/admin").RequireAuthorization(Policies.Staff).WithTags("Admin"));
    }

    private static void MapAuth(RouteGroupBuilder api)
    {
        var auth = api.MapGroup("/auth").WithTags("Auth");
        // Browsers that send `X-DineQR-Auth: cookie` get the refresh token as
        // an HttpOnly cookie instead of in the JSON (AuthCookies).
        auth.MapPost("/login", async (LoginRequest request, AuthService service, HttpContext http,
                CancellationToken ct) => AuthCookies.Issue(http, await service.LoginAsync(request, ct)))
            .AllowAnonymous().RequireRateLimiting(RateLimits.Login);
        auth.MapPost("/refresh", async (RefreshRequest? request, AuthService service, HttpContext http,
                CancellationToken ct) =>
            {
                var token = AuthCookies.TokenFrom(http.Request, request?.RefreshToken);
                return AuthCookies.Issue(http, await service.RefreshAsync(new RefreshRequest(token), ct));
            })
            .AllowAnonymous().RequireRateLimiting(RateLimits.Login);
        auth.MapPost("/logout", async (RefreshRequest? request, AuthService service, CurrentCaller caller,
                HttpContext http, CancellationToken ct) =>
            {
                var actor = await caller.StaffAsync(ct);
                await service.LogoutAsync(AuthCookies.TokenFrom(http.Request, request?.RefreshToken),
                    caller.StaffSessionId, actor, ct);
                AuthCookies.Clear(http);
                return Results.NoContent();
            })
            .AllowAnonymous();
        auth.MapGet("/me", async (CurrentCaller caller, CancellationToken ct) =>
                (await caller.RequireStaffAsync(ct)).ToDto())
            .RequireAuthorization(Policies.Staff);
        auth.MapPost("/password", async (ChangeOwnPasswordRequest request, AuthService service,
                CurrentCaller caller, CancellationToken ct) =>
            {
                await service.ChangeOwnPasswordAsync(await caller.RequireStaffAsync(ct), request, ct);
                return Results.NoContent();
            })
            .RequireAuthorization(Policies.Staff);
    }

    private static void MapPublic(RouteGroupBuilder api)
    {
        var pub = api.MapGroup("").WithTags("Public").AllowAnonymous();
        pub.MapGet("/settings", (SettingsService service, CancellationToken ct) => service.PublicAsync(ct));
        pub.MapGet("/menu", (MenuService service, CancellationToken ct) => service.PublicMenuAsync(ct));
        // Dish photos are on the anonymous customer menu. A photo never
        // changes once stored (a replacement gets a new id), so it can be
        // cached for good.
        pub.MapGet("/images/{file}", async (string file, ImageStorage storage, HttpContext http,
                CancellationToken ct) =>
            {
                var image = await storage.FindAsync(file, ct)
                    ?? throw ApiException.NotFound("That photo no longer exists.");
                http.Response.Headers.CacheControl = "public,max-age=31536000,immutable";
                return Results.File(
                    image.Data, image.ContentType,
                    entityTag: new Microsoft.Net.Http.Headers.EntityTagHeaderValue($"\"{image.Id:n}\""));
            });
        pub.MapGet("/tables/{number:int}", (int number, SettingsService service, CancellationToken ct) =>
            service.PublicTableAsync(number, ct));
        // Table numbers and whether they take orders (no staff details), so
        // the app can check a scanned code before asking for a session.
        pub.MapGet("/tables", (SettingsService service, CancellationToken ct) => service.PublicTablesAsync(ct));
        // The published Terms & Conditions and Privacy Policy, readable by
        // anyone before scanning.
        pub.MapGet("/legal/documents", (LegalService service, CancellationToken ct) =>
            service.PublishedAsync(ct));
        pub.MapGet("/legal/documents/{kind}", (string kind, LegalService service, CancellationToken ct) =>
            service.PublishedAsync(kind, ct));
        // Scanning a table QR starts (or keeps) a table-scoped guest session.
        pub.MapPost("/guest/sessions", (GuestSessionRequest request, AuthService service, CurrentCaller caller,
                CancellationToken ct) =>
                service.StartGuestSessionAsync(request, caller.GuestSessionId, caller.GuestTable, ct))
            .RequireRateLimiting(RateLimits.Guest);
    }

    private static void MapGuestAndShared(RouteGroupBuilder api)
    {
        // Guest session only. Actions that order run the dine-in Wi-Fi check
        // first (DineInNetworkFilter: 403 networkNotAllowed off the
        // restaurant's network while it is on); reading one's own orders
        // never does, so nothing in progress is lost. Guests pay at the
        // restaurant's billing counter: there is no guest payment endpoint.
        var guest = api.MapGroup("").RequireAuthorization(Policies.Guest).WithTags("Guest");
        // The app's own check: on resume, on a network change, and while
        // ordering.
        guest.MapPost("/guest/network-access", (NetworkAccessService service, CancellationToken ct) =>
                service.VerifyGuestAsync(ct))
            .RequireRateLimiting(RateLimits.Guest);
        // The GPS ordering area: the app's own check of the guest's position
        // (on opening, on resume, before checkout). Orders are checked again
        // in POST /orders. Not a Wi-Fi check: that one is separate.
        guest.MapPost("/guest/location-check", (GuestLocationDto? location, GeofenceService service,
                CancellationToken ct) => service.CheckGuestAsync(location, ct))
            .RequireRateLimiting(RateLimits.Guest);
        // What this guest session has accepted, and accepting the published
        // versions (required before the first order; POST /orders checks).
        guest.MapGet("/guest/legal", (LegalService service, CancellationToken ct) =>
            service.GuestStatusAsync(ct));
        guest.MapPost("/guest/legal/acceptances", (LegalAcceptRequest request, LegalService service,
                CancellationToken ct) => service.AcceptAsync(request, ct))
            .RequireRateLimiting(RateLimits.Guest);
        guest.MapPost("/orders", async (PlaceOrderRequest request, OrderService service, CancellationToken ct) =>
            {
                var (order, created) = await service.PlaceAsync(request, ct);
                return created
                    ? Results.Created($"/api/v1/orders/{order.Id}", order.ToDto())
                    : Results.Ok(order.ToDto());
            })
            .AddEndpointFilter<DineInNetworkFilter>()
            .RequireRateLimiting(RateLimits.Orders);
        guest.MapGet("/orders", async (OrderService service, CancellationToken ct) =>
            (await service.ForGuestAsync(ct)).Select(o => o.ToDto()));
        guest.MapPost("/orders/{id}/feedback", async (string id, FeedbackRequest request, OrderService service,
                CancellationToken ct) => (await service.SubmitFeedbackAsync(id, request, ct)).ToDto())
            .AddEndpointFilter<DineInNetworkFilter>();

        // A guest for their own records, or staff with the permission.
        var shared = api.MapGroup("").RequireAuthorization().WithTags("Orders and bills");
        shared.MapGet("/orders/{id}", async (string id, OrderService service, CancellationToken ct) =>
            (await service.GetAsync(id, ct)).ToDto());
        shared.MapGet("/orders/{id}/bill", async (string id, BillingService service, CancellationToken ct) =>
            (await service.ForOrderAsync(id, ct)).ToDto());
        shared.MapGet("/bills/{id}", async (string id, BillingService service, CancellationToken ct) =>
            (await service.GetAsync(id, ct)).ToDto());
    }

    private static void MapAdmin(RouteGroupBuilder admin)
    {
        // Menu
        admin.MapGet("/menu", (MenuService service, CancellationToken ct) => service.FullMenuAsync(ct));
        admin.MapPut("/menu/items/{id}", async (string id, MenuItemDto dto, MenuService service,
                CancellationToken ct) => (await service.SaveItemAsync(id, dto, ct)).ToDto());
        admin.MapPatch("/menu/items/{id}", async (string id, AvailabilityRequest request, MenuService service,
                CancellationToken ct) => (await service.SetFlagsAsync(id, request, ct)).ToDto());
        admin.MapPut("/menu/categories", async (List<CategoryDto> categories, MenuService service,
                CancellationToken ct) =>
            (await service.SaveCategoriesAsync(categories, ct)).Select(c => c.ToDto()));

        // Dish photos. The upload is a plain bearer-authenticated API call
        // with no cookies, so the automatic antiforgery check does not apply.
        admin.MapPost("/uploads/dish-images", async (IFormFile file, ImageStorage storage,
                CurrentCaller caller, HttpRequest request, CancellationToken ct) =>
            {
                await caller.RequireAsync(Permission.ManageMenu, ct);
                return new UploadedImageDto(await storage.SaveDishImageAsync(file, request, ct));
            })
            .DisableAntiforgery();

        // Offers: special offers and combos (read with GET /admin/menu) and
        // coupons (read with GET /admin/settings).
        admin.MapPut("/promotions/{id}", async (string id, PromotionDto dto, PromotionService service,
                CancellationToken ct) => (await service.SavePromotionAsync(id, dto, ct)).ToDto(staff: true));
        admin.MapPatch("/promotions/{id}", async (string id, ActiveRequest request, PromotionService service,
                CancellationToken ct) => (await service.SetPromotionActiveAsync(id, request, ct)).ToDto(staff: true));
        admin.MapDelete("/promotions/{id}", async (string id, PromotionService service, CancellationToken ct) =>
        {
            await service.DeletePromotionAsync(id, ct);
            return Results.NoContent();
        });
        admin.MapPut("/offers/{code}", async (string code, OfferDto dto, PromotionService service,
                CancellationToken ct) => (await service.SaveCouponAsync(code, dto, ct)).ToDto(staff: true));
        admin.MapPatch("/offers/{code}", async (string code, ActiveRequest request, PromotionService service,
                CancellationToken ct) => (await service.SetCouponActiveAsync(code, request, ct)).ToDto(staff: true));
        admin.MapDelete("/offers/{code}", async (string code, PromotionService service, CancellationToken ct) =>
        {
            await service.DeleteCouponAsync(code, ct);
            return Results.NoContent();
        });
        // Offer pictures, uploaded like dish photos.
        admin.MapPost("/uploads/offer-images", async (IFormFile file, ImageStorage storage,
                CurrentCaller caller, HttpRequest request, CancellationToken ct) =>
            {
                await caller.RequireAsync(Permission.ManageOffers, ct);
                return new UploadedImageDto(await storage.SaveOfferImageAsync(file, request, ct));
            })
            .DisableAntiforgery();

        // Settings and tables
        admin.MapGet("/settings", (SettingsService service, CancellationToken ct) => service.ForStaffAsync(ct));
        admin.MapPut("/settings", (SettingsDto dto, SettingsService service, CancellationToken ct) =>
            service.SaveAsync(dto, ct));

        // Dine-in Wi-Fi restriction: the switch, the Wi-Fi name shown to
        // guests and the restaurant's authorised networks, plus what the
        // server sees for this device's own request (to confirm, before
        // switching it on, that the deployment reports real addresses).
        admin.MapGet("/network-access", (NetworkAccessService service, CancellationToken ct) =>
            service.ForStaffAsync(ct));
        admin.MapPut("/network-access", (NetworkAccessSettingsDto dto, NetworkAccessService service,
            CancellationToken ct) => service.SaveAsync(dto, ct));

        // GPS ordering area (geofence): the restaurant's location, radius and
        // switch. Independent of the Wi-Fi restriction above.
        admin.MapGet("/geofence", (GeofenceService service, CancellationToken ct) => service.ForStaffAsync(ct));
        admin.MapPut("/geofence", (GeofenceSettingsDto dto, GeofenceService service, CancellationToken ct) =>
            service.SaveAsync(dto, ct));

        // With each table's printed-code key, so staff can print its card.
        admin.MapGet("/tables", async (SettingsService service, TableCodes codes, CancellationToken ct) =>
            (await service.TablesAsync(ct)).Select(t => t.ToDto() with { QrKey = codes.KeyFor(t.Number) }));
        admin.MapPut("/tables", async (List<TableDto> tables, SettingsService service, TableCodes codes,
                CancellationToken ct) =>
            (await service.SaveTablesAsync(tables, ct)).Select(t => t.ToDto() with { QrKey = codes.KeyFor(t.Number) }));
        admin.MapGet("/servers", async (StaffService service, CancellationToken ct) =>
            (await service.ServersAsync(ct)).Select(u => u.ToDto()));

        // Orders and kitchen
        admin.MapGet("/orders", async (DateTime? from, DateTime? to, string? status, OrderService service,
                CancellationToken ct) =>
            (await service.ForStaffAsync(from?.ToUniversalTime(), to?.ToUniversalTime(), status, ct))
            .Select(o => o.ToDto()));
        admin.MapGet("/orders/{id}", async (string id, OrderService service, CancellationToken ct) =>
            (await service.GetAsync(id, ct)).ToDto());
        admin.MapPost("/orders", async (PlaceOrderRequest request, OrderService service, CancellationToken ct) =>
        {
            var (order, created) = await service.PlaceAsync(request, ct);
            return created
                ? Results.Created($"/api/v1/admin/orders/{order.Id}", order.ToDto())
                : Results.Ok(order.ToDto());
        });
        admin.MapPost("/orders/{id}/status", async (string id, StatusChangeRequest request, OrderService service,
                CancellationToken ct) => (await service.ChangeStatusAsync(id, request, ct)).ToDto());

        // Bills: payments taken at the billing counter, and refunds
        admin.MapGet("/bills", async (DateTime? from, DateTime? to, BillingService service, CancellationToken ct) =>
            (await service.ForStaffAsync(from?.ToUniversalTime(), to?.ToUniversalTime(), ct))
            .Select(i => i.ToDto()));
        admin.MapGet("/bills/{id}", async (string id, BillingService service, CancellationToken ct) =>
            (await service.GetAsync(id, ct)).ToDto());
        admin.MapPost("/bills/{id}/payments", async (string id, CounterPaymentRequest request,
                BillingService service, CancellationToken ct) =>
            {
                var (payment, invoice) = await service.RecordCounterPaymentAsync(id, request, ct);
                return new PaymentResultDto(payment.ToDto(), invoice.ToDto());
            });
        admin.MapPost("/payments/{id}/refunds", async (string id, RefundRequest request, BillingService service,
                CancellationToken ct) =>
            {
                var (refund, invoice) = await service.RefundAsync(id, request, ct);
                return new { refund = refund.ToDto(), invoice = invoice.ToDto() };
            });

        // Staff and activity
        admin.MapGet("/staff", async (StaffService service, CancellationToken ct) =>
            (await service.ListAsync(ct)).Select(u => u.ToDto()));
        admin.MapPost("/staff", async (CreateStaffRequest request, StaffService service, CancellationToken ct) =>
        {
            var user = await service.CreateAsync(request, ct);
            return Results.Created($"/api/v1/admin/staff/{user.Id}", user.ToDto());
        });
        admin.MapPatch("/staff/{id:long}", async (long id, UpdateStaffRequest request, StaffService service,
                CancellationToken ct) => (await service.UpdateAsync(id, request, ct)).ToDto());
        admin.MapPut("/staff/{id:long}/access", async (long id, UpdateStaffAccessRequest request,
                StaffService service, CancellationToken ct) =>
            (await service.UpdateAccessAsync(id, request, ct)).ToDto());
        admin.MapPost("/staff/{id:long}/password", async (long id, PasswordRequest request, StaffService service,
                CancellationToken ct) =>
            {
                await service.ResetPasswordAsync(id, request, ct);
                return Results.NoContent();
            });
        admin.MapGet("/audit", async (DateTime? from, DateTime? to, string? action, int? limit,
                StaffService service, CancellationToken ct) =>
            (await service.AuditAsync(from?.ToUniversalTime(), to?.ToUniversalTime(), action, limit ?? 300, ct))
            .Select(a => a.ToDto()));

        // Inventory
        admin.MapGet("/inventory", (InventoryService service, CancellationToken ct) => service.ListAsync(ct));
        admin.MapPost("/inventory", async (InventoryItemRequest request, InventoryService service,
                CancellationToken ct) => (await service.CreateAsync(request, ct)).ToDto());
        admin.MapPut("/inventory/{id}", async (string id, InventoryItemRequest request, InventoryService service,
                CancellationToken ct) => (await service.UpdateAsync(id, request, ct)).ToDto());
        admin.MapPost("/inventory/{id}/adjustments", async (string id, AdjustmentRequest request,
                InventoryService service, CancellationToken ct) =>
            (await service.AdjustAsync(id, request, ct)).ToDto());

        // Terms & Conditions and Privacy Policy: versions, publishing, and
        // the guests' acceptance history.
        admin.MapGet("/legal/documents", (LegalService service, CancellationToken ct) => service.ListAsync(ct));
        admin.MapPost("/legal/documents", async (LegalDocumentRequest request, LegalService service,
            CancellationToken ct) =>
        {
            var document = await service.CreateAsync(request, ct);
            return Results.Created($"/api/v1/admin/legal/documents/{document.Id}", document);
        });
        admin.MapPut("/legal/documents/{id:long}", (long id, LegalDocumentRequest request, LegalService service,
            CancellationToken ct) => service.UpdateAsync(id, request, ct));
        admin.MapDelete("/legal/documents/{id:long}", async (long id, LegalService service, CancellationToken ct) =>
        {
            await service.DeleteDraftAsync(id, ct);
            return Results.NoContent();
        });
        admin.MapPost("/legal/documents/{id:long}/publish", (long id, LegalService service, CancellationToken ct) =>
            service.PublishAsync(id, ct));
        admin.MapPost("/legal/documents/{id:long}/unpublish", (long id, LegalService service,
            CancellationToken ct) => service.UnpublishAsync(id, ct));
        admin.MapGet("/legal/acceptances", (string? kind, int? version, Guid? customer, DateTime? from,
                DateTime? to, int? limit, LegalService service, CancellationToken ct) =>
            service.AcceptancesAsync(kind, version, customer, from?.ToUniversalTime(), to?.ToUniversalTime(),
                limit ?? 300, ct));

        // Reports (restaurant days, inclusive)
        admin.MapGet("/reports/summary", (DateOnly from, DateOnly to, ReportService service,
            CancellationToken ct) => service.SummaryAsync(from, to, ct));
    }
}

public static class RateLimits
{
    public const string Login = "login";
    public const string Guest = "guest";
    public const string Orders = "orders";
}
