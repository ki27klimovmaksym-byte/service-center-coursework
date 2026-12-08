BEGIN;

-- API передає майстра через локальний параметр транзакції. У psql роль
-- журналюється навіть тоді, коли ID майстра не вказали.
CREATE FUNCTION repair_actor_master_id()
RETURNS bigint
LANGUAGE sql STABLE AS $$
    SELECT NULLIF(current_setting('service_center.actor_master_id', true), '')::bigint
$$;

CREATE FUNCTION guard_repair_status_transition()
RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status = NEW.status THEN
        RETURN NEW;
    END IF;

    IF NOT (CASE OLD.status
        WHEN 'RECEIVED' THEN NEW.status IN ('DIAGNOSIS', 'WAITING_PARTS', 'IN_REPAIR', 'CANCELLED')
        WHEN 'DIAGNOSIS' THEN NEW.status IN ('WAITING_PARTS', 'IN_REPAIR', 'READY', 'CANCELLED')
        WHEN 'WAITING_PARTS' THEN NEW.status IN ('DIAGNOSIS', 'IN_REPAIR', 'CANCELLED')
        WHEN 'IN_REPAIR' THEN NEW.status IN ('DIAGNOSIS', 'WAITING_PARTS', 'READY', 'CANCELLED')
        WHEN 'READY' THEN NEW.status IN ('IN_REPAIR', 'ISSUED', 'CANCELLED')
        ELSE FALSE
    END) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P1002',
            MESSAGE = format('Некоректний перехід статусу: %s → %s', OLD.status, NEW.status);
    END IF;
    RETURN NEW;
END;
$$;

-- Обмеження Етапу 1 на видачу з активним резервом перевіряється першим.
CREATE TRIGGER trg_repair_orders_transition
BEFORE UPDATE OF status ON repair_orders
FOR EACH ROW EXECUTE FUNCTION guard_repair_status_transition();

CREATE FUNCTION audit_repair_order()
RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_actor bigint := repair_actor_master_id();
    v_event_at timestamptz;
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO repair_status_history (repair_order_id, new_status, changed_by_master_id, changed_at)
        VALUES (NEW.id, NEW.status, v_actor, NEW.opened_at);

        IF NEW.master_id IS NOT NULL THEN
            INSERT INTO repair_assignment_history (repair_order_id, new_master_id,
                changed_by_master_id, changed_at)
            VALUES (NEW.id, NEW.master_id, v_actor, NEW.opened_at);
        END IF;
    ELSE
        v_event_at := clock_timestamp();
        IF NEW.status IS DISTINCT FROM OLD.status THEN
            INSERT INTO repair_status_history (repair_order_id, old_status, new_status,
                changed_by_master_id, changed_at)
            VALUES (NEW.id, OLD.status, NEW.status, v_actor, v_event_at);
        END IF;

        IF NEW.master_id IS DISTINCT FROM OLD.master_id THEN
            INSERT INTO repair_assignment_history (repair_order_id, old_master_id, new_master_id,
                changed_by_master_id, changed_at)
            VALUES (NEW.id, OLD.master_id, NEW.master_id, v_actor, v_event_at);
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_repair_orders_audit
AFTER INSERT OR UPDATE OF status, master_id ON repair_orders
FOR EACH ROW EXECUTE FUNCTION audit_repair_order();

CREATE PROCEDURE sp_release_reservation(p_reservation_id bigint, p_reason text)
LANGUAGE plpgsql AS $$
DECLARE
    v_reservation part_reservations;
    v_master_id bigint;
BEGIN
    IF p_reason IS NULL OR btrim(p_reason) = '' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Укажіть причину зняття резерву';
    END IF;

    v_reservation := lock_repair_reservation(p_reservation_id);
    IF v_reservation.state <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Резерв % не активний', p_reservation_id;
    END IF;

    -- Той самий порядок блокування, що й для встановлення: ремонт, резерв, склад.
    PERFORM FROM warehouse_stock WHERE part_id = v_reservation.part_id FOR UPDATE;
    UPDATE warehouse_stock SET reserved_qty = reserved_qty - v_reservation.qty
    WHERE part_id = v_reservation.part_id;

    UPDATE part_reservations SET state = 'CANCELLED', closed_at = clock_timestamp()
    WHERE id = p_reservation_id;

    SELECT COALESCE(repair_actor_master_id(), o.master_id, m.master_id) INTO STRICT v_master_id
    FROM repair_orders o
    LEFT JOIN stock_movements m ON m.reservation_id = p_reservation_id AND m.movement_type = 'RESERVATION'
    WHERE o.id = v_reservation.repair_id;

    INSERT INTO stock_movements (movement_type, master_id, reservation_id, reason)
    VALUES ('RETURN', v_master_id, p_reservation_id, btrim(p_reason));
END;
$$;

CREATE FUNCTION guard_estimate_item()
RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_version_id bigint;
    v_finalized_at timestamptz;
