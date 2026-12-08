BEGIN;

CREATE TABLE stock_batches (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    part_id bigint NOT NULL REFERENCES warehouse_stock,
    supplier text NOT NULL CHECK (btrim(supplier) <> ''),
    invoice_number text NOT NULL CHECK (btrim(invoice_number) <> ''),
    received_at timestamptz NOT NULL,
    initial_qty integer NOT NULL CHECK (initial_qty > 0),
    remaining_qty integer NOT NULL CHECK (remaining_qty BETWEEN 0 AND initial_qty),
    purchase_cost numeric(12, 2) CHECK (purchase_cost >= 0 AND purchase_cost < 'Infinity'::numeric),
    receipt_movement_id bigint UNIQUE REFERENCES stock_movements
);

CREATE INDEX stock_batches_part_idx ON stock_batches (part_id);
CREATE INDEX stock_batches_fifo_idx ON stock_batches (part_id, received_at, id) WHERE remaining_qty > 0;

ALTER TABLE repair_parts ADD COLUMN actual_parts_cost numeric(22, 2)
    CHECK (actual_parts_cost >= 0 AND actual_parts_cost < 'Infinity'::numeric);

CREATE TABLE repair_part_batch_allocations (
    repair_part_id bigint REFERENCES repair_parts,
    batch_id bigint REFERENCES stock_batches,
    qty integer NOT NULL CHECK (qty > 0),
    PRIMARY KEY (repair_part_id, batch_id)
);

CREATE INDEX repair_part_batch_allocations_batch_idx ON repair_part_batch_allocations (batch_id, repair_part_id);

-- До цієї міграції закупівельна ціна і постачальник не фіксувалися.
-- Початкову FIFO-партію створюємо лише для фактичного залишку.
INSERT INTO stock_batches (part_id, supplier, invoice_number, received_at, initial_qty, remaining_qty)
SELECT part_id, 'Історичний залишок', 'OPENING-' || part_id, '0001-01-01 00:00:00+00', physical_qty, physical_qty
FROM warehouse_stock WHERE physical_qty > 0;

CREATE PROCEDURE record_stock_receipt(
    p_part_id bigint, p_qty integer, p_master_id bigint, p_supplier text,
    p_invoice_number text, p_received_at timestamptz, p_purchase_cost numeric
)
LANGUAGE plpgsql AS $$
DECLARE
    v_movement_id bigint;
BEGIN
    IF p_qty IS NULL OR p_qty <= 0 THEN
        RAISE EXCEPTION 'Кількість надходження має бути додатною';
    END IF;

    -- Усі операції з партіями одного артикула проходять під блокуванням цього рядка.
    INSERT INTO warehouse_stock (part_id, physical_qty)
    VALUES (p_part_id, p_qty)
    ON CONFLICT (part_id) DO UPDATE
    SET physical_qty = warehouse_stock.physical_qty + EXCLUDED.physical_qty;

    INSERT INTO stock_movements (movement_type, master_id, received_part_id, received_qty, moved_at)
    VALUES ('RECEIPT', p_master_id, p_part_id, p_qty, p_received_at)
    RETURNING id INTO v_movement_id;

    INSERT INTO stock_batches (
        part_id, supplier, invoice_number, received_at, initial_qty, remaining_qty, purchase_cost, receipt_movement_id
    ) VALUES (
        p_part_id, COALESCE(p_supplier, 'Історичний облік'),
        COALESCE(p_invoice_number, 'LEGACY-' || v_movement_id),
        p_received_at, p_qty, p_qty, p_purchase_cost, v_movement_id
    );
END;
$$;

CREATE OR REPLACE PROCEDURE sp_receive_stock(p_part_id bigint, p_qty integer, p_master_id bigint)
LANGUAGE plpgsql AS $$
BEGIN
    CALL record_stock_receipt(p_part_id, p_qty, p_master_id, NULL, NULL, clock_timestamp(), NULL);
END;
$$;

CREATE PROCEDURE sp_receive_stock(
    p_part_id bigint, p_qty integer, p_master_id bigint, p_supplier text,
    p_invoice_number text, p_received_at timestamptz, p_purchase_cost numeric
)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_purchase_cost IS NULL OR p_supplier IS NULL OR p_invoice_number IS NULL
       OR p_received_at IS NULL OR NOT isfinite(p_received_at)
       OR p_received_at <= '0001-01-01 00:00:00+00'::timestamptz THEN
        RAISE EXCEPTION USING ERRCODE = '22023',
            MESSAGE = 'Для партії вкажіть постачальника, накладну, дату та закупівельну ціну';
    END IF;
    CALL record_stock_receipt(
        p_part_id, p_qty, p_master_id, p_supplier, p_invoice_number, p_received_at, p_purchase_cost
    );
END;
$$;

CREATE OR REPLACE PROCEDURE sp_reserve_part(
    p_repair_id bigint, p_part_id bigint, p_qty integer, p_master_id bigint
)
LANGUAGE plpgsql AS $$
DECLARE
    v_warehouse warehouse_stock%ROWTYPE;
    v_available integer;
    v_reservation_id bigint;
