using System.Net;
using System.Net.Http.Json;
using DineQR.Api.Contracts;
using DineQR.Api.Infrastructure;

namespace DineQR.Api.Tests;

/// The printed table code as proof of presence, the browser refresh cookie
/// and the browser security headers.
[Collection(ApiCollection.Name)]
public class SecurityTests(ApiFactory api)
{
    // ------------------------------------------------- printed table codes

    [Theory]
    [InlineData("DINEQR:TABLE:04")]
    [InlineData("DINEQR:TABLE:04:0000000000000000")]
    [InlineData("DINEQR:TABLE:04:abc")]
    public async Task A_table_number_without_its_printed_key_starts_no_session(string payload)
    {
        var response = await api.Anonymous().PostJsonAsync("/api/v1/guest/sessions", new { qrPayload = payload });
        Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        Assert.Equal("tableCodeRequired", await response.ErrorCodeAsync());
    }

    [Fact]
    public async Task The_printed_code_starts_a_session_and_a_rescan_keeps_it()
    {
        var code = api.Code(4);
        var first = await (await api.Anonymous().PostJsonAsync("/api/v1/guest/sessions", new { qrPayload = code }))
            .ReadAsync<GuestSessionResponse>();
        Assert.Equal(4, first.TableNumber);
        // Uppercase (some scanners) is the same key.
        Assert.True((await api.Anonymous().PostJsonAsync("/api/v1/guest/sessions",
            new { qrPayload = code.ToUpperInvariant() })).IsSuccessStatusCode);

        // The guest already holding table 4's session resumes with the plain
        // number (the apps re-ask on resume without the card in hand).
        var resumed = await (await api.WithToken(first.GuestToken).PostJsonAsync("/api/v1/guest/sessions",
            new { qrPayload = "DINEQR:TABLE:04" })).ReadAsync<GuestSessionResponse>();
        Assert.Equal(4, resumed.TableNumber);

        // ...but not another table's.
        var other = await api.WithToken(first.GuestToken).PostJsonAsync("/api/v1/guest/sessions",
            new { qrPayload = "DINEQR:TABLE:05" });
        Assert.Equal(HttpStatusCode.Forbidden, other.StatusCode);
    }

    [Fact]
    public async Task Staff_get_each_tables_key_but_guests_never_do()
    {
        var owner = await api.OwnerAsync();
        var tables = await (await owner.GetAsync("/api/v1/admin/tables")).ReadAsync<List<TableDto>>();
        Assert.All(tables, t => Assert.Equal(api.Code(t.Number), $"DINEQR:TABLE:{t.Number:00}:{t.QrKey}"));
        Assert.Equal(tables.Count, tables.Select(t => t.QrKey).Distinct().Count());

        var anonymous = await api.Anonymous().GetStringAsync("/api/v1/tables");
        Assert.DoesNotContain("qrKey", anonymous, StringComparison.OrdinalIgnoreCase);
    }

    // ------------------------------------------------- staff refresh cookie

    [Fact]
    public async Task A_browser_keeps_the_refresh_token_in_an_http_only_cookie()
    {
        var client = api.Anonymous();
        using var login = new HttpRequestMessage(HttpMethod.Post, "/api/v1/auth/login")
        {
            Content = JsonContent.Create(new { email = ApiFactory.OwnerEmail, password = ApiFactory.OwnerPassword }),
        };
        login.Headers.Add(AuthCookies.Header, "cookie");
        var signedIn = await client.SendAsync(login);
        Assert.Equal(HttpStatusCode.OK, signedIn.StatusCode);
        var body = await signedIn.Content.ReadAsStringAsync();
        Assert.DoesNotContain("refreshToken", body, StringComparison.OrdinalIgnoreCase);
        var cookie = Assert.Single(signedIn.Headers.GetValues("Set-Cookie"));
        Assert.StartsWith($"{AuthCookies.Name}=", cookie);
        Assert.Contains("httponly", cookie, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("secure", cookie, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("samesite=strict", cookie, StringComparison.OrdinalIgnoreCase);
        Assert.Contains($"path={AuthCookies.Path}", cookie, StringComparison.OrdinalIgnoreCase);
        var pair = cookie.Split(';')[0];

        // Without the header the cookie is ignored (no cross-site refresh).
        using var bare = new HttpRequestMessage(HttpMethod.Post, "/api/v1/auth/refresh")
        {
            Content = JsonContent.Create(new { }),
        };
        bare.Headers.Add("Cookie", pair);
        Assert.Equal(HttpStatusCode.Unauthorized, (await client.SendAsync(bare)).StatusCode);

        using var refresh = new HttpRequestMessage(HttpMethod.Post, "/api/v1/auth/refresh")
        {
            Content = JsonContent.Create(new { }),
        };
        refresh.Headers.Add("Cookie", pair);
        refresh.Headers.Add(AuthCookies.Header, "cookie");
        var renewed = await client.SendAsync(refresh);
        Assert.Equal(HttpStatusCode.OK, renewed.StatusCode);
        Assert.DoesNotContain("refreshToken", await renewed.Content.ReadAsStringAsync(),
            StringComparison.OrdinalIgnoreCase);
        var rotated = Assert.Single(renewed.Headers.GetValues("Set-Cookie")).Split(';')[0];
        Assert.NotEqual(pair, rotated);

        using var logout = new HttpRequestMessage(HttpMethod.Post, "/api/v1/auth/logout");
        logout.Headers.Add("Cookie", rotated);
        logout.Headers.Add(AuthCookies.Header, "cookie");
        Assert.Equal(HttpStatusCode.NoContent, (await client.SendAsync(logout)).StatusCode);

        using var after = new HttpRequestMessage(HttpMethod.Post, "/api/v1/auth/refresh")
        {
            Content = JsonContent.Create(new { }),
        };
        after.Headers.Add("Cookie", rotated);
        after.Headers.Add(AuthCookies.Header, "cookie");
        Assert.Equal(HttpStatusCode.Unauthorized, (await client.SendAsync(after)).StatusCode);
    }

    [Fact]
    public async Task The_mobile_apps_still_get_the_refresh_token_in_the_body()
    {
        var response = await api.Anonymous().PostJsonAsync("/api/v1/auth/login",
            new { email = ApiFactory.OwnerEmail, password = ApiFactory.OwnerPassword });
        var tokens = await response.ReadAsync<AuthResponse>();
        Assert.False(string.IsNullOrEmpty(tokens.RefreshToken));
        Assert.False(response.Headers.Contains("Set-Cookie"));
    }

    // ------------------------------------------------- security headers

    [Theory]
    [InlineData("/api/v1/settings", "default-src 'none'")]
    [InlineData("/health", "frame-ancestors 'none'")]
    public async Task Every_response_carries_the_browser_security_headers(string path, string policyPart)
    {
        var response = await api.Anonymous().GetAsync(path);
        Assert.Contains(policyPart, Header(response, "Content-Security-Policy"));
        Assert.Equal("nosniff", Header(response, "X-Content-Type-Options"));
        Assert.Equal("DENY", Header(response, "X-Frame-Options"));
        Assert.Equal("strict-origin-when-cross-origin", Header(response, "Referrer-Policy"));
        Assert.Contains("camera=(self)", Header(response, "Permissions-Policy"));
        Assert.Equal("same-origin", Header(response, "Cross-Origin-Opener-Policy"));
    }

    private static string Header(HttpResponseMessage response, string name) =>
        response.Headers.TryGetValues(name, out var values) ? string.Join(",", values)
        : response.Content.Headers.TryGetValues(name, out var content) ? string.Join(",", content)
        : "";
}
