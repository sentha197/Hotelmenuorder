using System.Net.Http.Json;
using System.Text.Json;
using DineQR.Api.Contracts;
using DineQR.Api.Infrastructure;
using Microsoft.AspNetCore.Http.Connections;
using Microsoft.AspNetCore.SignalR;
using Microsoft.AspNetCore.SignalR.Client;
using Microsoft.Extensions.DependencyInjection;

namespace DineQR.Api.Tests;

/// The live tracking hub (`/hubs/delivery-tracking`) over a real SignalR
/// connection: only the order's own customer joins its group, and the
/// partner's positions reach them (and staff) but nobody else.
[Collection(ApiCollection.Name)]
public class DeliveryHubTests(ApiFactory api)
{
    private HubConnection Connect(string token) =>
        new HubConnectionBuilder()
            .WithUrl(new Uri(api.Server.BaseAddress, "/hubs/delivery-tracking"), options =>
            {
                options.AccessTokenProvider = () => Task.FromResult<string?>(token);
                options.HttpMessageHandlerFactory = _ => api.Server.CreateHandler();
                options.Transports = HttpTransportType.LongPolling;
            })
            .Build();

    private async Task<string> TokenOf(string url, object body)
    {
        var response = await api.Anonymous().PostJsonAsync(url, body);
        var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        return json.RootElement.TryGetProperty("guestToken", out var guest)
            ? guest.GetString()!
            : json.RootElement.GetProperty("auth").GetProperty("accessToken").GetString()!;
    }

    [Fact]
    public async Task Positions_reach_the_orders_customer_and_staff_and_nobody_else()
    {
        var owner = await api.OwnerAsync();
        await (await owner.PutAsJsonAsync("/api/v1/admin/delivery/settings", new DeliverySettingsDto(
            true, 13.0827, 80.2707, 10_000, false, 8000, 60, 3000, 800), Json.Options)).ReadAsync<DeliverySettingsDto>();
        var phone = "97" + Random.Shared.Next(10_000_000, 99_999_999);
        var partnerDto = await (await owner.PostJsonAsync("/api/v1/admin/delivery/partners",
            new { name = "Hub Rider", phone, vehicleType = "scooter", vehicleNumber = "TN 02 CD 5678" }))
            .ReadAsync<PartnerDto>();
        await api.Anonymous().PostJsonAsync("/api/v1/delivery-partners/otp", new { phone });
        var code = api.Services.GetRequiredService<TestSms>().Codes["+91" + phone];
        var partnerToken = await TokenOf("/api/v1/delivery-partners/login", new { phone, code });
        var partner = api.WithToken(partnerToken);
        await (await partner.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = true },
            Json.Options)).ReadAsync<PartnerDto>();

        var customerToken = await TokenOf("/api/v1/guest/sessions", new { qrPayload = "DINEQR:DELIVERY" });
        var customer = api.WithToken(customerToken);
        await ApiFactory.AcceptLegalAsync(customer);
        var order = await (await customer.PostJsonAsync("/api/v1/orders", new
        {
            lines = new[] { new { itemId = "chicken_65", quantity = 1, options = (object?)null } },
            idempotencyKey = HttpTestExtensions.Key(),
            orderType = "delivery",
            delivery = new
            {
                name = "Hub Customer", phone = "9840099999", address = "7, Lake View Road, T Nagar, Chennai",
                latitude = 13.0604, longitude = 80.2496,
            },
        })).ReadAsync<OrderDto>();
        await (await owner.PostJsonAsync($"/api/v1/admin/orders/{order.Id}/status", new { target = "accepted" }))
            .ReadAsync<OrderDto>();
        await (await owner.PostJsonAsync($"/api/v1/admin/delivery/orders/{order.Id}/assign",
            new { partnerId = partnerDto.Id })).ReadAsync<StaffDeliveryDto>();

        var strangerToken = await TokenOf("/api/v1/guest/sessions", new { qrPayload = "DINEQR:DELIVERY" });
        var staffToken = (await (await api.Anonymous().PostJsonAsync("/api/v1/auth/login",
            new { email = ApiFactory.OwnerEmail, password = ApiFactory.OwnerPassword })).ReadAsync<AuthResponse>()).AccessToken;

        await using var customerHub = Connect(customerToken);
        await using var strangerHub = Connect(strangerToken);
        await using var staffHub = Connect(staffToken);
        await using var partnerHub = Connect(partnerToken);
        var customerGot = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        var customerStatus = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        var strangerGot = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        var staffGot = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        var partnerOffer = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        customerHub.On<JsonElement>("location", e => customerGot.TrySetResult(e));
        customerHub.On<JsonElement>("delivery", e => customerStatus.TrySetResult(e));
        strangerHub.On<JsonElement>("location", e => strangerGot.TrySetResult(e));
        staffHub.On<JsonElement>("partnerLocation", e => staffGot.TrySetResult(e));
        partnerHub.On<JsonElement>("offer", e => partnerOffer.TrySetResult(e));
        await Task.WhenAll(customerHub.StartAsync(), strangerHub.StartAsync(), staffHub.StartAsync(),
            partnerHub.StartAsync());

        Assert.True(await customerHub.InvokeAsync<bool>("TrackOrder", order.Id));
        Assert.False(await strangerHub.InvokeAsync<bool>("TrackOrder", order.Id));
        await Assert.ThrowsAsync<HubException>(() =>
            customerHub.InvokeAsync<LocationAckDto>("UpdateLocation", new { latitude = 13.08, longitude = 80.27 }));

        // An offer reaches the partner's own group (a second order, assigned now
        // that the partner's hub is connected, would; here: accept the first).
        await (await partner.PostAsync($"/api/v1/delivery-partners/orders/{order.Id}/accept", null))
            .ReadAsync<PartnerDeliveryDto>();
        var status = await customerStatus.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal("assigned", status.GetProperty("status").GetString());

        var ack = await partnerHub.InvokeAsync<LocationAckDto>("UpdateLocation", new
        {
            latitude = 13.0826, longitude = 80.2705, accuracy = 6.0, speed = 4.0, heading = 180.0,
            recordedAt = DateTime.UtcNow,
        });
        Assert.Equal(1, ack.Accepted);
        Assert.Equal(order.Id, ack.OrderId);
        Assert.InRange(ack.NextInterval, 3, 15);

        var location = await customerGot.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(13.0826, location.GetProperty("location").GetProperty("latitude").GetDouble(), 4);
        Assert.True(location.GetProperty("route").GetProperty("etaSeconds").GetInt32() > 0);
        var staffLocation = await staffGot.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(partnerDto.Id, staffLocation.GetProperty("partnerId").GetString());
        await Task.Delay(500);
        Assert.False(strangerGot.Task.IsCompleted);

        // Leave the partner free for other tests.
        await owner.PostJsonAsync($"/api/v1/admin/delivery/orders/{order.Id}/unassign", new { });
        await partner.PutAsJsonAsync("/api/v1/delivery-partners/availability", new { online = false }, Json.Options);
        _ = partnerOffer;
    }
}
