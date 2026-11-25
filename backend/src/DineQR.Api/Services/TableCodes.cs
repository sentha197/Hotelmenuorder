using System.Security.Cryptography;
using System.Text;
using DineQR.Api.Infrastructure;

namespace DineQR.Api.Services;

/// Settings for the codes printed on table cards (`Tables` section).
public sealed class TableCodeOptions
{
    /// Secret the printed table codes are signed with. Empty = derived from
    /// `Jwt:SigningKey` (so changing that key also changes every printed
    /// code: set this separately to rotate the JWT key without reprinting).
    public string CodeSecret { get; set; } = "";

    /// A new table session needs the signed code printed on the table, not
    /// just the table number (which anyone can guess). Switch off only for a
    /// short changeover while old unsigned cards are being replaced.
    public bool RequireCode { get; set; } = true;
}

/// The proof printed on each table's card: a keyed hash of the table number
/// (`DINEQR:TABLE:05:<key>`, or `<site>/t/05?k=<key>`). Knowing a table number
/// is not enough to open that table's session from somewhere else; the guest
/// has to have scanned the card. Staff read the keys to print the cards.
public sealed class TableCodes
{
    /// 16 hex characters (64 bits): far beyond what the per-client rate
    /// limit on `/guest/sessions` lets anyone guess.
    public const int KeyLength = 16;

    private readonly byte[] _secret;

    public TableCodes(TableCodeOptions options, JwtOptions jwt)
    {
        RequireCode = options.RequireCode;
        _secret = options.CodeSecret.Trim().Length > 0
            ? Encoding.UTF8.GetBytes(options.CodeSecret.Trim())
            // A separate key derived from the signing key, never the signing
            // key itself.
            : HMACSHA256.HashData(Encoding.UTF8.GetBytes(jwt.SigningKey),
                Encoding.UTF8.GetBytes("dineqr-table-codes-v1"));
    }

    public bool RequireCode { get; }

    /// The key printed on [table]'s card (lowercase hex).
    public string KeyFor(int table) =>
        Convert.ToHexString(HMACSHA256.HashData(_secret, Encoding.UTF8.GetBytes($"table:{table}")))
            [..KeyLength].ToLowerInvariant();

    /// Whether [key] is [table]'s printed key (constant-time comparison).
    public bool IsValid(int table, string? key)
    {
        if (string.IsNullOrEmpty(key) || key.Length != KeyLength) return false;
        return CryptographicOperations.FixedTimeEquals(
            Encoding.ASCII.GetBytes(KeyFor(table)),
            Encoding.ASCII.GetBytes(key.ToLowerInvariant()));
    }
}
