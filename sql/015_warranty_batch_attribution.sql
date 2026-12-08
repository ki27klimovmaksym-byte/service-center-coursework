BEGIN;

CREATE TABLE warranty_claim_batch_allocations (
    repair_id bigint REFERENCES warranty_claims (repair_id),
    batch_id bigint REFERENCES stock_batches,
    qty integer NOT NULL CHECK (qty > 0),
    PRIMARY KEY (repair_id, batch_id)
);
CREATE INDEX warranty_claim_batch_allocations_batch_idx ON warranty_claim_batch_allocations (batch_id);

CREATE FUNCTION guard_warranty_batch_allocation()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_installed_qty integer;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'Підтверджені партії гарантійного звернення зафіксовано';
    END IF;
    SELECT a.qty INTO v_installed_qty
    FROM warranty_claims w JOIN repair_part_batch_allocations a ON a.repair_part_id = w.repair_part_id
    WHERE w.repair_id = NEW.repair_id AND a.batch_id = NEW.batch_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
            MESSAGE = 'Гарантійну партію не використано у вихідному встановленні';
    END IF;
    IF NEW.qty > v_installed_qty THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
            MESSAGE = 'Гарантійна кількість з партії перевищує встановлену кількість з цієї партії';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER warranty_batch_allocation_guard
BEFORE INSERT OR UPDATE OR DELETE ON warranty_claim_batch_allocations
FOR EACH ROW EXECUTE FUNCTION guard_warranty_batch_allocation();

CREATE FUNCTION validate_warranty_batch_total()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
    IF (SELECT sum(qty) FROM warranty_claim_batch_allocations WHERE repair_id = NEW.repair_id)
       IS DISTINCT FROM (SELECT claimed_qty::bigint FROM warranty_claims WHERE repair_id = NEW.repair_id) THEN
        RAISE EXCEPTION USING ERRCODE = '23514',
            MESSAGE = 'Сума кількостей з партій має дорівнювати гарантійній кількості';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER warranty_batch_total
AFTER INSERT ON warranty_claim_batch_allocations DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION validate_warranty_batch_total();

CREATE PROCEDURE sp_create_warranty_repair_attributed(
    p_device_id bigint, p_client_id bigint, p_master_id bigint, p_complaint text,
    p_repair_part_id bigint, p_repair_service_id bigint, p_claimed_qty integer,
    p_batches jsonb, INOUT p_new_repair_id bigint DEFAULT NULL
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
    IF p_batches IS NOT NULL THEN
        IF jsonb_typeof(p_batches) <> 'array' OR p_repair_part_id IS NULL THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Партії можна вказати лише для встановленої деталі';
        END IF;
        IF jsonb_array_length(p_batches) = 0 THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Укажіть хоча б одну підтверджену партію';
        END IF;
    END IF;

    CALL sp_create_warranty_repair(p_device_id, p_client_id, p_master_id, p_complaint,
        p_repair_part_id, p_repair_service_id, p_new_repair_id, p_claimed_qty);

    IF p_batches IS NOT NULL THEN
        INSERT INTO warranty_claim_batch_allocations (repair_id, batch_id, qty)
        SELECT p_new_repair_id, a.batch_id, a.qty
        FROM jsonb_to_recordset(p_batches) a(batch_id bigint, qty integer);
    END IF;
END;
$$;

ALTER FUNCTION validate_warranty_batch_total() OWNER TO app_routine_owner;
ALTER PROCEDURE sp_create_warranty_repair_attributed(bigint,bigint,bigint,text,bigint,bigint,integer,jsonb,bigint)
    OWNER TO app_routine_owner;
GRANT SELECT, INSERT ON warranty_claim_batch_allocations TO app_routine_owner;
GRANT SELECT ON warranty_claim_batch_allocations, repair_part_batch_allocations TO app_gateway;
GRANT EXECUTE ON PROCEDURE sp_create_warranty_repair_attributed(bigint,bigint,bigint,text,bigint,bigint,integer,jsonb,bigint)
TO app_gateway, app_receptionist;

CREATE OR REPLACE VIEW v_supplier_defect_rate AS
WITH allocations AS (
    SELECT a.repair_part_id, a.batch_id, a.qty,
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
           SUM(CASE
               WHEN claimed.status IS NULL OR claimed.status = 'CANCELLED' THEN 0
               WHEN EXISTS (SELECT FROM warranty_claim_batch_allocations x WHERE x.repair_id = w.repair_id)
                   THEN COALESCE(confirmed.qty, 0)
               ELSE GREATEST(0, LEAST(a.qty, w.claimed_qty - a.preceding_qty))
           END) AS returned_qty,
           SUM(CASE WHEN claimed.status <> 'CANCELLED' THEN COALESCE(confirmed.qty, 0) ELSE 0 END) AS confirmed_qty
    FROM allocations a
    LEFT JOIN warranty_claims w ON w.repair_part_id = a.repair_part_id
    LEFT JOIN repair_orders claimed ON claimed.id = w.repair_id
    LEFT JOIN warranty_claim_batch_allocations confirmed
      ON confirmed.repair_id = w.repair_id AND confirmed.batch_id = a.batch_id
    GROUP BY a.batch_id
)
SELECT b.id AS batch_id, b.part_id, b.supplier, b.invoice_number, b.received_at,
       b.purchase_cost, COALESCE(c.installed_qty, 0) AS installed_qty,
       COALESCE(c.returned_qty, 0) AS warranty_return_qty,
       ROUND(100.0 * c.returned_qty / NULLIF(c.installed_qty, 0), 2) AS warranty_return_pct,
       COALESCE(SUM(c.installed_qty) OVER supplier, 0) AS supplier_installed_qty,
       COALESCE(SUM(c.returned_qty) OVER supplier, 0) AS supplier_warranty_return_qty,
       ROUND(100.0 * SUM(c.returned_qty) OVER supplier / NULLIF(SUM(c.installed_qty) OVER supplier, 0), 2)
           AS supplier_warranty_return_pct,
       COALESCE(c.confirmed_qty, 0) AS confirmed_return_qty,
       COALESCE(c.returned_qty - c.confirmed_qty, 0) AS inferred_return_qty
FROM stock_batches b LEFT JOIN counts c ON c.batch_id = b.id
WINDOW supplier AS (PARTITION BY b.supplier);

COMMIT;