BEGIN
    IF TG_OP = 'DELETE' THEN
        v_version_id := OLD.estimate_version_id;
    ELSE
        v_version_id := NEW.estimate_version_id;
        IF TG_OP = 'UPDATE' AND NEW.estimate_version_id <> OLD.estimate_version_id THEN
            RAISE EXCEPTION 'Позицію не можна переносити між версіями кошторису';
        END IF;
    END IF;

    SELECT finalized_at INTO v_finalized_at
    FROM estimate_versions WHERE id = v_version_id FOR UPDATE;

    IF v_finalized_at IS NOT NULL THEN
        RAISE EXCEPTION 'Позиції збереженої версії кошторису % не можна змінювати', v_version_id;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER estimate_items_before_write
BEFORE INSERT OR UPDATE OR DELETE ON estimate_items
FOR EACH ROW EXECUTE FUNCTION guard_estimate_item();

CREATE FUNCTION guard_estimate_version()
RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.finalized_at IS NOT NULL OR NEW.total_services_amount <> 0 OR NEW.total_parts_amount <> 0 THEN
            RAISE EXCEPTION 'Підсумки можна обчислити лише після додавання позицій';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'DELETE' THEN
        IF OLD.finalized_at IS NOT NULL THEN
            RAISE EXCEPTION 'Збережену версію кошторису не можна видалити';
        END IF;
        RETURN OLD;
    END IF;

    IF OLD.finalized_at IS NOT NULL THEN
        IF (NEW.id, NEW.repair_order_id, NEW.version_number, NEW.created_by_master_id, NEW.comment,
            NEW.total_services_amount, NEW.total_parts_amount, NEW.created_at, NEW.finalized_at)
           IS DISTINCT FROM
           (OLD.id, OLD.repair_order_id, OLD.version_number, OLD.created_by_master_id, OLD.comment,
            OLD.total_services_amount, OLD.total_parts_amount, OLD.created_at, OLD.finalized_at) THEN
            RAISE EXCEPTION 'Дані збереженої версії кошторису % не можна змінювати', OLD.id;
        END IF;
    ELSIF NEW.finalized_at IS NOT NULL THEN
        SELECT COALESCE(SUM(i.quantity * i.unit_price) FILTER (WHERE i.position_type = 'SERVICE'), 0),
               COALESCE(SUM(i.quantity * i.unit_price) FILTER (WHERE i.position_type = 'PART'), 0)
        INTO NEW.total_services_amount, NEW.total_parts_amount
        FROM estimate_items i WHERE i.estimate_version_id = OLD.id
        HAVING COUNT(*) > 0;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Кошторис має містити хоча б одну позицію';
        END IF;
    ELSIF NEW.total_services_amount <> 0 OR NEW.total_parts_amount <> 0 THEN
        RAISE EXCEPTION 'Підсумки можна обчислити лише після додавання позицій';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER estimate_versions_before_write
BEFORE INSERT OR UPDATE OR DELETE ON estimate_versions
FOR EACH ROW EXECUTE FUNCTION guard_estimate_version();

CREATE PROCEDURE sp_create_estimate_version(
    p_repair_order_id bigint, p_created_by_master_id bigint, p_comment text, p_items jsonb,
    INOUT p_estimate_version_id bigint DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_version_number integer;
BEGIN
    IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Позиції кошторису мають бути масивом';
    END IF;
    IF jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Кошторис має містити хоча б одну позицію';
    END IF;

    PERFORM lock_open_repair(p_repair_order_id);

    SELECT COALESCE(MAX(version_number), 0) + 1 INTO v_version_number
    FROM estimate_versions WHERE repair_order_id = p_repair_order_id;

    INSERT INTO estimate_versions (repair_order_id, version_number, created_by_master_id, comment)
    VALUES (p_repair_order_id, v_version_number, p_created_by_master_id, p_comment)
    RETURNING id INTO p_estimate_version_id;

    -- Без явно заданої ціни фіксуємо значення, чинне в каталозі на момент створення.
    INSERT INTO estimate_items (estimate_version_id, position_type, service_id, part_id, quantity, unit_price)
    SELECT p_estimate_version_id, i.position_type, i.service_id, i.part_id, i.quantity,
           COALESCE(i.unit_price, CASE i.position_type WHEN 'SERVICE' THEN s.list_price ELSE p.list_price END)
    FROM jsonb_to_recordset(p_items) AS i(
        position_type text, service_id bigint, part_id bigint, quantity integer, unit_price numeric(12, 2)
    )
    LEFT JOIN services_catalog s ON s.id = i.service_id
    LEFT JOIN parts_catalog p ON p.id = i.part_id;

    UPDATE estimate_versions SET finalized_at = clock_timestamp() WHERE id = p_estimate_version_id;
END;
$$;

CREATE PROCEDURE sp_approve_estimate(p_estimate_version_id bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_order_id bigint;
BEGIN
    SELECT repair_order_id INTO v_order_id
    FROM estimate_versions WHERE id = p_estimate_version_id AND finalized_at IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Збережену версію кошторису % не знайдено', p_estimate_version_id;
    END IF;

    PERFORM lock_open_repair(v_order_id);
    UPDATE estimate_versions SET is_approved = FALSE
    WHERE repair_order_id = v_order_id AND is_approved AND id <> p_estimate_version_id;
    UPDATE estimate_versions SET is_approved = TRUE, approved_at = clock_timestamp()
    WHERE id = p_estimate_version_id AND NOT is_approved;
END;
$$;

COMMIT;
