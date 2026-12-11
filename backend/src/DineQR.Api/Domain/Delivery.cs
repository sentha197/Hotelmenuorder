namespace DineQR.Api.Domain;

// Delivery: a third way to collect an order, after dine-in and takeaway. A
// delivery order is an ordinary [Order] (same menu, pricing, kitchen flow and
// bill) on table [OrderTables.Delivery], plus one [OrderDelivery] row with the
// address and the delivery's own progress. Delivery partners are not staff:
// they sign in with their phone number and a one-time code, and their tokens
// grant nothing outside the partner endpoints.

/// Where a delivery is, as the customer's timeline shows it. The kitchen's
/// progress (placed, confirmed, preparing, ready) stays on [Order.Status].
public enum DeliveryStatus
{
    /// No partner yet (none asked, or the last one declined or did not answer).
    Pending,

    /// A partner has been asked and has not answered yet.
    Offered,

    /// A partner accepted and is on the way to the restaurant.
    Assigned,
    ArrivedAtRestaurant,
    PickedUp,

    /// Picked up and moving away from the restaurant.
    OnTheWay,

    /// Close to the customer (see [DeliveryRules.ArrivingSoonMeters]).
    ArrivingSoon,
    ArrivedAtCustomer,
    Delivered,
    Cancelled,
}

/// One partner's part in one delivery. An order may go through several
/// (declined, timed out, reassigned); at most one is [Offered] or [Accepted]
/// at a time (a unique index makes sure of it).
public enum AssignmentStatus { Offered, Accepted, Rejected, Expired, Withdrawn, Completed, Cancelled }

public enum VehicleType { Bicycle, Motorbike, Scooter, Car, OnFoot }

/// A delivery partner (rider). Phone numbers are stored in E.164 form
/// (`+919876543210`) and identify the partner at sign-in.
public class DeliveryPartner
{
    public long Id { get; set; }
    public string Name { get; set; } = "";
    public string PhoneNumber { get; set; } = "";

    /// A photo URL, or empty (the apps then show initials).
    public string ProfileImage { get; set; } = "";
    public VehicleType VehicleType { get; set; } = VehicleType.Motorbike;
    public string VehicleNumber { get; set; } = "";

    /// Online: willing to take deliveries now.
    public bool IsAvailable { get; set; }

    /// Checked by the restaurant. Only verified partners can go online.
    public bool IsVerified { get; set; }

    /// Deactivated partners cannot sign in.
    public bool IsActive { get; set; } = true;
    public int RatingTotal { get; set; }
    public int RatingCount { get; set; }

    // The last accepted position, written at most every few seconds (the live
    // position is kept in memory, see TrackingState). Staff see it on the
    // delivery map; customers never see it outside their own delivery.
    public double? LastLatitude { get; set; }
    public double? LastLongitude { get; set; }
    public double? LastAccuracy { get; set; }
    public DateTime? LastLocationAt { get; set; }
    public DateTime? LastSeenAt { get; set; }
    public DateTime CreatedAt { get; set; }
    public DateTime UpdatedAt { get; set; }
    public string CreatedByName { get; set; } = "";

    public double? Rating => RatingCount == 0 ? null : Math.Round((double)RatingTotal / RatingCount, 1);
}

/// One rotation of a partner's sign-in session (like [RefreshToken] for
/// staff). Only a hash of the token is stored.
public class DeliveryPartnerSession
{
    public long Id { get; set; }
    public long PartnerId { get; set; }
    public DeliveryPartner Partner { get; set; } = null!;
    public Guid SessionId { get; set; }
    public string TokenHash { get; set; } = "";
    public DateTime CreatedAt { get; set; }
    public DateTime ExpiresAt { get; set; }
    public DateTime SessionExpiresAt { get; set; }
    public DateTime? RevokedAt { get; set; }
}

/// A one-time sign-in code sent by SMS. Only a keyed hash of the code is kept.
public class DeliveryOtpChallenge
{
    public long Id { get; set; }
    public string PhoneNumber { get; set; } = "";
    public string CodeHash { get; set; } = "";
    public DateTime CreatedAt { get; set; }
    public DateTime ExpiresAt { get; set; }
    public int Attempts { get; set; }
    public DateTime? ConsumedAt { get; set; }
}

/// The restaurant's delivery configuration (one row, like the settings).
public class DeliverySettings
{
    public int Id { get; set; } = RestaurantSettings.SingletonId;

    /// Whether the delivery link/QR starts sessions and delivery orders are taken.
    public bool Enabled { get; set; }

    /// Where partners collect orders. Null until the owner sets it; delivery
    /// cannot be switched on without it.
    public double? PickupLatitude { get; set; }
    public double? PickupLongitude { get; set; }

