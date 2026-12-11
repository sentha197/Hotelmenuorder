using DineQR.Api.Data;
using DineQR.Api.Domain;

namespace DineQR.Api.Contracts;

public static class DeliveryMapping
{
    private static string N<TEnum>(TEnum value) where TEnum : struct, Enum => EnumNames.ToName(value);

    public static PartnerDto ToDto(this DeliveryPartner p) => new(
        p.Id.ToString(), p.Name, p.PhoneNumber, p.ProfileImage, N(p.VehicleType), p.VehicleNumber,
        p.IsAvailable, p.IsVerified, p.IsActive, p.Rating, p.RatingCount, p.CreatedAt);

    public static AssignmentDto ToDto(this OrderDeliveryAssignment a) => new(
        a.Id.ToString(), a.PartnerId.ToString(), a.Partner?.Name ?? "", N(a.Status), a.IsAutomatic,
        a.AssignedByName, a.AssignedAt, a.ExpiresAt, a.AcceptedAt, a.PickedUpAt, a.DeliveredAt, a.Remarks);

    public static DeliveryHistoryDto ToDto(this OrderDeliveryStatusChange h) =>
        new(N(h.Status), DeliveryRules.Label(h.Status), h.UpdatedBy, h.UpdatedAt, h.Remarks);

    public static DeliveryMessageDto ToDto(this DeliveryMessage m) =>
        new(m.Id.ToString(), m.Sender, m.SenderName, m.Kind, m.Body, m.CreatedAt);

    /// The short delivery summary on an order (lists and receipts).
    public static OrderDeliverySummaryDto ToSummary(this OrderDelivery d) => new(
        N(d.Status), DeliveryRules.Label(d.Status), d.CustomerName, d.Address, d.Partner?.Name);
}
