START TRANSACTION;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE delivery_messages (
        id bigint GENERATED ALWAYS AS IDENTITY,
        order_id character varying(20) NOT NULL,
        sender character varying(10) NOT NULL,
        sender_name character varying(150) NOT NULL,
        kind character varying(10) NOT NULL,
        body character varying(500) NOT NULL,
        created_at timestamp with time zone NOT NULL,
        CONSTRAINT pk_delivery_messages PRIMARY KEY (id),
        CONSTRAINT fk_delivery_messages_orders_order_id FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE delivery_otp_challenges (
        id bigint GENERATED ALWAYS AS IDENTITY,
        phone_number character varying(16) NOT NULL,
        code_hash character varying(64) NOT NULL,
        created_at timestamp with time zone NOT NULL,
        expires_at timestamp with time zone NOT NULL,
        attempts integer NOT NULL,
        consumed_at timestamp with time zone,
        CONSTRAINT pk_delivery_otp_challenges PRIMARY KEY (id)
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE delivery_partners (
        id bigint GENERATED ALWAYS AS IDENTITY,
        name character varying(80) NOT NULL,
        phone_number character varying(16) NOT NULL,
        profile_image character varying(500) NOT NULL,
        vehicle_type character varying(20) NOT NULL,
        vehicle_number character varying(20) NOT NULL,
        is_available boolean NOT NULL,
        is_verified boolean NOT NULL,
        is_active boolean NOT NULL,
        rating_total integer NOT NULL,
        rating_count integer NOT NULL,
        last_latitude double precision,
        last_longitude double precision,
        last_accuracy double precision,
        last_location_at timestamp with time zone,
        last_seen_at timestamp with time zone,
        created_at timestamp with time zone NOT NULL,
        updated_at timestamp with time zone NOT NULL,
        created_by_name character varying(150) NOT NULL,
        CONSTRAINT pk_delivery_partners PRIMARY KEY (id),
        CONSTRAINT ck_delivery_partners_phone CHECK (phone_number ~ '^\+[1-9][0-9]{7,14}$'),
        CONSTRAINT ck_delivery_partners_rating CHECK (rating_total >= 0 and rating_count >= 0)
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE delivery_settings (
        id integer NOT NULL,
        enabled boolean NOT NULL,
        pickup_latitude double precision,
        pickup_longitude double precision,
        max_distance_meters integer NOT NULL,
        auto_assign boolean NOT NULL,
        assignment_radius_meters integer NOT NULL,
        offer_timeout_seconds integer NOT NULL,
        partner_base_pay numeric(14,2) NOT NULL,
        partner_per_km numeric(14,2) NOT NULL,
        updated_at timestamp with time zone NOT NULL,
        updated_by_name character varying(150) NOT NULL,
        CONSTRAINT pk_delivery_settings PRIMARY KEY (id),
        CONSTRAINT ck_delivery_settings_ranges CHECK (max_distance_meters between 500 and 50000 and assignment_radius_meters between 500 and 50000 and offer_timeout_seconds between 20 and 600),
        CONSTRAINT ck_delivery_settings_singleton CHECK (id = 1),
        CONSTRAINT fk_delivery_settings_restaurant_settings_id FOREIGN KEY (id) REFERENCES restaurant_settings (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE delivery_partner_locations (
        id bigint GENERATED ALWAYS AS IDENTITY,
        partner_id bigint NOT NULL,
        order_id character varying(20),
        latitude double precision NOT NULL,
        longitude double precision NOT NULL,
        accuracy double precision NOT NULL,
        speed double precision,
        heading double precision,
        recorded_at timestamp with time zone NOT NULL,
        received_at timestamp with time zone NOT NULL,
        CONSTRAINT pk_delivery_partner_locations PRIMARY KEY (id),
        CONSTRAINT ck_partner_locations_point CHECK (latitude between -90 and 90 and longitude between -180 and 180 and accuracy >= 0),
        CONSTRAINT fk_delivery_partner_locations_delivery_partners_partner_id FOREIGN KEY (partner_id) REFERENCES delivery_partners (id) ON DELETE CASCADE,
        CONSTRAINT fk_delivery_partner_locations_orders_order_id FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE delivery_partner_sessions (
        id bigint GENERATED ALWAYS AS IDENTITY,
        partner_id bigint NOT NULL,
        session_id uuid NOT NULL,
        token_hash character varying(64) NOT NULL,
        created_at timestamp with time zone NOT NULL,
        expires_at timestamp with time zone NOT NULL,
        session_expires_at timestamp with time zone NOT NULL,
        revoked_at timestamp with time zone,
        CONSTRAINT pk_delivery_partner_sessions PRIMARY KEY (id),
        CONSTRAINT fk_delivery_partner_sessions_delivery_partners_partner_id FOREIGN KEY (partner_id) REFERENCES delivery_partners (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE delivery_tracking_sessions (
        id bigint GENERATED ALWAYS AS IDENTITY,
        order_id character varying(20) NOT NULL,
        partner_id bigint NOT NULL,
        started_at timestamp with time zone NOT NULL,
        ended_at timestamp with time zone,
        is_active boolean NOT NULL,
        last_location_at timestamp with time zone,
        end_reason character varying(40) NOT NULL,
        CONSTRAINT pk_delivery_tracking_sessions PRIMARY KEY (id),
        CONSTRAINT fk_delivery_tracking_sessions_delivery_partners_partner_id FOREIGN KEY (partner_id) REFERENCES delivery_partners (id) ON DELETE RESTRICT,
        CONSTRAINT fk_delivery_tracking_sessions_orders_order_id FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE order_deliveries (
        order_id character varying(20) NOT NULL,
        customer_name character varying(80) NOT NULL,
        customer_phone character varying(16) NOT NULL,
        address character varying(300) NOT NULL,
        landmark character varying(120) NOT NULL,
        latitude double precision NOT NULL,
        longitude double precision NOT NULL,
        pickup_latitude double precision NOT NULL,
        pickup_longitude double precision NOT NULL,
        distance_meters integer NOT NULL,
        status character varying(20) NOT NULL,
        partner_id bigint,
        handover_code character varying(6) NOT NULL,
        handover_attempts integer NOT NULL,
        partner_pay numeric(14,2),
        collected numeric(14,2),
        collected_method character varying(20),
        no_partner_since timestamp with time zone,
        partner_rating integer,
        partner_rating_comment character varying(300),
        created_at timestamp with time zone NOT NULL,
        updated_at timestamp with time zone NOT NULL,
        assigned_at timestamp with time zone,
        picked_up_at timestamp with time zone,
        delivered_at timestamp with time zone,
        cancelled_at timestamp with time zone,
        CONSTRAINT pk_order_deliveries PRIMARY KEY (order_id),
        CONSTRAINT ck_order_deliveries_point CHECK (latitude between -90 and 90 and longitude between -180 and 180),
        CONSTRAINT ck_order_deliveries_rating CHECK (partner_rating is null or partner_rating between 1 and 5),
        CONSTRAINT fk_order_deliveries_delivery_partners_partner_id FOREIGN KEY (partner_id) REFERENCES delivery_partners (id) ON DELETE SET NULL,
        CONSTRAINT fk_order_deliveries_orders_order_id FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE order_delivery_assignments (
        id bigint GENERATED ALWAYS AS IDENTITY,
        order_id character varying(20) NOT NULL,
        partner_id bigint NOT NULL,
        status character varying(20) NOT NULL,
        is_automatic boolean NOT NULL,
        assigned_by_name character varying(150) NOT NULL,
        assigned_at timestamp with time zone NOT NULL,
        expires_at timestamp with time zone NOT NULL,
        responded_at timestamp with time zone,
        accepted_at timestamp with time zone,
        arrived_at_restaurant_at timestamp with time zone,
        picked_up_at timestamp with time zone,
        arrived_at_customer_at timestamp with time zone,
        delivered_at timestamp with time zone,
        ended_at timestamp with time zone,
        remarks character varying(200) NOT NULL,
        CONSTRAINT pk_order_delivery_assignments PRIMARY KEY (id),
        CONSTRAINT fk_order_delivery_assignments_delivery_partners_partner_id FOREIGN KEY (partner_id) REFERENCES delivery_partners (id) ON DELETE RESTRICT,
        CONSTRAINT fk_order_delivery_assignments_order_deliveries_order_id FOREIGN KEY (order_id) REFERENCES order_deliveries (order_id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE TABLE order_delivery_status_history (
        id bigint GENERATED ALWAYS AS IDENTITY,
        order_id character varying(20) NOT NULL,
        status character varying(20) NOT NULL,
        updated_by character varying(150) NOT NULL,
        updated_at timestamp with time zone NOT NULL,
        remarks character varying(200) NOT NULL,
        CONSTRAINT pk_order_delivery_status_history PRIMARY KEY (id),
        CONSTRAINT fk_order_delivery_status_history_order_deliveries_order_id FOREIGN KEY (order_id) REFERENCES order_deliveries (order_id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_messages_order_id_created_at ON delivery_messages (order_id, created_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_otp_challenges_phone_number_created_at ON delivery_otp_challenges (phone_number, created_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_partner_locations_order_id_recorded_at ON delivery_partner_locations (order_id, recorded_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_partner_locations_partner_id_recorded_at ON delivery_partner_locations (partner_id, recorded_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_partner_locations_recorded_at ON delivery_partner_locations (recorded_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_partner_sessions_partner_id ON delivery_partner_sessions (partner_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_partner_sessions_session_id ON delivery_partner_sessions (session_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE UNIQUE INDEX ix_delivery_partner_sessions_token_hash ON delivery_partner_sessions (token_hash);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_partners_is_available_is_verified_is_active ON delivery_partners (is_available, is_verified, is_active);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE UNIQUE INDEX ix_delivery_partners_phone_number ON delivery_partners (phone_number);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_delivery_tracking_sessions_partner_id_is_active ON delivery_tracking_sessions (partner_id, is_active);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE UNIQUE INDEX ux_tracking_sessions_one_active_per_order ON delivery_tracking_sessions (order_id) WHERE is_active;
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_order_deliveries_open ON order_deliveries (status) WHERE status not in ('delivered', 'cancelled');
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_order_deliveries_partner_id_delivered_at ON order_deliveries (partner_id, delivered_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_order_delivery_assignments_partner_id_delivered_at ON order_delivery_assignments (partner_id, delivered_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_order_delivery_assignments_status_expires_at ON order_delivery_assignments (status, expires_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE UNIQUE INDEX ux_assignments_one_live_per_order ON order_delivery_assignments (order_id) WHERE status in ('offered', 'accepted');
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE UNIQUE INDEX ux_assignments_one_live_per_partner ON order_delivery_assignments (partner_id) WHERE status in ('offered', 'accepted');
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    CREATE INDEX ix_order_delivery_status_history_order_id_updated_at ON order_delivery_status_history (order_id, updated_at);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "migration_id" = '20261211101210_DeliveryTracking') THEN
    INSERT INTO "__EFMigrationsHistory" (migration_id, product_version)
    VALUES ('20261211101210_DeliveryTracking', '10.0.13');
    END IF;
END $EF$;
COMMIT;

