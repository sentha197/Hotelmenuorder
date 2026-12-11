using System.Globalization;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using DineQR.Api.Domain;

namespace DineQR.Api.Services.Delivery;

/// The `Delivery` configuration section.
public sealed class DeliveryOptions
{
    /// Added to 10-digit numbers typed without a country code (India: 91).
    public string DefaultCountryCode { get; set; } = "91";

    public int OtpLength { get; set; } = 6;
    public int OtpMinutes { get; set; } = 5;
    public int OtpMaxAttempts { get; set; } = 5;

    /// Seconds before another code may be sent to the same number.
    public int OtpResendSeconds { get; set; } = 45;

    /// Codes per number per hour.
    public int OtpPerHour { get; set; } = 6;

    /// A partner's sign-in lasts this long (refreshed tokens never outlive it).
    public int PartnerSessionDays { get; set; } = 30;

    /// Stored GPS points older than this are deleted.
    public int LocationRetentionDays { get; set; } = 30;

    /// How often the dispatcher looks at offers and unassigned orders.
    public int DispatchIntervalSeconds { get; set; } = 5;

    /// In Development and Testing only, with no SMS provider: write sign-in
    /// codes to the server log so the flow can be tried. Never in production.
    public bool LogCodesInDevelopment { get; set; } = true;
}

/// The `GoogleMaps` section. [ServerKey] is a server-side key restricted to
/// the Routes API (and to the server's IP where the host allows it). It is
/// never sent to the apps: they have their own platform-restricted keys.
public sealed class GoogleMapsOptions
{
    public string ServerKey { get; set; } = "";

    /// `TWO_WHEELER` (motorbikes and scooters; available in India and other
    /// countries) or `DRIVE`.
    public string TravelMode { get; set; } = "TWO_WHEELER";

    /// Never ask Google for a new route for the same order more often than this.
    public int MinRecomputeSeconds { get; set; } = 60;

    /// Ask again once the partner is this far from the route drawn.
    public int OffRouteMeters { get; set; } = 120;

    /// Ask again after this long even when on the route (traffic changes).
    public int MaxRouteAgeSeconds { get; set; } = 300;

    public bool Configured => ServerKey.Trim().Length > 0;
}

/// The `Sms:Msg91` section.
public sealed class Msg91Options
{
    public string AuthKey { get; set; } = "";

    /// The DLT-approved OTP template id from the MSG91 dashboard. The template
    /// must contain the `##OTP##` variable.
    public string TemplateId { get; set; } = "";
    public string BaseUrl { get; set; } = "https://control.msg91.com";

    public bool Configured => AuthKey.Trim().Length > 0 && TemplateId.Trim().Length > 0;
}

// ------------------------------------------------------------------ SMS

public interface ISmsSender
{
    /// Whether codes can really be sent (an SMS provider is configured).
    bool CanSend { get; }

    /// Whether codes reach the partner some other way (Development log).
    bool CanSignIn { get; }

    Task SendOtpAsync(string phoneE164, string code, CancellationToken ct);
}

/// MSG91's OTP API (`POST /api/v5/otp`) with our own code: MSG91 delivers the
/// SMS through the restaurant's DLT-approved template; DineQR still generates
/// and checks the code. Written from MSG91's public documentation and not
/// yet tried against a live MSG91 account.
public sealed class Msg91SmsSender(HttpClient http, Msg91Options options, ILogger<Msg91SmsSender> logger) : ISmsSender
{
    public bool CanSend => true;
    public bool CanSignIn => true;

    public async Task SendOtpAsync(string phoneE164, string code, CancellationToken ct)
    {
        var mobile = phoneE164.TrimStart('+');
        var url = $"{options.BaseUrl.TrimEnd('/')}/api/v5/otp" +
                  $"?template_id={Uri.EscapeDataString(options.TemplateId.Trim())}" +
                  $"&mobile={Uri.EscapeDataString(mobile)}&otp={Uri.EscapeDataString(code)}";
        using var request = new HttpRequestMessage(HttpMethod.Post, url)
        {
            Content = JsonContent.Create(new { }),
        };
        request.Headers.Add("authkey", options.AuthKey.Trim());
        HttpResponseMessage response;
        try
        {
            response = await http.SendAsync(request, ct);
        }
        catch (Exception error) when (error is HttpRequestException or TaskCanceledException)
        {
            logger.LogWarning(error, "MSG91 could not be reached");
            throw SmsFailed();
        }
        var body = await response.Content.ReadAsStringAsync(ct);
        // MSG91 answers {"type":"success",...} or {"type":"error","message":...}.
        var ok = response.IsSuccessStatusCode && body.Contains("\"success\"", StringComparison.OrdinalIgnoreCase);
        if (!ok)
        {
            // The body never holds the code (we sent it in the query), but keep
            // the log short anyway.
            logger.LogWarning("MSG91 refused the OTP SMS: {Status} {Body}", (int)response.StatusCode,
                body.Length > 200 ? body[..200] : body);
            throw SmsFailed();
        }
    }

