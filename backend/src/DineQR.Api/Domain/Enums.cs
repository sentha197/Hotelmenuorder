using DineQR.Api.Data;

namespace DineQR.Api.Domain;

// Names match the Flutter app's enums (serialised in camelCase), so both
// sides read the same values.

public enum OrderStatus { Placed, Accepted, Preparing, ReadyToServe, Served, Cancelled }

/// How an order is collected. Stored as [Order.TableNumber]: a takeaway
/// order is not tied to a table, so it carries [OrderTables.Takeaway].
public enum OrderType { DineIn, Takeaway, Delivery }

public static class OrderTables
{
    /// Table number of a takeaway order. Real tables start at 1, so zero is
    /// free to mean "no table" without a nullable column.
    public const int Takeaway = 0;

    /// Table number of a delivery order (see Delivery.cs): below every real
    /// table and takeaway, so it is never mistaken for either.
    public const int Delivery = -1;

    public static bool IsTakeaway(int table) => table == Takeaway;

    public static bool IsDelivery(int table) => table == Delivery;

    /// Whether [table] is a real table (not takeaway or delivery).
    public static bool IsTable(int table) => table > 0;

    public static OrderType TypeOf(int table) =>
        IsDelivery(table) ? OrderType.Delivery : IsTakeaway(table) ? OrderType.Takeaway : OrderType.DineIn;

    /// How the table is shown on tickets and bills.
    public static string Label(int table) =>
        IsDelivery(table) ? "Delivery" : IsTakeaway(table) ? "Takeaway" : $"Table {table:00}";
}

public enum OrderSource { Guest, Staff }

/// How a bill was paid. Staff record counter payments as [Cash], [Card] or
/// [Upi] (the counter's own scanner). [NetBanking] and [Wallet] appear only on
/// payments made before online payment was retired; they are kept so that
/// history still reads.
public enum PaymentMethod { Upi, Card, NetBanking, Wallet, Cash }

public static class CounterMethods
{
    /// What the billing counter takes.
    public static bool IsAllowed(PaymentMethod method) =>
        method is PaymentMethod.Cash or PaymentMethod.Card or PaymentMethod.Upi;
}

public enum PaymentStatus { Pending, Succeeded, Failed, Cancelled }

/// Retired: how a guest said they would pay at the counter, from when the app
/// also offered online payment. Every guest now pays at the counter, so
/// nothing sets it; the column is kept so older bills still load.
public enum CounterRequestKind { Cash, Counter }

/// Currencies a restaurant can bill in. All have two decimal places, so
/// amounts stay integer minor units ("paise") everywhere.
public static class Currencies
{
    public const string Default = "INR";

    private static readonly Dictionary<string, string> Symbols = new()
    {
        ["INR"] = "₹",
        ["USD"] = "$",
        ["EUR"] = "€",
        ["GBP"] = "£",
        ["AED"] = "AED ",
        ["SGD"] = "S$",
    };

    public static bool IsSupported(string code) => Symbols.ContainsKey(code);

    /// `₹1,250`, `₹472.50` or `$12.40`, for messages and the activity log.
    public static string Format(long minor, string currency)
    {
        var symbol = Symbols.GetValueOrDefault(currency, currency + " ");
        return minor % 100 == 0 ? $"{symbol}{minor / 100:N0}" : $"{symbol}{minor / 100m:N2}";
    }
}

public enum RefundStatus { Processed, Pending, Failed }

/// Retired with online payment: how UPI payments to the restaurant's own
/// account were confirmed. Kept only because the settings column still
/// exists; nothing reads it.
public enum UpiVerificationMode { Manual, Automatic }

/// What a stored image is for: a menu photo, or a special offer's or combo's
/// picture. [UpiQr] marks the restaurant's UPI QR picture from when guests
/// could pay online; such images are kept as history and no longer served
/// to guests.
public enum StoredImageKind { Dish, UpiQr, Offer }

public enum DiscountType { Percent, Flat }

/// A [Promotion]: a discount on chosen dishes, or dishes sold as a package.
public enum PromotionKind { Special, Combo }

/// A [GuestSession]: usable, or blocked because its last request came from
/// a network other than the restaurant's (until one passes the check again).
public enum GuestSessionStatus { Active, Blocked }

public enum LegalDocumentKind { Terms, Privacy }

/// A draft is being written; a published version is the one guests see and
/// accept; a retired one was published before (replaced or withdrawn).
public enum LegalDocumentStatus { Draft, Published, Retired }

public enum SpiceLevel { Mild, Medium, Spicy }

/// [Custom] is a role the owner names (e.g. "Officer"): it starts with no
/// permissions, and the owner grants what that person needs.
public enum StaffRole { Owner, Manager, Cashier, Kitchen, Waiter, Accountant, Custom }