BEGIN
    IF p_qty IS NULL OR p_qty <= 0 THEN
        RAISE EXCEPTION 'Кількість резерву має бути додатною';
    END IF;

    PERFORM lock_open_repair(p_repair_id);
    SELECT * INTO v_warehouse FROM warehouse_stock WHERE part_id = p_part_id FOR UPDATE;
    v_available := COALESCE(v_warehouse.physical_qty - v_warehouse.reserved_qty, 0);
    IF v_available < p_qty THEN
        RAISE EXCEPTION USING ERRCODE = 'P1001',
            MESSAGE = format(
                'Недостатньо доступного залишку запчастини %s: потрібно %s, доступно %s',
                p_part_id, p_qty, v_available
            );
    END IF;

    IF v_warehouse.physical_qty <> (
        SELECT COALESCE(SUM(remaining_qty), 0)
        FROM stock_batches WHERE part_id = p_part_id AND remaining_qty > 0
    ) THEN
        RAISE EXCEPTION 'Залишок складу і партій запчастини % не збігається', p_part_id;
    END IF;

    INSERT INTO part_reservations (repair_id, part_id, qty)
    VALUES (p_repair_id, p_part_id, p_qty) RETURNING id INTO v_reservation_id;
    UPDATE warehouse_stock SET reserved_qty = reserved_qty + p_qty WHERE part_id = p_part_id;
    INSERT INTO stock_movements (movement_type, master_id, reservation_id)
    VALUES ('RESERVATION', p_master_id, v_reservation_id);
END;
$$;

