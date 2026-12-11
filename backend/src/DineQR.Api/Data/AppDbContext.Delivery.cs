using DineQR.Api.Domain;
using Microsoft.EntityFrameworkCore;

namespace DineQR.Api.Data;

// Delivery tables (Domain/Delivery.cs). They hang off the existing orders and
// restaurant_settings tables; nothing about dine-in or takeaway changes.
public partial class AppDbContext
{
    private static void ConfigureDelivery(ModelBuilder b)
    {
        b.Entity<DeliveryPartner>(e =>
        {
            e.ToTable("delivery_partners", t =>
            {
                t.HasCheckConstraint("ck_delivery_partners_rating", "rating_total >= 0 and rating_count >= 0");
                t.HasCheckConstraint("ck_delivery_partners_phone", "phone_number ~ '^\\+[1-9][0-9]{7,14}$'");
            });
            e.Property(p => p.Id).UseIdentityAlwaysColumn();
            e.Property(p => p.Name).HasMaxLength(80);
            e.Property(p => p.PhoneNumber).HasMaxLength(16);
            e.Property(p => p.ProfileImage).HasMaxLength(500);
            e.Property(p => p.VehicleNumber).HasMaxLength(20);
            e.Property(p => p.CreatedByName).HasMaxLength(150);
            e.HasIndex(p => p.PhoneNumber).IsUnique();
            // Automatic assignment looks for online, verified partners.
            e.HasIndex(p => new { p.IsAvailable, p.IsVerified, p.IsActive });
            e.Ignore(p => p.Rating);
        });

        b.Entity<DeliveryPartnerSession>(e =>
        {
            e.ToTable("delivery_partner_sessions");
            e.Property(s => s.Id).UseIdentityAlwaysColumn();
            e.Property(s => s.TokenHash).HasMaxLength(64);
            e.HasIndex(s => s.TokenHash).IsUnique();
            e.HasIndex(s => s.SessionId);
            e.HasOne(s => s.Partner).WithMany().HasForeignKey(s => s.PartnerId).OnDelete(DeleteBehavior.Cascade);
        });

        b.Entity<DeliveryOtpChallenge>(e =>
        {
            e.ToTable("delivery_otp_challenges");
            e.Property(c => c.Id).UseIdentityAlwaysColumn();
            e.Property(c => c.PhoneNumber).HasMaxLength(16);
            e.Property(c => c.CodeHash).HasMaxLength(64);
            e.HasIndex(c => new { c.PhoneNumber, c.CreatedAt });
        });

        b.Entity<DeliverySettings>(e =>
        {
            e.ToTable("delivery_settings", t =>
            {
                t.HasCheckConstraint("ck_delivery_settings_singleton", "id = 1");
                t.HasCheckConstraint("ck_delivery_settings_ranges",
                    "max_distance_meters between 500 and 50000 and assignment_radius_meters between 500 and 50000 " +
                    "and offer_timeout_seconds between 20 and 600");
            });
            e.Property(s => s.Id).ValueGeneratedNever();
            e.Property(s => s.UpdatedByName).HasMaxLength(150);
            e.HasOne<RestaurantSettings>().WithOne().HasForeignKey<DeliverySettings>(s => s.Id)
                .OnDelete(DeleteBehavior.Cascade);
        });

        b.Entity<OrderDelivery>(e =>
        {
            e.ToTable("order_deliveries", t =>
            {
                t.HasCheckConstraint("ck_order_deliveries_rating", "partner_rating is null or partner_rating between 1 and 5");
                t.HasCheckConstraint("ck_order_deliveries_point",
                    "latitude between -90 and 90 and longitude between -180 and 180");
            });
            e.HasKey(d => d.OrderId);
            e.Property(d => d.OrderId).HasMaxLength(20);
            e.Property(d => d.CustomerName).HasMaxLength(80);
            e.Property(d => d.CustomerPhone).HasMaxLength(16);
            e.Property(d => d.Address).HasMaxLength(300);
            e.Property(d => d.Landmark).HasMaxLength(120);
            e.Property(d => d.HandoverCode).HasMaxLength(6);
            e.Property(d => d.PartnerRatingComment).HasMaxLength(300);
            e.Property(d => d.Version).IsRowVersion();
            e.HasOne(d => d.Order).WithOne(o => o.Delivery).HasForeignKey<OrderDelivery>(d => d.OrderId)
                .OnDelete(DeleteBehavior.Cascade);
            e.HasOne(d => d.Partner).WithMany().HasForeignKey(d => d.PartnerId).OnDelete(DeleteBehavior.SetNull);
            e.HasMany(d => d.Assignments).WithOne().HasForeignKey(a => a.OrderId).OnDelete(DeleteBehavior.Cascade);
            e.HasMany(d => d.History).WithOne().HasForeignKey(h => h.OrderId).OnDelete(DeleteBehavior.Cascade);
            // Open deliveries: the dispatcher and the staff board read these.
            e.HasIndex(d => d.Status).HasFilter("status not in ('delivered', 'cancelled')")
                .HasDatabaseName("ix_order_deliveries_open");
            e.HasIndex(d => new { d.PartnerId, d.DeliveredAt });
        });

        b.Entity<OrderDeliveryAssignment>(e =>
        {
            e.ToTable("order_delivery_assignments");
            e.Property(a => a.Id).UseIdentityAlwaysColumn();
            e.Property(a => a.OrderId).HasMaxLength(20);
            e.Property(a => a.AssignedByName).HasMaxLength(150);
            e.Property(a => a.Remarks).HasMaxLength(200);
            e.HasOne(a => a.Partner).WithMany().HasForeignKey(a => a.PartnerId).OnDelete(DeleteBehavior.Restrict);
            // One live assignment per order, and one per partner: the same order
            // can never go to two partners, nor a partner hold two at once.
            e.HasIndex(a => a.OrderId).IsUnique().HasDatabaseName("ux_assignments_one_live_per_order")
                .HasFilter("status in ('offered', 'accepted')");
            e.HasIndex(a => a.PartnerId).IsUnique().HasDatabaseName("ux_assignments_one_live_per_partner")
                .HasFilter("status in ('offered', 'accepted')");
            e.HasIndex(a => new { a.Status, a.ExpiresAt });
            e.HasIndex(a => new { a.PartnerId, a.DeliveredAt });
        });

        b.Entity<OrderDeliveryStatusChange>(e =>
        {
            e.ToTable("order_delivery_status_history");
            e.Property(h => h.Id).UseIdentityAlwaysColumn();
            e.Property(h => h.OrderId).HasMaxLength(20);
            e.Property(h => h.UpdatedBy).HasMaxLength(150);
            e.Property(h => h.Remarks).HasMaxLength(200);
            e.HasIndex(h => new { h.OrderId, h.UpdatedAt });
        });

        b.Entity<DeliveryTrackingSession>(e =>
        {
            e.ToTable("delivery_tracking_sessions");
            e.Property(s => s.Id).UseIdentityAlwaysColumn();
            e.Property(s => s.OrderId).HasMaxLength(20);
            e.Property(s => s.EndReason).HasMaxLength(40);
            e.HasOne<Order>().WithMany().HasForeignKey(s => s.OrderId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<DeliveryPartner>().WithMany().HasForeignKey(s => s.PartnerId).OnDelete(DeleteBehavior.Restrict);
            e.HasIndex(s => s.OrderId).IsUnique().HasDatabaseName("ux_tracking_sessions_one_active_per_order")
                .HasFilter("is_active");
            e.HasIndex(s => new { s.PartnerId, s.IsActive });
        });

        b.Entity<DeliveryPartnerLocation>(e =>
        {
            e.ToTable("delivery_partner_locations", t =>
                t.HasCheckConstraint("ck_partner_locations_point",
                    "latitude between -90 and 90 and longitude between -180 and 180 and accuracy >= 0"));
            e.Property(l => l.Id).UseIdentityAlwaysColumn();
            e.Property(l => l.OrderId).HasMaxLength(20);
            e.HasOne<DeliveryPartner>().WithMany().HasForeignKey(l => l.PartnerId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<Order>().WithMany().HasForeignKey(l => l.OrderId).OnDelete(DeleteBehavior.Cascade);
            e.HasIndex(l => new { l.OrderId, l.RecordedAt });
            e.HasIndex(l => new { l.PartnerId, l.RecordedAt });
            // The retention job deletes by age.
            e.HasIndex(l => l.RecordedAt);
        });

        b.Entity<DeliveryMessage>(e =>
        {
            e.ToTable("delivery_messages");
            e.Property(m => m.Id).UseIdentityAlwaysColumn();
            e.Property(m => m.OrderId).HasMaxLength(20);
            e.Property(m => m.Sender).HasMaxLength(10);
            e.Property(m => m.SenderName).HasMaxLength(150);
            e.Property(m => m.Kind).HasMaxLength(10);
            e.Property(m => m.Body).HasMaxLength(500);
            e.HasOne<Order>().WithMany().HasForeignKey(m => m.OrderId).OnDelete(DeleteBehavior.Cascade);
            e.HasIndex(m => new { m.OrderId, m.CreatedAt });
        });
    }
}
