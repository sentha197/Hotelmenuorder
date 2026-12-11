using System;
using Microsoft.EntityFrameworkCore.Migrations;
using Npgsql.EntityFrameworkCore.PostgreSQL.Metadata;

#nullable disable

namespace DineQR.Api.Data.Migrations
{
    /// <inheritdoc />
    public partial class DeliveryTracking : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.CreateTable(
                name: "delivery_messages",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    order_id = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    sender = table.Column<string>(type: "character varying(10)", maxLength: 10, nullable: false),
                    sender_name = table.Column<string>(type: "character varying(150)", maxLength: 150, nullable: false),
                    kind = table.Column<string>(type: "character varying(10)", maxLength: 10, nullable: false),
                    body = table.Column<string>(type: "character varying(500)", maxLength: 500, nullable: false),
                    created_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_delivery_messages", x => x.id);
                    table.ForeignKey(
                        name: "fk_delivery_messages_orders_order_id",
                        column: x => x.order_id,
                        principalTable: "orders",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "delivery_otp_challenges",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    phone_number = table.Column<string>(type: "character varying(16)", maxLength: 16, nullable: false),
                    code_hash = table.Column<string>(type: "character varying(64)", maxLength: 64, nullable: false),
                    created_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    expires_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    attempts = table.Column<int>(type: "integer", nullable: false),
                    consumed_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_delivery_otp_challenges", x => x.id);
                });

            migrationBuilder.CreateTable(
                name: "delivery_partners",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    name = table.Column<string>(type: "character varying(80)", maxLength: 80, nullable: false),
                    phone_number = table.Column<string>(type: "character varying(16)", maxLength: 16, nullable: false),
                    profile_image = table.Column<string>(type: "character varying(500)", maxLength: 500, nullable: false),
                    vehicle_type = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    vehicle_number = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    is_available = table.Column<bool>(type: "boolean", nullable: false),
                    is_verified = table.Column<bool>(type: "boolean", nullable: false),
                    is_active = table.Column<bool>(type: "boolean", nullable: false),
                    rating_total = table.Column<int>(type: "integer", nullable: false),
                    rating_count = table.Column<int>(type: "integer", nullable: false),
                    last_latitude = table.Column<double>(type: "double precision", nullable: true),
                    last_longitude = table.Column<double>(type: "double precision", nullable: true),
                    last_accuracy = table.Column<double>(type: "double precision", nullable: true),
                    last_location_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    last_seen_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    created_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    updated_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    created_by_name = table.Column<string>(type: "character varying(150)", maxLength: 150, nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_delivery_partners", x => x.id);
                    table.CheckConstraint("ck_delivery_partners_phone", "phone_number ~ '^\\+[1-9][0-9]{7,14}$'");
                    table.CheckConstraint("ck_delivery_partners_rating", "rating_total >= 0 and rating_count >= 0");
                });