CREATE OR REPLACE PROCEDURE sp_install_reserved_part(p_reservation_id bigint, p_master_id bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_reservation part_reservations := lock_repair_reservation(p_reservation_id);
    v_part parts_catalog%ROWTYPE;
    v_price numeric(12, 2);
    v_covered_qty integer;
    v_free_qty bigint;
    v_installed_at timestamptz;
    v_batch stock_batches%ROWTYPE;
    v_needed integer := v_reservation.qty;
    v_taken integer;
    v_cost numeric(22, 2) := 0;
    v_batch_ids bigint[] := ARRAY[]::bigint[];
    v_batch_quantities integer[] := ARRAY[]::integer[];
    v_repair_part_id bigint;
BEGIN
    IF v_reservation.state <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Резерв % не активний', p_reservation_id;
    END IF;

    SELECT * INTO STRICT v_part FROM parts_catalog WHERE id = v_reservation.part_id;
    v_price := v_part.list_price;

    SELECT w.claimed_qty INTO v_covered_qty
    FROM warranty_claims w
    JOIN repair_parts p ON p.id = w.repair_part_id
    JOIN part_reservations original ON original.id = p.reservation_id
    WHERE w.repair_id = v_reservation.repair_id AND original.part_id = v_reservation.part_id;

    IF FOUND THEN
        SELECT COALESCE(SUM(r.qty), 0) INTO v_free_qty
        FROM part_reservations r
        JOIN repair_parts p ON p.reservation_id = r.id
        WHERE r.repair_id = v_reservation.repair_id AND r.part_id = v_reservation.part_id
          AND r.state = 'INSTALLED' AND p.unit_price = 0;
        IF v_free_qty < v_covered_qty THEN
            IF v_free_qty + v_reservation.qty > v_covered_qty THEN
                RAISE EXCEPTION 'Для гарантійної та платної кількості оформіть окремі резерви';
            END IF;
            v_price := 0;
        END IF;
    END IF;

    -- Резерв прив'язаний до артикула. FIFO-партії фіксуються при встановленні.
    UPDATE warehouse_stock
    SET physical_qty = physical_qty - v_reservation.qty, reserved_qty = reserved_qty - v_reservation.qty
    WHERE part_id = v_reservation.part_id;

    FOR v_batch IN
        SELECT * FROM stock_batches WHERE part_id = v_reservation.part_id AND remaining_qty > 0
        ORDER BY received_at, id FOR UPDATE
    LOOP
        v_taken := LEAST(v_needed, v_batch.remaining_qty);
        UPDATE stock_batches SET remaining_qty = remaining_qty - v_taken WHERE id = v_batch.id;
        v_batch_ids := array_append(v_batch_ids, v_batch.id);
        v_batch_quantities := array_append(v_batch_quantities, v_taken);
        v_cost := v_cost + v_taken * v_batch.purchase_cost;
        v_needed := v_needed - v_taken;
        EXIT WHEN v_needed = 0;
    END LOOP;

    IF v_needed > 0 THEN
        RAISE EXCEPTION 'У партіях запчастини % бракує % одиниць для списання', v_reservation.part_id, v_needed;
    END IF;

    v_installed_at := clock_timestamp();
    UPDATE part_reservations SET state = 'INSTALLED', closed_at = v_installed_at WHERE id = p_reservation_id;

    INSERT INTO repair_parts (reservation_id, installed_at, unit_price, warranty_until, actual_parts_cost)
    VALUES (p_reservation_id, v_installed_at, v_price,
        CASE WHEN v_part.warranty_days > 0
             THEN (v_installed_at AT TIME ZONE 'Europe/Kyiv')::date + v_part.warranty_days END, v_cost)
    RETURNING id INTO v_repair_part_id;

    INSERT INTO repair_part_batch_allocations (repair_part_id, batch_id, qty)
    SELECT v_repair_part_id, batch_id, qty FROM unnest(v_batch_ids, v_batch_quantities) a(batch_id, qty);

    INSERT INTO stock_movements (movement_type, master_id, reservation_id)
    VALUES ('WRITE_OFF', p_master_id, p_reservation_id);
END;
$$;

ALTER PROCEDURE sp_return_part(bigint, bigint) RENAME TO return_part_before_fifo;

CREATE PROCEDURE sp_return_part(p_reservation_id bigint, p_master_id bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_reservation part_reservations := lock_repair_reservation(p_reservation_id);
BEGIN
    CALL return_part_before_fifo(p_reservation_id, p_master_id);
    IF v_reservation.state = 'INSTALLED' THEN
        UPDATE stock_batches b SET remaining_qty = b.remaining_qty + a.qty
        FROM repair_part_batch_allocations a
        JOIN repair_parts p ON p.id = a.repair_part_id
        WHERE p.reservation_id = p_reservation_id AND b.id = a.batch_id;

        IF NOT FOUND THEN
            INSERT INTO stock_batches (part_id, supplier, invoice_number, received_at, initial_qty, remaining_qty)
            VALUES (v_reservation.part_id, 'Історичне повернення', 'RETURN-' || p_reservation_id,
                    '0001-01-01 00:00:00+00', v_reservation.qty, v_reservation.qty);
        END IF;
    END IF;
END;
$$;

REVOKE EXECUTE ON PROCEDURE record_stock_receipt(bigint, integer, bigint, text, text, timestamptz, numeric),
    return_part_before_fifo(bigint, bigint) FROM PUBLIC;

CREATE VIEW v_repair_profitability AS
SELECT o.id AS repair_order_id, o.closed_at, s.amount AS service_revenue, p.revenue AS part_revenue,
       s.amount + p.revenue AS revenue, p.cost AS parts_cost,
       s.amount + p.revenue - p.cost AS net_margin
FROM repair_orders o
CROSS JOIN LATERAL (
    SELECT COALESCE(SUM(s.unit_price), 0) AS amount
    FROM repair_services s WHERE s.repair_id = o.id
) s
CROSS JOIN LATERAL (
    SELECT COALESCE(SUM(r.qty * p.unit_price), 0) AS revenue,
           CASE WHEN COUNT(*) FILTER (WHERE p.actual_parts_cost IS NULL) = 0
                THEN COALESCE(SUM(p.actual_parts_cost), 0) END AS cost
    FROM part_reservations r JOIN repair_parts p ON p.reservation_id = r.id
    WHERE r.repair_id = o.id AND r.state = 'INSTALLED'
) p
WHERE o.status = 'ISSUED';

CREATE VIEW v_supplier_defect_rate AS
WITH allocations AS (
    SELECT a.repair_part_id, a.batch_id, a.qty, b.supplier, r.repair_id,
           COALESCE(SUM(a.qty) OVER (
               PARTITION BY a.repair_part_id ORDER BY b.received_at, b.id
               ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
           ), 0) AS preceding_qty
    FROM repair_part_batch_allocations a
    JOIN stock_batches b ON b.id = a.batch_id
    JOIN repair_parts p ON p.id = a.repair_part_id
    JOIN part_reservations r ON r.id = p.reservation_id AND r.state = 'INSTALLED'
    JOIN repair_orders o ON o.id = r.repair_id AND o.status = 'ISSUED'
), counts AS (
    SELECT a.batch_id, SUM(a.qty) AS installed_qty,
           SUM(CASE WHEN claimed.status <> 'CANCELLED'
                    THEN GREATEST(0, LEAST(a.qty, w.claimed_qty - a.preceding_qty)) ELSE 0 END) AS returned_qty
    FROM allocations a
    LEFT JOIN warranty_claims w ON w.repair_part_id = a.repair_part_id
    LEFT JOIN repair_orders claimed ON claimed.id = w.repair_id
    GROUP BY a.batch_id
)
SELECT b.id AS batch_id, b.part_id, b.supplier, b.invoice_number, b.received_at,
       b.purchase_cost, COALESCE(c.installed_qty, 0) AS installed_qty,
       COALESCE(c.returned_qty, 0) AS warranty_return_qty,
       ROUND(100.0 * c.returned_qty / NULLIF(c.installed_qty, 0), 2) AS warranty_return_pct
FROM stock_batches b LEFT JOIN counts c ON c.batch_id = b.id;

COMMIT;