    /// Furthest delivery address from the pickup point (straight line).
    public int MaxDistanceMeters { get; set; } = 5000;

    /// Offer new orders to the nearest online partner automatically.
    public bool AutoAssign { get; set; }

    /// Partners further than this from the restaurant are not offered orders
    /// automatically.
    public int AssignmentRadiusMeters { get; set; } = 5000;

    /// How long a partner has to accept an offer.
    public int OfferTimeoutSeconds { get; set; } = 60;

    /// What a partner earns per delivery: a base amount plus an amount per
    /// kilometre of the restaurant-to-customer distance, frozen when the
    /// delivery completes. Paying it out is up to the restaurant.
    public long PartnerBasePayPaise { get; set; } = 3000;
    public long PartnerPerKmPaise { get; set; } = 800;
    public DateTime UpdatedAt { get; set; }
    public string UpdatedByName { get; set; } = "";
}

/// The delivery half of a delivery order.
public class OrderDelivery
{
    public string OrderId { get; set; } = "";
    public Order Order { get; set; } = null!;
    public string CustomerName { get; set; } = "";
    public string CustomerPhone { get; set; } = "";
    public string Address { get; set; } = "";
    public string Landmark { get; set; } = "";
    public double Latitude { get; set; }
    public double Longitude { get; set; }

    /// The pickup point when the order was placed.
    public double PickupLatitude { get; set; }
    public double PickupLongitude { get; set; }

    /// Straight-line distance from pickup to the customer, in metres.
    public int DistanceMeters { get; set; }
    public DeliveryStatus Status { get; set; }
    public long? PartnerId { get; set; }
    public DeliveryPartner? Partner { get; set; }

    /// The code the customer tells the partner at the door (4 digits). Shown
    /// only to the customer who placed the order.
    public string HandoverCode { get; set; } = "";
    public int HandoverAttempts { get; set; }

    /// What the partner earned (set at delivery).
    public long? PartnerPayPaise { get; set; }

    /// Money the partner took at the door, and how (`cash` or `upi`).
    public long? CollectedPaise { get; set; }
    public PaymentMethod? CollectedMethod { get; set; }

    /// Set when automatic assignment found nobody: it tries again after a pause.
    public DateTime? NoPartnerSince { get; set; }
    public int? PartnerRating { get; set; }
    public string? PartnerRatingComment { get; set; }
    public DateTime CreatedAt { get; set; }
    public DateTime UpdatedAt { get; set; }
    public DateTime? AssignedAt { get; set; }
    public DateTime? PickedUpAt { get; set; }
    public DateTime? DeliveredAt { get; set; }
    public DateTime? CancelledAt { get; set; }

    /// Optimistic concurrency (PostgreSQL xmin): two taps never both win.
    public uint Version { get; set; }

    public List<OrderDeliveryAssignment> Assignments { get; set; } = [];
    public List<OrderDeliveryStatusChange> History { get; set; } = [];
}

public class OrderDeliveryAssignment
{
    public long Id { get; set; }
    public string OrderId { get; set; } = "";
    public long PartnerId { get; set; }
    public DeliveryPartner Partner { get; set; } = null!;
    public AssignmentStatus Status { get; set; }

    /// Offered by automatic assignment (false: a staff member chose the partner).
    public bool IsAutomatic { get; set; }
    public string AssignedByName { get; set; } = "";
    public DateTime AssignedAt { get; set; }
    public DateTime ExpiresAt { get; set; }
    public DateTime? RespondedAt { get; set; }
    public DateTime? AcceptedAt { get; set; }
    public DateTime? ArrivedAtRestaurantAt { get; set; }
    public DateTime? PickedUpAt { get; set; }
    public DateTime? ArrivedAtCustomerAt { get; set; }
    public DateTime? DeliveredAt { get; set; }
    public DateTime? EndedAt { get; set; }
    public string Remarks { get; set; } = "";
}

public class OrderDeliveryStatusChange
{
    public long Id { get; set; }
    public string OrderId { get; set; } = "";
    public DeliveryStatus Status { get; set; }

    /// Who: a partner's or staff member's name, `Customer` or `System`.
    public string UpdatedBy { get; set; } = "";
    public DateTime UpdatedAt { get; set; }
    public string Remarks { get; set; } = "";
}

/// Live tracking of one delivery by one partner: from acceptance to delivery
/// (or cancellation or reassignment). Customers see the partner's position
/// only while their delivery has an active session.
public class DeliveryTrackingSession
{
    public long Id { get; set; }
    public string OrderId { get; set; } = "";
    public long PartnerId { get; set; }
    public DateTime StartedAt { get; set; }
    public DateTime? EndedAt { get; set; }
    public bool IsActive { get; set; }
    public DateTime? LastLocationAt { get; set; }
    public string EndReason { get; set; } = "";
}