            migrationBuilder.CreateTable(
                name: "delivery_settings",
                columns: table => new
                {
                    id = table.Column<int>(type: "integer", nullable: false),
                    enabled = table.Column<bool>(type: "boolean", nullable: false),
                    pickup_latitude = table.Column<double>(type: "double precision", nullable: true),
                    pickup_longitude = table.Column<double>(type: "double precision", nullable: true),
                    max_distance_meters = table.Column<int>(type: "integer", nullable: false),
                    auto_assign = table.Column<bool>(type: "boolean", nullable: false),
                    assignment_radius_meters = table.Column<int>(type: "integer", nullable: false),
                    offer_timeout_seconds = table.Column<int>(type: "integer", nullable: false),
                    partner_base_pay = table.Column<decimal>(type: "numeric(14,2)", nullable: false),
                    partner_per_km = table.Column<decimal>(type: "numeric(14,2)", nullable: false),
                    updated_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    updated_by_name = table.Column<string>(type: "character varying(150)", maxLength: 150, nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_delivery_settings", x => x.id);
                    table.CheckConstraint("ck_delivery_settings_ranges", "max_distance_meters between 500 and 50000 and assignment_radius_meters between 500 and 50000 and offer_timeout_seconds between 20 and 600");
                    table.CheckConstraint("ck_delivery_settings_singleton", "id = 1");
                    table.ForeignKey(
                        name: "fk_delivery_settings_restaurant_settings_id",
                        column: x => x.id,
                        principalTable: "restaurant_settings",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "delivery_partner_locations",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    partner_id = table.Column<long>(type: "bigint", nullable: false),
                    order_id = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: true),
                    latitude = table.Column<double>(type: "double precision", nullable: false),
                    longitude = table.Column<double>(type: "double precision", nullable: false),
                    accuracy = table.Column<double>(type: "double precision", nullable: false),
                    speed = table.Column<double>(type: "double precision", nullable: true),
                    heading = table.Column<double>(type: "double precision", nullable: true),
                    recorded_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    received_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_delivery_partner_locations", x => x.id);
                    table.CheckConstraint("ck_partner_locations_point", "latitude between -90 and 90 and longitude between -180 and 180 and accuracy >= 0");
                    table.ForeignKey(
                        name: "fk_delivery_partner_locations_delivery_partners_partner_id",
                        column: x => x.partner_id,
                        principalTable: "delivery_partners",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                    table.ForeignKey(
                        name: "fk_delivery_partner_locations_orders_order_id",
                        column: x => x.order_id,
                        principalTable: "orders",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "delivery_partner_sessions",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    partner_id = table.Column<long>(type: "bigint", nullable: false),
                    session_id = table.Column<Guid>(type: "uuid", nullable: false),
                    token_hash = table.Column<string>(type: "character varying(64)", maxLength: 64, nullable: false),
                    created_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    expires_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    session_expires_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    revoked_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_delivery_partner_sessions", x => x.id);
                    table.ForeignKey(
                        name: "fk_delivery_partner_sessions_delivery_partners_partner_id",
                        column: x => x.partner_id,
                        principalTable: "delivery_partners",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "delivery_tracking_sessions",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    order_id = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    partner_id = table.Column<long>(type: "bigint", nullable: false),
                    started_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    ended_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    is_active = table.Column<bool>(type: "boolean", nullable: false),
                    last_location_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    end_reason = table.Column<string>(type: "character varying(40)", maxLength: 40, nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_delivery_tracking_sessions", x => x.id);
                    table.ForeignKey(
                        name: "fk_delivery_tracking_sessions_delivery_partners_partner_id",
                        column: x => x.partner_id,
                        principalTable: "delivery_partners",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Restrict);
                    table.ForeignKey(
                        name: "fk_delivery_tracking_sessions_orders_order_id",
                        column: x => x.order_id,
                        principalTable: "orders",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "order_deliveries",
                columns: table => new
                {
                    order_id = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    customer_name = table.Column<string>(type: "character varying(80)", maxLength: 80, nullable: false),
                    customer_phone = table.Column<string>(type: "character varying(16)", maxLength: 16, nullable: false),
                    address = table.Column<string>(type: "character varying(300)", maxLength: 300, nullable: false),
                    landmark = table.Column<string>(type: "character varying(120)", maxLength: 120, nullable: false),
                    latitude = table.Column<double>(type: "double precision", nullable: false),
                    longitude = table.Column<double>(type: "double precision", nullable: false),
                    pickup_latitude = table.Column<double>(type: "double precision", nullable: false),
                    pickup_longitude = table.Column<double>(type: "double precision", nullable: false),
                    distance_meters = table.Column<int>(type: "integer", nullable: false),
                    status = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    partner_id = table.Column<long>(type: "bigint", nullable: true),
                    handover_code = table.Column<string>(type: "character varying(6)", maxLength: 6, nullable: false),
                    handover_attempts = table.Column<int>(type: "integer", nullable: false),
                    partner_pay = table.Column<decimal>(type: "numeric(14,2)", nullable: true),
                    collected = table.Column<decimal>(type: "numeric(14,2)", nullable: true),
                    collected_method = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: true),
                    no_partner_since = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    partner_rating = table.Column<int>(type: "integer", nullable: true),
                    partner_rating_comment = table.Column<string>(type: "character varying(300)", maxLength: 300, nullable: true),
                    created_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    updated_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    assigned_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    picked_up_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    delivered_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    cancelled_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    xmin = table.Column<uint>(type: "xid", rowVersion: true, nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_order_deliveries", x => x.order_id);
                    table.CheckConstraint("ck_order_deliveries_point", "latitude between -90 and 90 and longitude between -180 and 180");
                    table.CheckConstraint("ck_order_deliveries_rating", "partner_rating is null or partner_rating between 1 and 5");
                    table.ForeignKey(
                        name: "fk_order_deliveries_delivery_partners_partner_id",
                        column: x => x.partner_id,
                        principalTable: "delivery_partners",
                        principalColumn: "id",
                        onDelete: ReferentialAction.SetNull);
                    table.ForeignKey(
                        name: "fk_order_deliveries_orders_order_id",
                        column: x => x.order_id,
                        principalTable: "orders",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "order_delivery_assignments",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    order_id = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    partner_id = table.Column<long>(type: "bigint", nullable: false),
                    status = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    is_automatic = table.Column<bool>(type: "boolean", nullable: false),
                    assigned_by_name = table.Column<string>(type: "character varying(150)", maxLength: 150, nullable: false),
                    assigned_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    expires_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    responded_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    accepted_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    arrived_at_restaurant_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    picked_up_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    arrived_at_customer_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    delivered_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    ended_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: true),
                    remarks = table.Column<string>(type: "character varying(200)", maxLength: 200, nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_order_delivery_assignments", x => x.id);
                    table.ForeignKey(
                        name: "fk_order_delivery_assignments_delivery_partners_partner_id",
                        column: x => x.partner_id,
                        principalTable: "delivery_partners",
                        principalColumn: "id",
                        onDelete: ReferentialAction.Restrict);
                    table.ForeignKey(
                        name: "fk_order_delivery_assignments_order_deliveries_order_id",
                        column: x => x.order_id,
                        principalTable: "order_deliveries",
                        principalColumn: "order_id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "order_delivery_status_history",
                columns: table => new
                {
                    id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("Npgsql:ValueGenerationStrategy", NpgsqlValueGenerationStrategy.IdentityAlwaysColumn),
                    order_id = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    status = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    updated_by = table.Column<string>(type: "character varying(150)", maxLength: 150, nullable: false),
                    updated_at = table.Column<DateTime>(type: "timestamp with time zone", nullable: false),
                    remarks = table.Column<string>(type: "character varying(200)", maxLength: 200, nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("pk_order_delivery_status_history", x => x.id);
                    table.ForeignKey(
                        name: "fk_order_delivery_status_history_order_deliveries_order_id",
                        column: x => x.order_id,
                        principalTable: "order_deliveries",
                        principalColumn: "order_id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateIndex(
                name: "ix_delivery_messages_order_id_created_at",
                table: "delivery_messages",
                columns: new[] { "order_id", "created_at" });

            migrationBuilder.CreateIndex(
                name: "ix_delivery_otp_challenges_phone_number_created_at",
                table: "delivery_otp_challenges",
                columns: new[] { "phone_number", "created_at" });

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partner_locations_order_id_recorded_at",
                table: "delivery_partner_locations",
                columns: new[] { "order_id", "recorded_at" });

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partner_locations_partner_id_recorded_at",
                table: "delivery_partner_locations",
                columns: new[] { "partner_id", "recorded_at" });

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partner_locations_recorded_at",
                table: "delivery_partner_locations",
                column: "recorded_at");

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partner_sessions_partner_id",
                table: "delivery_partner_sessions",
                column: "partner_id");

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partner_sessions_session_id",
                table: "delivery_partner_sessions",
                column: "session_id");

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partner_sessions_token_hash",
                table: "delivery_partner_sessions",
                column: "token_hash",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partners_is_available_is_verified_is_active",
                table: "delivery_partners",
                columns: new[] { "is_available", "is_verified", "is_active" });

            migrationBuilder.CreateIndex(
                name: "ix_delivery_partners_phone_number",
                table: "delivery_partners",
                column: "phone_number",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "ix_delivery_tracking_sessions_partner_id_is_active",
                table: "delivery_tracking_sessions",
                columns: new[] { "partner_id", "is_active" });

            migrationBuilder.CreateIndex(
                name: "ux_tracking_sessions_one_active_per_order",
                table: "delivery_tracking_sessions",
                column: "order_id",
                unique: true,
                filter: "is_active");

            migrationBuilder.CreateIndex(
                name: "ix_order_deliveries_open",
                table: "order_deliveries",
                column: "status",
                filter: "status not in ('delivered', 'cancelled')");

            migrationBuilder.CreateIndex(
                name: "ix_order_deliveries_partner_id_delivered_at",
                table: "order_deliveries",
                columns: new[] { "partner_id", "delivered_at" });

            migrationBuilder.CreateIndex(
                name: "ix_order_delivery_assignments_partner_id_delivered_at",
                table: "order_delivery_assignments",
                columns: new[] { "partner_id", "delivered_at" });

            migrationBuilder.CreateIndex(
                name: "ix_order_delivery_assignments_status_expires_at",
                table: "order_delivery_assignments",
                columns: new[] { "status", "expires_at" });

            migrationBuilder.CreateIndex(
                name: "ux_assignments_one_live_per_order",
                table: "order_delivery_assignments",
                column: "order_id",
                unique: true,
                filter: "status in ('offered', 'accepted')");

            migrationBuilder.CreateIndex(
                name: "ux_assignments_one_live_per_partner",
                table: "order_delivery_assignments",
                column: "partner_id",
                unique: true,
                filter: "status in ('offered', 'accepted')");

            migrationBuilder.CreateIndex(
                name: "ix_order_delivery_status_history_order_id_updated_at",
                table: "order_delivery_status_history",
                columns: new[] { "order_id", "updated_at" });
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropTable(
                name: "delivery_messages");

            migrationBuilder.DropTable(
                name: "delivery_otp_challenges");

            migrationBuilder.DropTable(
                name: "delivery_partner_locations");

            migrationBuilder.DropTable(
                name: "delivery_partner_sessions");

            migrationBuilder.DropTable(
                name: "delivery_settings");

            migrationBuilder.DropTable(
                name: "delivery_tracking_sessions");

            migrationBuilder.DropTable(
                name: "order_delivery_assignments");

            migrationBuilder.DropTable(
                name: "order_delivery_status_history");

            migrationBuilder.DropTable(
                name: "order_deliveries");

            migrationBuilder.DropTable(
                name: "delivery_partners");
        }
    }
}
