BEGIN;

-- Довідники й окремі екземпляри пристроїв.
CREATE TABLE clients (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name text NOT NULL CHECK (btrim(full_name) <> ''),
    phone text NOT NULL CHECK (btrim(phone) <> '')
);

CREATE TABLE laptop_models (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    manufacturer text NOT NULL,
    model_code text NOT NULL,
    display_name text NOT NULL,
    UNIQUE (manufacturer, model_code)
);

CREATE TABLE devices (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    serial_number text NOT NULL UNIQUE CHECK (btrim(serial_number) <> ''),
    model_id bigint NOT NULL REFERENCES laptop_models
);

CREATE TABLE masters (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name text NOT NULL,
    email text NOT NULL UNIQUE
);

-- Клієнт фіксується на момент приймання конкретного замовлення.
CREATE TABLE repair_orders (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    device_id bigint NOT NULL REFERENCES devices,
    client_id bigint NOT NULL REFERENCES clients,
    master_id bigint REFERENCES masters,
    complaint text NOT NULL CHECK (btrim(complaint) <> ''),
    status text NOT NULL DEFAULT 'RECEIVED'
        CHECK (status IN ('RECEIVED', 'DIAGNOSIS', 'WAITING_PARTS', 'IN_REPAIR',
                          'READY', 'ISSUED', 'CANCELLED')),
    opened_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    closed_at timestamptz,
    CHECK ((status IN ('ISSUED', 'CANCELLED')) = (closed_at IS NOT NULL)),
    CHECK (closed_at >= opened_at)
);

CREATE TABLE diagnostics (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repair_id bigint NOT NULL REFERENCES repair_orders,
    master_id bigint NOT NULL REFERENCES masters,
    findings text NOT NULL CHECK (btrim(findings) <> ''),
    diagnosed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE services_catalog (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_code text NOT NULL UNIQUE,
    service_name text NOT NULL,
    list_price numeric(12, 2) NOT NULL CHECK (list_price >= 0),
    warranty_days integer NOT NULL CHECK (warranty_days >= 0)
);

CREATE TABLE repair_services (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repair_id bigint NOT NULL REFERENCES repair_orders,
    service_id bigint NOT NULL REFERENCES services_catalog,
    master_id bigint NOT NULL REFERENCES masters,
    performed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    unit_price numeric(12, 2) NOT NULL CHECK (unit_price >= 0),
    warranty_days integer NOT NULL CHECK (warranty_days >= 0)
);

CREATE TABLE parts_catalog (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sku text NOT NULL UNIQUE,
    part_name text NOT NULL,
    list_price numeric(12, 2) NOT NULL CHECK (list_price >= 0),
    warranty_days integer NOT NULL CHECK (warranty_days >= 0)
);

-- Один склад, один рядок залишку на артикул.
CREATE TABLE warehouse_stock (
    part_id bigint PRIMARY KEY REFERENCES parts_catalog,
    physical_qty integer NOT NULL DEFAULT 0,
    reserved_qty integer NOT NULL DEFAULT 0,
    CHECK (physical_qty >= 0 AND reserved_qty >= 0 AND reserved_qty <= physical_qty)
);

-- Потребу можна зафіксувати ще до появи деталі на складі.
CREATE TABLE repair_part_needs (
    repair_id bigint NOT NULL REFERENCES repair_orders,
    part_id bigint NOT NULL REFERENCES parts_catalog,
    needed_qty integer NOT NULL CHECK (needed_qty > 0),
    PRIMARY KEY (repair_id, part_id)
);

CREATE TABLE part_reservations (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repair_id bigint NOT NULL REFERENCES repair_orders,
    part_id bigint NOT NULL REFERENCES warehouse_stock,
    qty integer NOT NULL CHECK (qty > 0),
    state text NOT NULL DEFAULT 'ACTIVE'
        CHECK (state IN ('ACTIVE', 'INSTALLED', 'RELEASED', 'RETURNED')),
    reserved_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    closed_at timestamptz,
    CHECK ((state = 'ACTIVE') = (closed_at IS NULL)),
    CHECK (closed_at >= reserved_at)
);

-- Один виконаний резерв утворює одну позицію встановлення.
CREATE TABLE repair_parts (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    reservation_id bigint NOT NULL UNIQUE REFERENCES part_reservations,
    installed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    unit_price numeric(12, 2) NOT NULL CHECK (unit_price >= 0),
    warranty_until date,
    CHECK (warranty_until >= (installed_at AT TIME ZONE 'Europe/Kyiv')::date)
);

-- У гарантійному зверненні фіксується рівно одна вихідна позиція.
CREATE TABLE warranty_claims (
    repair_id bigint PRIMARY KEY REFERENCES repair_orders,
    repair_part_id bigint UNIQUE REFERENCES repair_parts,
    repair_service_id bigint UNIQUE REFERENCES repair_services,
    claimed_qty integer NOT NULL DEFAULT 1 CHECK (claimed_qty > 0),
    CHECK (num_nonnulls(repair_part_id, repair_service_id) = 1),
    CHECK (repair_service_id IS NULL OR claimed_qty = 1)
);

-- Окремо зберігається кількість приймання, решта рухів бере кількість із резерву.
CREATE TABLE stock_movements (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    movement_type text NOT NULL CHECK (movement_type IN ('RECEIPT', 'RESERVATION', 'WRITE_OFF', 'RETURN')),
    master_id bigint NOT NULL REFERENCES masters,
    moved_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    received_part_id bigint REFERENCES warehouse_stock,
    received_qty integer CHECK (received_qty > 0),
    reservation_id bigint REFERENCES part_reservations,
    UNIQUE (reservation_id, movement_type),
    CHECK (
        (movement_type = 'RECEIPT' AND received_part_id IS NOT NULL
            AND received_qty IS NOT NULL AND reservation_id IS NULL)
        OR
        (movement_type <> 'RECEIPT' AND received_part_id IS NULL
            AND received_qty IS NULL AND reservation_id IS NOT NULL)
    )
);

-- UNIQUE для serial_number вже створює індекс пошуку за серійним номером.
CREATE INDEX clients_phone_idx ON clients (phone);
CREATE INDEX devices_model_idx ON devices (model_id);
CREATE INDEX repair_orders_device_time_idx ON repair_orders (device_id, opened_at DESC);
CREATE INDEX repair_orders_status_time_idx ON repair_orders (status, opened_at DESC);
CREATE INDEX repair_orders_client_idx ON repair_orders (client_id);
CREATE INDEX repair_orders_master_idx ON repair_orders (master_id);
CREATE INDEX diagnostics_repair_idx ON diagnostics (repair_id, diagnosed_at);
CREATE INDEX diagnostics_master_idx ON diagnostics (master_id);
CREATE INDEX repair_services_repair_idx ON repair_services (repair_id, performed_at);
CREATE INDEX repair_services_service_idx ON repair_services (service_id);
CREATE INDEX repair_services_master_idx ON repair_services (master_id);
CREATE INDEX repair_part_needs_part_idx ON repair_part_needs (part_id);
CREATE INDEX part_reservations_repair_part_idx ON part_reservations (repair_id, part_id);
CREATE INDEX part_reservations_part_idx ON part_reservations (part_id);
CREATE INDEX stock_movements_received_part_idx ON stock_movements (received_part_id, moved_at);
CREATE INDEX stock_movements_master_idx ON stock_movements (master_id);

COMMIT;