    private static Infrastructure.ApiException SmsFailed() =>
        Infrastructure.ApiException.Unavailable("smsFailed",
            "The sign-in code could not be sent. Please try again in a minute.");
}

/// No SMS provider configured. In Development/Testing the code is written to
/// the server log (so the flow can be tried locally); in production sign-in
/// by code is refused, because nobody would receive it.
public sealed class FallbackSmsSender(bool logCodes, ILogger<FallbackSmsSender> logger) : ISmsSender
{
    public bool CanSend => false;
    public bool CanSignIn => logCodes;

    public Task SendOtpAsync(string phoneE164, string code, CancellationToken ct)
    {
        if (!logCodes)
        {
            throw Infrastructure.ApiException.Unavailable("smsNotConfigured",
                "Sign-in by SMS is not set up on this server yet. Ask the restaurant to configure it.");
        }
        logger.LogWarning("DEVELOPMENT ONLY: sign-in code for {Phone} is {Code} (no SMS provider configured)",
            phoneE164, code);
        return Task.CompletedTask;
    }
}

// --------------------------------------------------------------- routes

public sealed record RoutePoint(double Latitude, double Longitude);

/// A road route from Google: the line to draw, its length and duration.
public sealed record RoadRoute(List<RoutePoint> Points, string Polyline, int DistanceMeters, int DurationSeconds);

public interface IRouteProvider
{
    bool Configured { get; }

    /// The road route from [origin] through [via] (if any) to [destination],
    /// or null when no route could be had (the caller then estimates).
    Task<RoadRoute?> RouteAsync(RoutePoint origin, RoutePoint? via, RoutePoint destination, CancellationToken ct);
}

/// Google Maps Platform Routes API (`directions/v2:computeRoutes`), the
/// successor of the Directions API. Called only by [TrackingService], which
/// caches each order's route and asks again only when the partner leaves
/// it, after a pickup, or when it is old: never on every GPS update. Not yet
/// tried against a live key from this repository.
public sealed class GoogleRoutesProvider(HttpClient http, GoogleMapsOptions options, ILogger<GoogleRoutesProvider> logger)
    : IRouteProvider
{
    public bool Configured => options.Configured;

    public async Task<RoadRoute?> RouteAsync(RoutePoint origin, RoutePoint? via, RoutePoint destination,
        CancellationToken ct)
    {
        if (!Configured) return null;
        static object Waypoint(RoutePoint p) =>
            new { location = new { latLng = new { latitude = p.Latitude, longitude = p.Longitude } } };
        var body = new Dictionary<string, object>
        {
            ["origin"] = Waypoint(origin),
            ["destination"] = Waypoint(destination),
            ["travelMode"] = options.TravelMode,
            ["polylineEncoding"] = "ENCODED_POLYLINE",
        };
        if (options.TravelMode is "DRIVE" or "TWO_WHEELER") body["routingPreference"] = "TRAFFIC_AWARE";
        if (via != null) body["intermediates"] = new[] { Waypoint(via) };
        using var request = new HttpRequestMessage(HttpMethod.Post,
            "https://routes.googleapis.com/directions/v2:computeRoutes")
        {
            Content = JsonContent.Create(body),
        };
        request.Headers.Add("X-Goog-Api-Key", options.ServerKey.Trim());
        request.Headers.Add("X-Goog-FieldMask", "routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline");
        try
        {
            using var response = await http.SendAsync(request, ct);
            if (!response.IsSuccessStatusCode)
            {
                logger.LogWarning("Routes API answered {Status}", (int)response.StatusCode);
                return null;
            }
            var parsed = await response.Content.ReadFromJsonAsync<RoutesResponse>(cancellationToken: ct);
            var route = parsed?.Routes?.FirstOrDefault();
            if (route?.Polyline?.EncodedPolyline is not { Length: > 0 } encoded) return null;
            var seconds = int.TryParse((route.Duration ?? "0s").TrimEnd('s').Split('.')[0],
                NumberStyles.Integer, CultureInfo.InvariantCulture, out var s) ? s : 0;
            return new RoadRoute(Polyline.Decode(encoded), encoded, route.DistanceMeters, seconds);
        }
        catch (Exception error) when (error is HttpRequestException or TaskCanceledException or JsonException)
        {
            logger.LogWarning(error, "Routes API call failed");
            return null;
        }
    }

    private sealed record RoutesResponse([property: JsonPropertyName("routes")] List<RouteItem>? Routes);

    private sealed record RouteItem(
        [property: JsonPropertyName("distanceMeters")] int DistanceMeters,
        [property: JsonPropertyName("duration")] string? Duration,
        [property: JsonPropertyName("polyline")] PolylineItem? Polyline);

    private sealed record PolylineItem([property: JsonPropertyName("encodedPolyline")] string? EncodedPolyline);
}

