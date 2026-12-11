using System.Collections.Concurrent;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using DineQR.Api.Contracts;
using DineQR.Api.Domain;
using DineQR.Api.Infrastructure;
using DineQR.Api.Services;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Npgsql;

namespace DineQR.Api.Tests;

/// Runs the real API against a throwaway PostgreSQL database
/// (`dineqr_tests` by default), created fresh for each test run and dropped
/// afterwards. The `Testing` environment never loads the API's user secrets,
/// so tests cannot reach the real `dineqr` database.
///
/// Connection: `ConnectionStrings:Tests` from this project's user secrets or
/// the `ConnectionStrings__Tests` environment variable. The database name
/// must contain "test".
public sealed class ApiFactory : WebApplicationFactory<Program>, IAsyncLifetime
{
    public const string OwnerEmail = "owner@test.local";
    public const string OwnerPassword = "OwnerPass123";

    private readonly string _connection;

    /// Uploads go to a throwaway folder, never the API's own wwwroot.
    public string UploadRoot { get; } =
        Path.Combine(Path.GetTempPath(), $"dineqr-test-uploads-{Guid.NewGuid():N}");

    /// Small enough that the "too large" case costs nothing to test.
    public const int MaxUploadBytes = 512 * 1024;

    /// Pixels an upload may have in the tests (4 megapixels).
    public const int MaxUploadPixels = 4_000_000;

    public ApiFactory()
    {
        var config = new ConfigurationBuilder()
            .AddUserSecrets<ApiFactory>(optional: true)
            .AddEnvironmentVariables()
            .Build();
        _connection = config.GetConnectionString("Tests")
            ?? throw new InvalidOperationException(
                "Set ConnectionStrings:Tests (user secrets of DineQR.Api.Tests or ConnectionStrings__Tests).");
        var database = new NpgsqlConnectionStringBuilder(_connection).Database ?? "";
        if (!database.Contains("test", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException(
                $"Refusing to run tests against \"{database}\": the test database name must contain \"test\".");
        }
    }

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        // Program reads its configuration while the builder is created, so
        // the test settings go in as environment variables of this test
        // process (they also outrank appsettings.json).
        var settings = new Dictionary<string, string>
        {
            ["ConnectionStrings__DefaultConnection"] = _connection,
            ["Jwt__SigningKey"] = "test-signing-key-only-for-the-test-database-0123456789",
            ["Database__MigrateOnStartup"] = "true",
            ["Seed__InitialCatalog"] = "true",
            ["Seed__UtcOffsetMinutes"] = "330",
            ["Bootstrap__OwnerEmail"] = OwnerEmail,
            ["Bootstrap__OwnerPassword"] = OwnerPassword,
            ["Bootstrap__OwnerName"] = "Test Owner",
            ["RateLimits__LoginPerMinute"] = "10000",
            ["RateLimits__GuestPerMinute"] = "10000",
            ["RateLimits__OrdersPerMinute"] = "10000",
            ["ImageStorage__Path"] = UploadRoot,
            ["ImageStorage__MaxBytes"] = MaxUploadBytes.ToString(),
            // Low, so the "too many pixels" case needs only a few megapixels.
            ["ImageStorage__MaxSourcePixels"] = MaxUploadPixels.ToString(),
            // The delivery tests run the dispatcher themselves.
            ["Delivery__DispatchIntervalSeconds"] = "60",
        };
        foreach (var (key, value) in settings) Environment.SetEnvironmentVariable(key, value);
        builder.UseEnvironment("Testing");
        builder.ConfigureTestServices(services =>
        {
            // Lets a test say which public address a request comes from.
            services.AddTransient<IStartupFilter, TestClientAddressFilter>();
            // Sign-in codes are captured instead of sent by SMS.
            services.RemoveAll<DineQR.Api.Services.Delivery.ISmsSender>();
            services.AddSingleton<TestSms>();
            services.AddSingleton<DineQR.Api.Services.Delivery.ISmsSender>(sp => sp.GetRequiredService<TestSms>());
        });
    }

    /// The header a test uses to choose the caller's public address. Only
    /// this test host reads it; the real API never does.
    public const string ClientAddressHeader = "X-Test-Client-Address";

    /// A client whose requests come from [address] (a guest token or none).
    public HttpClient From(string address, string? token = null)
    {
        var client = token == null ? Anonymous() : WithToken(token);
        client.DefaultRequestHeaders.Add(ClientAddressHeader, address);
        return client;
    }

    private sealed class TestClientAddressFilter : IStartupFilter
    {
        public Action<IApplicationBuilder> Configure(Action<IApplicationBuilder> next) => app =>
        {
            app.Use((context, nextMiddleware) =>
            {
                if (context.Request.Headers.TryGetValue(ClientAddressHeader, out var value) &&
                    System.Net.IPAddress.TryParse(value.ToString(), out var address))
                {
                    context.Connection.RemoteIpAddress = address;
                }
                return nextMiddleware();
            });
            next(app);
        };
    }

    public async Task InitializeAsync()
    {
        await RecreateDatabaseAsync(drop: true, create: true);
        _ = Server; // starts the host: migrations, catalogue seed, first owner
    }

    async Task IAsyncLifetime.DisposeAsync()
    {
        await DisposeAsync();
        NpgsqlConnection.ClearAllPools();
        await RecreateDatabaseAsync(drop: true, create: false);
        try
        {
            if (Directory.Exists(UploadRoot)) Directory.Delete(UploadRoot, recursive: true);
        }
        catch (IOException)
        {
            // A leftover temp folder is harmless; never fail a test run over it.
        }
    }

