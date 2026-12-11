namespace DineQR.Api.Contracts;

// Delivery wire shapes. Money is integer paise, times UTC ISO-8601, enums
// camelCase, coordinates WGS84 degrees, distances metres, durations seconds.

// ------------------------------------------------------------- ordering

/// Where a delivery order goes, sent with POST /orders for a delivery
/// session (or by staff placing a delivery order). The phone number is the
/// one the partner calls; it is not verified.
public sealed record DeliveryDetailsDto(
    string? Name,
    string? Phone,
    string? Address,
    string? Landmark,
    double? Latitude,
    double? Longitude);

/// What guests are told about delivery (with the public settings).
public sealed record PublicDeliveryDto(bool Enabled, int MaxDistance, double? PickupLatitude, double? PickupLongitude);

// --------------------------------------------------------- partner auth

public sealed record PartnerOtpRequest(string? Phone);

/// [ResendAfter]: seconds before another code may be asked for.
public sealed record PartnerOtpResponse(string Phone, DateTime ExpiresAt, int ResendAfter, int CodeLength);

public sealed record PartnerLoginRequest(string? Phone, string? Code);

/// `signedIn` with the tokens, or `registrationRequired` with a short-lived
/// [RegistrationToken] proving the phone number was verified.
public sealed record PartnerLoginResponse(
    string Status,
    PartnerAuthDto? Auth = null,
    string? RegistrationToken = null,
    string? Phone = null);

public sealed record PartnerRegisterRequest(
    string? RegistrationToken,
    string? Name,
    string? VehicleType,
    string? VehicleNumber);

public sealed record PartnerAuthDto(
    string AccessToken,
    DateTime AccessTokenExpiresAt,
    string? RefreshToken,
    DateTime SessionExpiresAt,
    PartnerDto Partner);

public sealed record PartnerRefreshRequest(string? RefreshToken);

public sealed record PartnerProfileRequest(string? Name, string? VehicleType, string? VehicleNumber, string? ProfileImage);

public sealed record AvailabilityChangeRequest(bool Online);

// --------------------------------------------------------------- partner

/// A partner. [Phone] is sent to the partner themself and to staff; customers
/// get it only through [CustomerPartnerDto] during their delivery.
public sealed record PartnerDto(
    string Id,
    string Name,
    string Phone,
    string ProfileImage,
    string VehicleType,
    string VehicleNumber,
    bool Online,
    bool Verified,
    bool Active,
    double? Rating,
    int RatingCount,
    DateTime CreatedAt);

/// A partner on the staff board: plus where they were last seen and what
/// they are doing.
public sealed record StaffPartnerDto(
    PartnerDto Partner,
    LocationDto? Location,
    string? ActiveOrderId,
    string? ActiveStatus,
    int DeliveredToday);

public sealed record CreatePartnerRequest(
    string? Name,
    string? Phone,
    string? VehicleType,
    string? VehicleNumber,
    bool Verified = true);

public sealed record UpdatePartnerRequest(
    string? Name,
    string? VehicleType,
    string? VehicleNumber,
    bool? Verified,
    bool? Active,
    string? ProfileImage);

// ------------------------------------------------------------ locations

/// A GPS reading from the partner app. [Mocked]: the device says it came
/// from a mock-location app (refused).
public sealed record LocationUpdateDto(
    double? Latitude,
    double? Longitude,
    double? Accuracy,
    double? Speed,
    double? Heading,
    DateTime? RecordedAt,
    bool? Mocked = null);

/// Several readings at once: what the partner app buffered while offline.
public sealed record LocationBatchDto(List<LocationUpdateDto>? Points);

/// What happened to a reading. [NextInterval]: seconds until the server
/// wants the next one (shorter while moving).
public sealed record LocationAckDto(int Accepted, int Rejected, string? Reason, int NextInterval, string? OrderId);

public sealed record LocationDto(
    double Latitude,
    double Longitude,
    double? Accuracy,
    double? Speed,
    double? Heading,
    DateTime RecordedAt,
    bool Stale);

public sealed record PointDto(double Latitude, double Longitude);

/// The road route still to travel. [Polyline] is Google's encoded polyline
/// format; [Source] `google` (Routes API) or `estimate` (straight line ×
/// road factor, no route drawn when [Polyline] is null).
public sealed record RouteDto(
    string? Polyline,
    int DistanceMeters,
    int EtaSeconds,
    string Source,
    DateTime ComputedAt,
    string Leg);

// ------------------------------------------------------------- tracking

public sealed record TimelineStepDto(string Key, string Label, DateTime? At, string State);

/// The partner as the customer sees them during the delivery.
public sealed record CustomerPartnerDto(
    string Name,
    string ProfileImage,
    string VehicleType,
    string VehicleNumber,
    double? Rating,
    int RatingCount,
    string? Phone);