/// Google's encoded polyline format, and distances along a line.
public static class Polyline
{
    public static List<RoutePoint> Decode(string encoded)
    {
        var points = new List<RoutePoint>();
        int index = 0, lat = 0, lng = 0;
        while (index < encoded.Length)
        {
            lat += Next(encoded, ref index);
            if (index >= encoded.Length) break;
            lng += Next(encoded, ref index);
            points.Add(new RoutePoint(lat / 1e5, lng / 1e5));
        }
        return points;
    }

    private static int Next(string encoded, ref int index)
    {
        int result = 0, shift = 0, b;
        do
        {
            b = encoded[index++] - 63;
            result |= (b & 0x1f) << shift;
            shift += 5;
        } while (b >= 0x20 && index < encoded.Length);
        return (result & 1) != 0 ? ~(result >> 1) : result >> 1;
    }

    public static string Encode(IEnumerable<RoutePoint> points)
    {
        var builder = new StringBuilder();
        int lastLat = 0, lastLng = 0;
        foreach (var point in points)
        {
            var lat = (int)Math.Round(point.Latitude * 1e5);
            var lng = (int)Math.Round(point.Longitude * 1e5);
            Write(builder, lat - lastLat);
            Write(builder, lng - lastLng);
            lastLat = lat;
            lastLng = lng;
        }
        return builder.ToString();
    }

    private static void Write(StringBuilder builder, int value)
    {
        var v = value < 0 ? ~(value << 1) : value << 1;
        while (v >= 0x20)
        {
            builder.Append((char)((0x20 | (v & 0x1f)) + 63));
            v >>= 5;
        }
        builder.Append((char)(v + 63));
    }

    public static double Distance(RoutePoint a, RoutePoint b) =>
        GeofenceRules.Distance(a.Latitude, a.Longitude, b.Latitude, b.Longitude);

    /// Where [position] is along [line]: how far it is from the line, how far
    /// along the line its nearest point lies, and the line's total length.
    /// Uses a local flat projection per segment (fine at city scale).
    public static (double OffLine, double Along, double Total) Project(IReadOnlyList<RoutePoint> line,
        RoutePoint position)
    {
        if (line.Count == 0) return (double.MaxValue, 0, 0);
        if (line.Count == 1) return (Distance(line[0], position), 0, 0);
        double best = double.MaxValue, bestAlong = 0, travelled = 0;
        for (var i = 0; i < line.Count - 1; i++)
        {
            var a = line[i];
            var b = line[i + 1];
            var segment = Distance(a, b);
            // Metres per degree around this segment.
            var mLat = 111_320.0;
            var mLng = 111_320.0 * Math.Cos(a.Latitude * Math.PI / 180);
            var bx = (b.Longitude - a.Longitude) * mLng;
            var by = (b.Latitude - a.Latitude) * mLat;
            var px = (position.Longitude - a.Longitude) * mLng;
            var py = (position.Latitude - a.Latitude) * mLat;
            var lengthSquared = bx * bx + by * by;
            var t = lengthSquared == 0 ? 0 : Math.Clamp((px * bx + py * by) / lengthSquared, 0, 1);
            var dx = px - t * bx;
            var dy = py - t * by;
            var off = Math.Sqrt(dx * dx + dy * dy);
            if (off < best)
            {
                best = off;
                bestAlong = travelled + t * segment;
            }
            travelled += segment;
        }
        return (best, bestAlong, travelled);
    }

    /// The part of [line] from the point nearest [position] to the end,
    /// starting at [position] itself.
    public static List<RoutePoint> Remaining(IReadOnlyList<RoutePoint> line, RoutePoint position)
    {
        if (line.Count < 2) return [position, .. line];
        var bestIndex = 0;
        var best = double.MaxValue;
        for (var i = 0; i < line.Count - 1; i++)
        {
            var (off, _, _) = Project([line[i], line[i + 1]], position);
            if (off < best)
            {
                best = off;
                bestIndex = i;
            }
        }
        return [position, .. line.Skip(bestIndex + 1)];
    }
}
