BEGIN;

ALTER TABLE repair_orders
    ADD COLUMN row_version integer NOT NULL DEFAULT 1 CHECK (row_version > 0);

CREATE FUNCTION bump_repair_row_version()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.row_version := OLD.row_version;
    IF NEW IS DISTINCT FROM OLD THEN
        NEW.row_version := OLD.row_version + 1;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_repair_orders_row_version
BEFORE UPDATE ON repair_orders FOR EACH ROW EXECUTE FUNCTION bump_repair_row_version();

CREATE OR REPLACE VIEW v_repair_orders AS
SELECT o.id, o.device_id, o.client_id, o.master_id, o.complaint, o.status, o.opened_at, o.closed_at,
       w.repair_id IS NOT NULL AS is_warranty,
       COALESCE(original_part.repair_id, original_service.repair_id) AS original_repair_id,
       w.repair_part_id, w.repair_service_id, w.claimed_qty, o.row_version
FROM repair_orders o
LEFT JOIN warranty_claims w ON w.repair_id = o.id
LEFT JOIN repair_parts p ON p.id = w.repair_part_id
LEFT JOIN part_reservations original_part ON original_part.id = p.reservation_id
LEFT JOIN repair_services original_service ON original_service.id = w.repair_service_id;

CREATE PROCEDURE sp_create_repair_order(
    p_device_id bigint, p_client_id bigint, p_master_id bigint, p_complaint text,
    INOUT p_repair_id bigint DEFAULT NULL
)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO repair_orders (device_id, client_id, master_id, complaint)
    VALUES (p_device_id, p_client_id, p_master_id, p_complaint)
    RETURNING id INTO p_repair_id;
END;
$$;

CREATE PROCEDURE sp_patch_repair_order(
    p_repair_id bigint, p_status text, p_assign_master boolean, p_master_id bigint,
    p_expected_version integer, INOUT p_updated boolean DEFAULT FALSE
)
LANGUAGE plpgsql AS $$
DECLARE
    v_version integer;
BEGIN
    SELECT row_version INTO v_version FROM repair_orders WHERE id = p_repair_id FOR UPDATE;
    p_updated := FOUND;
    IF NOT p_updated THEN
        RETURN;
    END IF;

    IF p_expected_version IS NOT NULL AND p_expected_version <> v_version THEN
        RAISE EXCEPTION USING ERRCODE = 'P1002', MESSAGE = 'Дані замовлення були змінені іншим користувачем';
    END IF;

    UPDATE repair_orders SET status = COALESCE(p_status, status),
        master_id = CASE WHEN p_assign_master THEN p_master_id ELSE master_id END
    WHERE id = p_repair_id;
END;
$$;

CREATE TABLE idempotency_keys (
    operation text NOT NULL CHECK (operation IN ('reserve-part', 'warranty-claim')),
    request_key text NOT NULL CHECK (length(request_key) BETWEEN 1 AND 200 AND request_key = btrim(request_key)),
    request_body jsonb NOT NULL CHECK (jsonb_typeof(request_body) = 'object'),
    response_body jsonb CHECK (jsonb_typeof(response_body) = 'object'),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (operation, request_key)
);

-- Один рядок серіалізує спроби з однаковим ключем. Збережена відповідь
-- стає видимою в тій самій транзакції, що й відповідна бізнес-операція.
CREATE FUNCTION begin_idempotent_request(p_operation text, p_key text, p_request jsonb)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    v_entry idempotency_keys%ROWTYPE;
BEGIN
    INSERT INTO idempotency_keys (operation, request_key, request_body)
    VALUES (p_operation, p_key, p_request) ON CONFLICT DO NOTHING;

    SELECT * INTO STRICT v_entry FROM idempotency_keys
    WHERE operation = p_operation AND request_key = p_key FOR UPDATE;

    IF v_entry.request_body IS DISTINCT FROM p_request THEN
        RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Ключ ідемпотентності вже використано для іншого запиту';
    END IF;
    RETURN v_entry.response_body;
END;
$$;

CREATE PROCEDURE finish_idempotent_request(p_operation text, p_key text, p_response jsonb)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE idempotency_keys SET response_body = p_response
    WHERE operation = p_operation AND request_key = p_key AND response_body IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Немає незавершеного запиту з цим ключем';
    END IF;
END;
$$;

CREATE FUNCTION verify_idempotent_response()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (
        SELECT FROM idempotency_keys
        WHERE operation = NEW.operation AND request_key = NEW.request_key AND response_body IS NULL
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P1003', MESSAGE = 'Ідемпотентний запит має зберегти відповідь';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER idempotency_response_required
AFTER INSERT OR UPDATE ON idempotency_keys DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION verify_idempotent_response();

COMMIT;