/// A stored GPS point: written while the partner has an active delivery, at
/// most every few seconds or metres (TrackingService), and deleted after
/// the retention period.
public class DeliveryPartnerLocation
{
    public long Id { get; set; }
    public long PartnerId { get; set; }
    public string? OrderId { get; set; }
    public double Latitude { get; set; }
    public double Longitude { get; set; }
    public double Accuracy { get; set; }
    public double? Speed { get; set; }
    public double? Heading { get; set; }
    public DateTime RecordedAt { get; set; }
    public DateTime ReceivedAt { get; set; }
}

/// A chat message between the customer and the partner, or a delivery issue
/// the customer reported to the restaurant ([Kind] `issue`).
public class DeliveryMessage
{
    public long Id { get; set; }
    public string OrderId { get; set; } = "";

    /// `customer`, `partner` or `staff`.
    public string Sender { get; set; } = "";
    public string SenderName { get; set; } = "";

    /// `chat` or `issue`.
    public string Kind { get; set; } = "chat";
    public string Body { get; set; } = "";
    public DateTime CreatedAt { get; set; }
}

public static class DeliveryRules
{
    /// The customer sees "arriving soon" within this distance.
    public const int ArrivingSoonMeters = 500;

    /// A picked-up order is "on the way" once this far from the restaurant.
    public const int OnTheWayMeters = 150;

    /// Positions less precise than this are refused.
    public const double MaxAccuracyMeters = 150;

    /// Faster than this between two readings (about 200 km/h) is not a rider.
    public const double MaxSpeedMetersPerSecond = 55;

    /// No position for this long: the customer is told the signal was lost.
    public static readonly TimeSpan StaleAfter = TimeSpan.FromMinutes(2);

    /// Partners whose last position is older than this are not offered orders.
    public static readonly TimeSpan FreshForAssignment = TimeSpan.FromMinutes(3);

    public const int MaxHandoverAttempts = 5;

    /// Statuses in which the customer sees the partner on the map.
    public static bool IsTracked(DeliveryStatus status) =>
        status is DeliveryStatus.Assigned or DeliveryStatus.ArrivedAtRestaurant or DeliveryStatus.PickedUp
            or DeliveryStatus.OnTheWay or DeliveryStatus.ArrivingSoon or DeliveryStatus.ArrivedAtCustomer;

    public static bool IsPickedUp(DeliveryStatus status) =>
        status is DeliveryStatus.PickedUp or DeliveryStatus.OnTheWay or DeliveryStatus.ArrivingSoon
            or DeliveryStatus.ArrivedAtCustomer or DeliveryStatus.Delivered;

    /// Still looking for (or waiting on) a partner.
    public static bool NeedsPartner(DeliveryStatus status) =>
        status is DeliveryStatus.Pending or DeliveryStatus.Offered;

    public static bool IsFinished(DeliveryStatus status) =>
        status is DeliveryStatus.Delivered or DeliveryStatus.Cancelled;

    public static string Label(DeliveryStatus status) => status switch
    {
        DeliveryStatus.Pending => "Waiting for a delivery partner",
        DeliveryStatus.Offered => "Finding a delivery partner",
        DeliveryStatus.Assigned => "Delivery partner assigned",
        DeliveryStatus.ArrivedAtRestaurant => "Delivery partner arrived at restaurant",
        DeliveryStatus.PickedUp => "Picked up",
        DeliveryStatus.OnTheWay => "On the way",
        DeliveryStatus.ArrivingSoon => "Arriving soon",
        DeliveryStatus.ArrivedAtCustomer => "Delivery partner has arrived",
        DeliveryStatus.Delivered => "Delivered",
        DeliveryStatus.Cancelled => "Cancelled",
        _ => status.ToString(),
    };

    /// Average speed assumed when no road route is available (metres/second).
    public static double AssumedSpeed(VehicleType vehicle) => vehicle switch
    {
        VehicleType.OnFoot => 1.3,
        VehicleType.Bicycle => 3.5,
        VehicleType.Car => 5.5,
        _ => 5.0, // motorbike or scooter in city traffic, about 18 km/h
    };

    /// Roads are longer than the straight line between two points.
    public const double RoadFactor = 1.35;

    /// What a partner earns for a delivery of [distanceMeters].
    public static long PartnerPay(DeliverySettings settings, int distanceMeters) =>
        settings.PartnerBasePayPaise + (long)Math.Round(settings.PartnerPerKmPaise * distanceMeters / 1000.0);
}