public sealed record PlaceDto(string Name, double Latitude, double Longitude, string Address, string? Phone);

public sealed record DestinationDto(string Name, double Latitude, double Longitude, string Address, string Landmark);

/// Everything the customer's tracking screen shows. [PartnerLocation] and
/// [Route] are present only while the delivery is being tracked (from the
/// partner accepting to the handover). [HandoverCode] only for the customer
/// who placed the order, once a partner is on the way.
public sealed record TrackingDto(
    string OrderId,
    string Status,
    string StatusLabel,
    string OrderStatus,
    bool Tracking,
    List<TimelineStepDto> Timeline,
    CustomerPartnerDto? Partner,
    LocationDto? PartnerLocation,
    RouteDto? Route,
    PlaceDto Restaurant,
    DestinationDto Destination,
    string? HandoverCode,
    long AmountDue,
    string PaymentMethod,
    int? Rating,
    bool CanRate,
    string? CancelReason,
    DateTime? DeliveredAt,
    DateTime UpdatedAt);

public sealed record DeliveryRatingRequest(int Rating, string? Comment);

// ----------------------------------------------------- partner deliveries

/// A delivery as its partner sees it: an offer ([Status] `offered`, with
/// [ExpiresAt]) or one they accepted. Customer contact only after accepting.
public sealed record PartnerDeliveryDto(
    string OrderId,
    string AssignmentStatus,
    string Status,
    string OrderStatus,
    DateTime? ExpiresAt,
    PlaceDto Pickup,
    DestinationDto Drop,
    string? CustomerPhone,
    int DistanceMeters,
    int? PickupDistanceMeters,
    int EstimatedMinutes,
    long AmountDue,
    long OrderTotal,
    string PaymentMethod,
    int ItemCount,
    List<string> Items,
    string Instructions,
    long Earning,
    DateTime PlacedAt,
    DateTime? ReadyAt,
    DateTime? PickedUpAt,
    DateTime? DeliveredAt,
    RouteDto? Route);

public sealed record RejectOfferRequest(string? Reason);

/// [Code]: the customer's handover code. [Method] `cash` or `upi` and
/// [Amount] (paise) what was taken at the door, when anything was due.
public sealed record CompleteDeliveryRequest(string? Code, string? Method, long? Amount);

public sealed record PartnerSummaryDto(
    bool Online,
    bool Verified,
    int DeliveredToday,
    long EarnedToday,
    long CashToday,
    int DeliveredTotal,
    long EarnedTotal,
    int ActiveCount,
    int OfferCount);

// ---------------------------------------------------------------- staff

public sealed record DeliverySettingsDto(
    bool Enabled,
    double? PickupLatitude,
    double? PickupLongitude,
    int MaxDistance,
    bool AutoAssign,
    int AssignmentRadius,
    int OfferTimeout,
    long PartnerBasePay,
    long PartnerPerKm,
    DateTime? UpdatedAt = null,
    string? UpdatedBy = null,
    // Read only: whether the server can draw road routes (Google Routes API
    // key set) and send sign-in codes (SMS provider set).
    bool? RoutesConfigured = null,
    bool? SmsConfigured = null);

public sealed record AssignmentDto(
    string Id,
    string PartnerId,
    string PartnerName,
    string Status,
    bool Automatic,
    string AssignedBy,
    DateTime AssignedAt,
    DateTime ExpiresAt,
    DateTime? AcceptedAt,
    DateTime? PickedUpAt,
    DateTime? DeliveredAt,
    string Remarks);

public sealed record DeliveryHistoryDto(string Status, string Label, string By, DateTime At, string Remarks);

public sealed record DeliveryMessageDto(string Id, string Sender, string SenderName, string Kind, string Body, DateTime At);

public sealed record SendMessageRequest(string? Body);

/// A delivery on the staff board.
public sealed record StaffDeliveryDto(
    string OrderId,
    string Status,
    string StatusLabel,
    string OrderStatus,
    DateTime PlacedAt,
    long Total,
    long AmountDue,
    DestinationDto Destination,
    string CustomerPhone,
    int DistanceMeters,
    PartnerDto? Partner,
    LocationDto? PartnerLocation,
    RouteDto? Route,
    List<AssignmentDto> Assignments,
    List<DeliveryHistoryDto> History,
    int Issues,
    DateTime? DeliveredAt,
    long? Collected,
    string? CollectedMethod,
    bool NoPartner);

public sealed record AssignPartnerRequest(string? PartnerId);

/// On every delivery order (OrderDto.Delivery): where the delivery is.
public sealed record OrderDeliverySummaryDto(string Status, string Label, string Name, string Address, string? Partner);