    private async Task RecreateDatabaseAsync(bool drop, bool create)
    {
        var target = new NpgsqlConnectionStringBuilder(_connection);
        var admin = new NpgsqlConnectionStringBuilder(_connection) { Database = "postgres", Pooling = false };
        await using var connection = new NpgsqlConnection(admin.ConnectionString);
        await connection.OpenAsync();
        var name = target.Database!.Replace("\"", "");
        if (drop)
        {
            await using var dropCommand = new NpgsqlCommand($"DROP DATABASE IF EXISTS \"{name}\" WITH (FORCE)", connection);
            await dropCommand.ExecuteNonQueryAsync();
        }
        if (create)
        {
            await using var createCommand = new NpgsqlCommand($"CREATE DATABASE \"{name}\"", connection);
            await createCommand.ExecuteNonQueryAsync();
        }
    }

    // ------------------------------------------------------------ helpers

    public HttpClient Anonymous() => CreateClient();

    public HttpClient WithToken(string token)
    {
        var client = CreateClient();
        client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", token);
        return client;
    }

    public async Task<HttpClient> StaffAsync(string email, string password)
    {
        var response = await Anonymous().PostAsJsonAsync("/api/v1/auth/login", new { email, password });
        response.EnsureSuccessStatusCode();
        var auth = await response.Content.ReadFromJsonAsync<AuthResponse>(Json.Options);
        return WithToken(auth!.AccessToken);
    }

    public Task<HttpClient> OwnerAsync() => StaffAsync(OwnerEmail, OwnerPassword);

    /// Creates a staff account (as the owner) and signs it in.
    public async Task<HttpClient> NewStaffAsync(string role)
    {
        var owner = await OwnerAsync();
        var email = $"{role}-{Guid.NewGuid():N}@test.local";
        const string password = "StaffPass123";
        var created = await owner.PostAsJsonAsync("/api/v1/admin/staff",
            new { name = $"Test {role}", email, role, password });
        created.EnsureSuccessStatusCode();
        return await StaffAsync(email, password);
    }

    /// What [table]'s printed card holds: `DINEQR:TABLE:05:<key>`.
    public string Code(int table) =>
        $"DINEQR:TABLE:{table:00}:{Services.GetRequiredService<TableCodes>().KeyFor(table)}";

    /// A guest at [table]. Unless [acceptLegal] is false, the guest accepts
    /// the published Terms & Conditions and Privacy Policy the way the apps
    /// do (so it can order).
    public async Task<HttpClient> GuestAsync(int table = 5, bool acceptLegal = true)
    {
        var response = await Anonymous().PostAsJsonAsync("/api/v1/guest/sessions",
            new { qrPayload = Code(table) });
        response.EnsureSuccessStatusCode();
        var session = await response.Content.ReadFromJsonAsync<GuestSessionResponse>(Json.Options);
        var guest = WithToken(session!.GuestToken);
        if (acceptLegal) await AcceptLegalAsync(guest);
        return guest;
    }

    /// Accepts, through the API, every published document this guest still
    /// has to accept: reads the status, then accepts the versions it names.
    public static async Task AcceptLegalAsync(HttpClient guest)
    {
        var status = await (await guest.GetAsync("/api/v1/guest/legal")).ReadAsync<GuestLegalStatusDto>();
        if (status.CanOrder) return;
        var accepted = await (await guest.PostJsonAsync("/api/v1/guest/legal/acceptances", new
        {
            documents = status.Documents.Where(d => d.Required).Select(d => new { kind = d.Kind, version = d.Version }),
        })).ReadAsync<GuestLegalStatusDto>();
        Assert.True(accepted.CanOrder);
    }
}

[CollectionDefinition(Name)]
public sealed class ApiCollection : ICollectionFixture<ApiFactory>
{
    public const string Name = "api";
}

public static class HttpTestExtensions
{
    public static async Task<T> ReadAsync<T>(this HttpResponseMessage response)
    {
        var body = await response.Content.ReadAsStringAsync();
        Assert.True(response.IsSuccessStatusCode, $"{(int)response.StatusCode}: {body}");
        return JsonSerializer.Deserialize<T>(body, Json.Options)!;
    }

    /// The `code` of a problem response, e.g. `tableUnavailable`.
    public static async Task<string> ErrorCodeAsync(this HttpResponseMessage response)
    {
        var body = await response.Content.ReadAsStringAsync();
        using var json = JsonDocument.Parse(body);
        return json.RootElement.TryGetProperty("code", out var code) ? code.GetString()! : body;
    }

    public static Task<HttpResponseMessage> PostJsonAsync(this HttpClient client, string url, object body) =>
        client.PostAsJsonAsync(url, body, Json.Options);

    public static string Key() => Guid.NewGuid().ToString("N");
}

/// Keeps the last sign-in code sent to each number (tests read it there).
public sealed class TestSms : DineQR.Api.Services.Delivery.ISmsSender
{
    public ConcurrentDictionary<string, string> Codes { get; } = new();

    public bool CanSend => true;
    public bool CanSignIn => true;

    public Task SendOtpAsync(string phoneE164, string code, CancellationToken ct)
    {
        Codes[phoneE164] = code;
        return Task.CompletedTask;
    }
}