/// Actions a staff member may take. The server checks these on every
/// privileged request; the apps only mirror them to shape their screens.
public enum Permission
{
    ViewDashboard,
    ViewFinancials,
    ViewOrders,
    CreateOrders,
    ManageKitchen,
    ServeOrders,
    CancelOrders,
    ViewMenu,
    ManageMenu,
    ManageCategories,
    ManageOffers,
    ViewTables,
    ManageTables,
    ViewBills,
    CollectPayments,
    IssueRefunds,
    ViewReports,
    ExportReports,
    ManageInventory,
    ManageStaff,
    ManageSettings,
    ViewAuditLog,
    ViewDeliveries,
    ManageDeliveries,
}

public static class OrderStatusRules
{
    public static readonly OrderStatus[] Flow =
    [
        OrderStatus.Placed,
        OrderStatus.Accepted,
        OrderStatus.Preparing,
        OrderStatus.ReadyToServe,
        OrderStatus.Served,
    ];

    public static OrderStatus? Next(this OrderStatus status)
    {
        var index = Array.IndexOf(Flow, status);
        return index < 0 || index == Flow.Length - 1 ? null : Flow[index + 1];
    }

    public static bool IsActive(this OrderStatus status) =>
        status is not (OrderStatus.Served or OrderStatus.Cancelled);

    /// Restaurant policy: an order can be cancelled until it is ready.
    public static bool CanCancel(this OrderStatus status) =>
        status is OrderStatus.Placed or OrderStatus.Accepted or OrderStatus.Preparing;

    public static bool CanTransitionTo(this OrderStatus status, OrderStatus target) =>
        target == status.Next() || (target == OrderStatus.Cancelled && status.CanCancel());

    /// The permission needed to move an order to [target].
    public static Permission PermissionFor(OrderStatus target) => target switch
    {
        OrderStatus.Served => Permission.ServeOrders,
        OrderStatus.Cancelled => Permission.CancelOrders,
        _ => Permission.ManageKitchen,
    };
}

/// The authoritative role matrix (docs/BACKEND_INTEGRATION.md).
public static class RolePermissions
{
    private static readonly Dictionary<StaffRole, HashSet<Permission>> Matrix = new()
    {
        [StaffRole.Owner] = [.. Enum.GetValues<Permission>()],
        [StaffRole.Manager] =
        [
            Permission.ViewDashboard, Permission.ViewOrders, Permission.CreateOrders,
            Permission.ManageKitchen, Permission.ServeOrders, Permission.CancelOrders,
            Permission.ViewMenu, Permission.ManageMenu, Permission.ManageCategories,
            Permission.ManageOffers, Permission.ViewTables, Permission.ManageTables, Permission.ViewBills,
            Permission.CollectPayments, Permission.ViewReports,
            Permission.ManageInventory, Permission.ViewAuditLog, Permission.ViewDeliveries, Permission.ManageDeliveries,
        ],
        [StaffRole.Cashier] =
        [
            Permission.ViewDashboard, Permission.ViewOrders, Permission.CreateOrders,
            Permission.ViewBills, Permission.CollectPayments, Permission.ViewTables,
            Permission.ViewDeliveries, Permission.ManageDeliveries,
        ],
        [StaffRole.Kitchen] =
        [
            Permission.ViewOrders, Permission.ManageKitchen, Permission.ViewMenu, Permission.ViewDeliveries,
        ],
        [StaffRole.Waiter] =
        [
            Permission.ViewOrders, Permission.CreateOrders, Permission.ServeOrders,
            Permission.ViewMenu, Permission.ViewTables, Permission.ViewBills,
        ],
        [StaffRole.Accountant] =
        [
            Permission.ViewDashboard, Permission.ViewFinancials, Permission.ViewOrders,
            Permission.ViewBills,
            Permission.IssueRefunds, Permission.ViewReports, Permission.ExportReports,
            Permission.ViewAuditLog,
        ],
        [StaffRole.Custom] = [],
    };

    public static IReadOnlySet<Permission> For(StaffRole role) => Matrix[role];

    public static bool Can(StaffRole role, Permission permission) =>
        Matrix[role].Contains(permission);

    /// What [user] may do: the owner's custom list when one was set,
    /// otherwise their role's permissions. Owners always have everything.
    public static IReadOnlySet<Permission> For(User user) =>
        user.Role != StaffRole.Owner && ParseCustom(user.CustomPermissions) is { } custom
            ? custom
            : Matrix[user.Role];

    public static bool Can(User user, Permission permission) =>
        For(user).Contains(permission);

    /// Names not (or no longer) in [Permission] are ignored.
    public static HashSet<Permission>? ParseCustom(string? stored)
    {
        if (stored == null) return null;
        var parsed = new HashSet<Permission>();
        foreach (var name in stored.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (EnumNames.TryParse<Permission>(name, out var permission)) parsed.Add(permission);
        }
        return parsed;
    }

    /// The stored form of [permissions], or null when they are exactly what
    /// [role] already allows (so nothing custom is recorded).
    public static string? SerializeCustom(StaffRole role, IEnumerable<Permission> permissions)
    {
        var set = permissions.ToHashSet();
        if (set.SetEquals(Matrix[role])) return null;
        return string.Join(',', Enum.GetValues<Permission>().Where(set.Contains).Select(p => EnumNames.ToName(p)));
    }
}
