using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using DineQR.Api.Contracts;
using DineQR.Api.Data;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using Microsoft.EntityFrameworkCore;
using Microsoft.IdentityModel.Tokens;

namespace DineQR.Api.Services.Delivery;

/// Delivery partner sign-in: a one-time code sent by SMS to their phone,
/// then short-lived access tokens with rotating refresh tokens (as for
/// staff). A phone number the restaurant does not know yet may register;
/// the restaurant must verify the new partner before they can go online.
public sealed partial class PartnerAuthService(
    AppDbContext db,
    TokenService tokens,
    JwtOptions jwt,
    DeliveryOptions options,
    ISmsSender sms,
    TimeProvider clock,
    ILogger<PartnerAuthService> logger)
{
    private DateTime Now => clock.GetUtcNow().UtcDateTime;

    private static readonly TimeSpan RegistrationWindow = TimeSpan.FromMinutes(15);

    [GeneratedRegex(@"^\+[1-9]\d{7,14}$")]
    private static partial Regex E164();

    /// `+919876543210` from what a person typed: spaces, dashes and brackets
    /// dropped, a leading 0 dropped, the default country code added to a
    /// 10-digit number. Throws a validation error for anything else.
    public static string NormalizePhone(string? raw, string defaultCountryCode, string field = "phone")
    {
        var text = (raw ?? "").Trim();
        var plus = text.StartsWith('+') || text.StartsWith("00", StringComparison.Ordinal);
        var digits = new string(text.Where(char.IsAsciiDigit).ToArray());
        if (text.StartsWith("00", StringComparison.Ordinal)) digits = digits[2..];
        string e164;
        if (plus) e164 = "+" + digits;
        else if (digits.Length == 11 && digits.StartsWith('0')) e164 = $"+{defaultCountryCode}{digits[1..]}";
        else if (digits.Length == 10) e164 = $"+{defaultCountryCode}{digits}";
        else if (digits.Length > 10 && digits.StartsWith(defaultCountryCode, StringComparison.Ordinal)) e164 = "+" + digits;
        else e164 = "";
        if (!E164().IsMatch(e164))
        {
            throw ApiException.Validation(field, "Enter a valid mobile number.");
        }
        return e164;
    }

    public string Normalize(string? raw) => NormalizePhone(raw, options.DefaultCountryCode);

    /// `+91 ••••• •3210`: enough to recognise, not enough to copy.
    public static string Mask(string phone) =>
        phone.Length <= 6 ? phone : phone[..3] + new string('•', phone.Length - 7) + phone[^4..];

    private byte[] OtpKey => HMACSHA256.HashData(Encoding.UTF8.GetBytes(jwt.SigningKey),
        Encoding.UTF8.GetBytes("dineqr-partner-otp-v1"));

    private string HashCode(string phone, string code) =>
        Convert.ToHexString(HMACSHA256.HashData(OtpKey, Encoding.UTF8.GetBytes($"{phone}:{code}")));

    // ------------------------------------------------------------- codes

    public async Task<PartnerOtpResponse> RequestCodeAsync(PartnerOtpRequest request, CancellationToken ct)
    {
        var phone = Normalize(request.Phone);
        if (!sms.CanSignIn)
        {
            throw ApiException.Unavailable("smsNotConfigured",
                "Sign-in by SMS is not set up on this server yet. Ask the restaurant to configure it.");
        }
        var now = Now;
        var recent = await db.DeliveryOtpChallenges.AsNoTracking()
            .Where(c => c.PhoneNumber == phone && c.CreatedAt > now.AddHours(-1))
            .OrderByDescending(c => c.CreatedAt)
            .Select(c => c.CreatedAt)
            .ToListAsync(ct);
        if (recent.Count > 0 && recent[0] > now.AddSeconds(-options.OtpResendSeconds))
        {
            var wait = (int)Math.Ceiling((recent[0].AddSeconds(options.OtpResendSeconds) - now).TotalSeconds);
            throw new ApiException(StatusCodes.Status429TooManyRequests, "otpTooSoon",
                $"Please wait {wait} seconds before asking for another code.");
        }
        if (recent.Count >= options.OtpPerHour)
        {
            throw new ApiException(StatusCodes.Status429TooManyRequests, "otpLimit",
                "Too many codes were sent to this number. Try again in an hour.");
        }
        // A known but deactivated partner gets no code (and no hint either way
        // for unknown numbers, which may register).
        if (await db.DeliveryPartners.AnyAsync(p => p.PhoneNumber == phone && !p.IsActive, ct))
        {
            throw ApiException.Forbidden("This partner account is not active. Contact the restaurant.");
        }
        var length = Math.Clamp(options.OtpLength, 4, 8);
        var code = RandomNumberGenerator.GetInt32(0, (int)Math.Pow(10, length)).ToString($"D{length}");
        // Older unused codes stop working: only the newest one counts.
        await db.DeliveryOtpChallenges
            .Where(c => c.PhoneNumber == phone && c.ConsumedAt == null)
            .ExecuteUpdateAsync(s => s.SetProperty(c => c.ConsumedAt, now), ct);
        var challenge = new DeliveryOtpChallenge
        {
            PhoneNumber = phone,
            CodeHash = HashCode(phone, code),
            CreatedAt = now,
            ExpiresAt = now.AddMinutes(options.OtpMinutes),
        };
        db.DeliveryOtpChallenges.Add(challenge);
        await db.SaveChangesAsync(ct);
        try
        {
            await sms.SendOtpAsync(phone, code, ct);
        }
        catch
        {
            // Not sent: it must not count against the resend wait.
            db.DeliveryOtpChallenges.Remove(challenge);
            await db.SaveChangesAsync(CancellationToken.None);
            throw;
        }
        return new PartnerOtpResponse(Mask(phone), challenge.ExpiresAt, options.OtpResendSeconds, length);
    }

    public async Task<PartnerLoginResponse> LoginAsync(PartnerLoginRequest request, CancellationToken ct)
    {
        var phone = Normalize(request.Phone);
        await ConsumeCodeAsync(phone, request.Code, ct);
        var partner = await db.DeliveryPartners.FirstOrDefaultAsync(p => p.PhoneNumber == phone, ct);
        if (partner == null)
        {
            return new PartnerLoginResponse("registrationRequired", RegistrationToken: RegistrationToken(phone),
                Phone: phone);
        }
        if (!partner.IsActive)
        {
            throw ApiException.Forbidden("This partner account is not active. Contact the restaurant.");
        }
        return new PartnerLoginResponse("signedIn", await StartSessionAsync(partner, ct));
    }

    private async Task ConsumeCodeAsync(string phone, string? code, CancellationToken ct)
    {
        var now = Now;
        var entered = new string((code ?? "").Where(char.IsAsciiDigit).ToArray());
        var challenge = await db.DeliveryOtpChallenges
            .Where(c => c.PhoneNumber == phone && c.ConsumedAt == null)
            .OrderByDescending(c => c.CreatedAt)
            .FirstOrDefaultAsync(ct);
        if (challenge == null || challenge.ExpiresAt <= now)
        {
            throw ApiException.BadRequest("codeExpired", "That code has expired. Ask for a new one.");
        }
        if (challenge.Attempts >= options.OtpMaxAttempts)
        {
            throw new ApiException(StatusCodes.Status429TooManyRequests, "codeLocked",
                "Too many wrong codes. Ask for a new one.");
        }
        var matches = entered.Length > 0 && CryptographicOperations.FixedTimeEquals(
            Encoding.ASCII.GetBytes(challenge.CodeHash), Encoding.ASCII.GetBytes(HashCode(phone, entered)));
        if (!matches)
        {
            challenge.Attempts++;
            await db.SaveChangesAsync(ct);
            throw ApiException.BadRequest("invalidCode", "That code is not correct.");
        }
        challenge.ConsumedAt = now;
        await db.SaveChangesAsync(ct);
    }

    // ------------------------------------------------------ registration

    /// `<phone>.<expires>.<signature>`, base64url: proves the phone was
    /// verified a moment ago. Accepted only by [RegisterAsync].
    private string RegistrationToken(string phone)
    {
        var expires = new DateTimeOffset(Now.Add(RegistrationWindow)).ToUnixTimeSeconds();
        var payload = $"{phone}.{expires}";
        var signature = HMACSHA256.HashData(OtpKey, Encoding.UTF8.GetBytes("register:" + payload));
        return Base64UrlEncoder.Encode(payload) + "." + Base64UrlEncoder.Encode(signature);
    }

    private string PhoneFromRegistrationToken(string? token)
    {
        var parts = (token ?? "").Split('.');
        var invalid = ApiException.BadRequest("registrationExpired",
            "Your verification expired. Sign in with a new code.");
        if (parts.Length != 2) throw invalid;
        string payload;
        byte[] signature;
        try
        {
            payload = Base64UrlEncoder.Decode(parts[0]);
            signature = Base64UrlEncoder.DecodeBytes(parts[1]);
        }
        catch (FormatException)
        {
            throw invalid;
        }
        var expected = HMACSHA256.HashData(OtpKey, Encoding.UTF8.GetBytes("register:" + payload));
        if (!CryptographicOperations.FixedTimeEquals(expected, signature)) throw invalid;
        var dot = payload.LastIndexOf('.');
        if (dot < 0 || !long.TryParse(payload[(dot + 1)..], out var expires) ||
            DateTimeOffset.FromUnixTimeSeconds(expires).UtcDateTime <= Now)
        {
            throw invalid;
        }
        return payload[..dot];
    }

    public async Task<PartnerAuthDto> RegisterAsync(PartnerRegisterRequest request, CancellationToken ct)
    {
        var phone = PhoneFromRegistrationToken(request.RegistrationToken);
        var (name, vehicle, number) = DeliveryValidation.Profile(request.Name, request.VehicleType, request.VehicleNumber);
        if (await db.DeliveryPartners.AnyAsync(p => p.PhoneNumber == phone, ct))
        {
            throw ApiException.Conflict("alreadyRegistered", "This number is already registered. Sign in instead.");
        }
        var now = Now;
        var partner = new DeliveryPartner
        {
            Name = name,
            PhoneNumber = phone,
            VehicleType = vehicle,
            VehicleNumber = number,
            IsVerified = false,
            CreatedAt = now,
            UpdatedAt = now,
            CreatedByName = "Self-registered",
        };
        db.DeliveryPartners.Add(partner);
        db.AuditLogs.Add(new AuditLog
        {
            At = now,
            ActorName = name,
            ActorRole = "Delivery partner",
            Action = "delivery.partner_register",
            Summary = $"Delivery partner {name} registered with {Mask(phone)}; waiting for verification",
            TargetId = "",
        });
        await db.SaveChangesAsync(ct);
        return await StartSessionAsync(partner, ct);
    }

    // ---------------------------------------------------------- sessions

    private async Task<PartnerAuthDto> StartSessionAsync(DeliveryPartner partner, CancellationToken ct)
    {
        var now = Now;
        var session = Guid.NewGuid();
        var (refresh, hash) = TokenService.NewRefreshToken();
        var ends = now.AddDays(options.PartnerSessionDays);
        db.DeliveryPartnerSessions.Add(new DeliveryPartnerSession
        {
            PartnerId = partner.Id,
            SessionId = session,
            TokenHash = hash,
            CreatedAt = now,
            ExpiresAt = ends,
            SessionExpiresAt = ends,
        });
        partner.LastSeenAt = now;
        await db.SaveChangesAsync(ct);
        var (access, accessExpires) = tokens.PartnerAccessToken(partner.Id, session);
        return new PartnerAuthDto(access, accessExpires, refresh, ends, partner.ToDto());
    }

    /// Rotates the refresh token; a reused token ends the whole session.
    public async Task<PartnerAuthDto> RefreshAsync(string? refreshToken, CancellationToken ct)
    {
        var hash = TokenService.Hash(refreshToken ?? "");
        var token = await db.DeliveryPartnerSessions.Include(t => t.Partner)
            .FirstOrDefaultAsync(t => t.TokenHash == hash, ct);
        var now = Now;
        var ended = ApiException.Unauthorized("sessionEnded", "Your session has ended. Please sign in again.");
        if (token == null) throw ended;
        if (token.RevokedAt != null)
        {
            await RevokeAsync(token.SessionId, ct);
            logger.LogWarning("A used partner refresh token was presented again; session {Session} revoked",
                token.SessionId);
            throw ended;
        }
        if (token.ExpiresAt <= now || token.SessionExpiresAt <= now)
        {
            throw ApiException.Unauthorized("sessionExpired", "Your session expired. Please sign in again.");
        }
        if (!token.Partner.IsActive)
        {
            await RevokeAsync(token.SessionId, ct);
            throw ApiException.Unauthorized("inactive", "Your partner account is not active. Contact the restaurant.");
        }
        token.RevokedAt = now;
        var (refresh, newHash) = TokenService.NewRefreshToken();
        db.DeliveryPartnerSessions.Add(new DeliveryPartnerSession
        {
            PartnerId = token.PartnerId,
            SessionId = token.SessionId,
            TokenHash = newHash,
            CreatedAt = now,
            ExpiresAt = token.SessionExpiresAt,
            SessionExpiresAt = token.SessionExpiresAt,
        });
        token.Partner.LastSeenAt = now;
        await db.SaveChangesAsync(ct);
        var (access, accessExpires) = tokens.PartnerAccessToken(token.PartnerId, token.SessionId);
        return new PartnerAuthDto(access, accessExpires, refresh, token.SessionExpiresAt, token.Partner.ToDto());
    }

    public async Task LogoutAsync(string? refreshToken, Guid? accessSession, CancellationToken ct)
    {
        var session = accessSession;
        if (!string.IsNullOrEmpty(refreshToken))
        {
            var hash = TokenService.Hash(refreshToken);
            session = await db.DeliveryPartnerSessions.Where(t => t.TokenHash == hash)
                .Select(t => (Guid?)t.SessionId).FirstOrDefaultAsync(ct) ?? session;
        }
        if (session is { } id) await RevokeAsync(id, ct);
    }

    /// Ends every session of a partner (deactivation).
    public Task RevokeAllAsync(long partnerId, CancellationToken ct)
    {
        var now = Now;
        return db.DeliveryPartnerSessions.Where(t => t.PartnerId == partnerId && t.RevokedAt == null)
            .ExecuteUpdateAsync(s => s.SetProperty(t => t.RevokedAt, now), ct);
    }

    private Task RevokeAsync(Guid session, CancellationToken ct)
    {
        var now = Now;
        return db.DeliveryPartnerSessions.Where(t => t.SessionId == session && t.RevokedAt == null)
            .ExecuteUpdateAsync(s => s.SetProperty(t => t.RevokedAt, now), ct);
    }
}

public static class DeliveryValidation
{
    public static (string Name, VehicleType Vehicle, string Number) Profile(string? name, string? vehicleType,
        string? vehicleNumber)
    {
        var cleanName = (name ?? "").Trim();
        if (cleanName.Length is < 2 or > 80)
        {
            throw ApiException.Validation("name", "Enter a name of 2 to 80 characters.");
        }
        if (!EnumNames.TryParse<VehicleType>(vehicleType, out var vehicle))
        {
            throw ApiException.Validation("vehicleType", "Choose bicycle, motorbike, scooter, car or on foot.");
        }
        var number = (vehicleNumber ?? "").Trim().ToUpperInvariant();
        if (number.Length > 20)
        {
            throw ApiException.Validation("vehicleNumber", "The vehicle number can be at most 20 characters.");
        }
        if (vehicle is VehicleType.Motorbike or VehicleType.Scooter or VehicleType.Car && number.Length < 4)
        {
            throw ApiException.Validation("vehicleNumber", "Enter the vehicle's registration number.");
        }
        return (cleanName, vehicle, number);
    }
}
