using DineQR.Api.Contracts;

namespace DineQR.Api.Infrastructure;

/// The staff refresh token for browsers, as an HttpOnly cookie that page
/// scripts cannot read (so a script injected into the page cannot steal the
/// 8-hour sign-in). A browser asks for it with the `X-DineQR-Auth: cookie`
/// header on sign-in, refresh and sign-out; the token is then left out of the
/// JSON. The mobile apps send no such header and keep receiving the token in
/// the body for their secure storage.
///
/// The cookie is Secure, SameSite=Strict and sent only to `/api/v1/auth`. A
/// refresh or sign-out reads it only when the custom header is present, which
/// a cross-site form cannot send (and a cross-site script cannot without a
/// CORS preflight the API refuses).
public static class AuthCookies
{
    public const string Header = "X-DineQR-Auth";
    public const string Name = "dineqr_refresh";
    public const string Path = "/api/v1/auth";

    public static bool Wanted(HttpRequest request) =>
        string.Equals(request.Headers[Header].ToString(), "cookie", StringComparison.OrdinalIgnoreCase);

    /// The refresh token from the body, else (for a browser) from the cookie.
    public static string? TokenFrom(HttpRequest request, string? bodyToken) =>
        !string.IsNullOrEmpty(bodyToken) ? bodyToken
        : Wanted(request) ? request.Cookies[Name]
        : null;

    /// For a browser: moves the refresh token into the cookie.
    public static AuthResponse Issue(HttpContext http, AuthResponse response)
    {
        if (!Wanted(http.Request) || response.RefreshToken == null) return response;
        http.Response.Cookies.Append(Name, response.RefreshToken, Options(response.SessionExpiresAt));
        return response with { RefreshToken = null };
    }

    public static void Clear(HttpContext http)
    {
        if (Wanted(http.Request)) http.Response.Cookies.Delete(Name, Options(null));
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
