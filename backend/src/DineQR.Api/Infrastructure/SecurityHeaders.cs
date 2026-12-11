namespace DineQR.Api.Infrastructure;

/// Browser security headers for everything the API serves: the JSON API,
/// the customer web app (`/`) and the staff admin web app (`/admin/`).
///
/// - `Content-Security-Policy`: scripts only from this site (the web apps
///   have no inline scripts; the admin app may load Google Maps), no plugins,
///   no framing by other sites, forms and `<base>` limited to this site.
///   Inline style attributes stay allowed (the React apps set styles per
///   element); images may come from any https host (dish photos can be
///   links).
/// - `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`,
///   `Referrer-Policy`, `Permissions-Policy` (camera and location for this
///   site only: the QR scanner and the GPS ordering area),
///   `Cross-Origin-Opener-Policy`.
///
/// API responses get the strictest policy (`default-src 'none'`): JSON is
/// never rendered as a page.
public static class SecurityHeaders
{
    private const string Common =
        "base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'; " +
        "font-src 'self' data:; media-src 'self' blob:; worker-src 'self' blob:; manifest-src 'self'";

    private const string Maps = "https://*.googleapis.com https://*.gstatic.com https://*.google.com";

    // The customer web app (and its partner pages): the API and live updates
    // on this same host, plus Google Maps for delivery tracking, the delivery
    // address picker and the partner's navigation map.
    private const string CustomerPolicy =
        "default-src 'self'; script-src 'self' " + Maps + "; style-src 'self' 'unsafe-inline' " + Maps + "; " +
        "img-src 'self' data: blob: https:; connect-src 'self' " + Maps + "; " + Common;

    // The admin web app: the same, for its location picker and delivery map.

    private const string AdminPolicy =
        "default-src 'self'; script-src 'self' " + Maps + "; style-src 'self' 'unsafe-inline' " + Maps + "; " +
        "img-src 'self' data: blob: https:; connect-src 'self' " + Maps + "; " + Common;

    private const string ApiPolicy = "default-src 'none'; frame-ancestors 'none'; base-uri 'none'";

    public static IApplicationBuilder UseSecurityHeaders(this IApplicationBuilder app) =>
        app.Use((http, next) =>
        {
            http.Response.OnStarting(() =>
            {
                var headers = http.Response.Headers;
                var path = http.Request.Path;
                // Swagger UI (development or OpenApi:Enabled) uses inline
                // scripts: it keeps the other headers but no CSP.
                var swagger = path.StartsWithSegments("/swagger") || path.StartsWithSegments("/openapi");
                if (!swagger)
                {
                    headers.ContentSecurityPolicy =
                        path.StartsWithSegments("/api") || path.StartsWithSegments("/hubs") ? ApiPolicy
                        : path.StartsWithSegments("/admin") ? AdminPolicy
                        : CustomerPolicy;
                }
                headers.XContentTypeOptions = "nosniff";
                headers.XFrameOptions = "DENY";
                headers["Referrer-Policy"] = "strict-origin-when-cross-origin";
                headers["Permissions-Policy"] =
                    "camera=(self), geolocation=(self), microphone=(), payment=(), usb=(), interest-cohort=()";
                headers["Cross-Origin-Opener-Policy"] = "same-origin";
                headers["X-Permitted-Cross-Domain-Policies"] = "none";
                return Task.CompletedTask;
            });
            return next(http);
        });
}
