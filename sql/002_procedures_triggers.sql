BEGIN;

-- Усі зміни для ремонту блокують спочатку замовлення, а потім інші рядки.
CREATE FUNCTION lock_open_repair(p_repair_id bigint)
RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_status text;
BEGIN
    SELECT status INTO v_status
    FROM repair_orders
    WHERE id = p_repair_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Замовлення % не знайдено', p_repair_id;
    END IF;
    IF v_status IN ('ISSUED', 'CANCELLED') THEN
        RAISE EXCEPTION 'Замовлення % вже закрито', p_repair_id;
    END IF;
END;
$$;

CREATE FUNCTION guard_order_update()
RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status IN ('ISSUED', 'CANCELLED') AND NEW IS DISTINCT FROM OLD THEN
        RAISE EXCEPTION 'Закрите замовлення % не можна змінювати', OLD.id;
    END IF;
    IF NEW.device_id IS DISTINCT FROM OLD.device_id
       OR NEW.opened_at IS DISTINCT FROM OLD.opened_at THEN
        RAISE EXCEPTION 'Пристрій і час приймання замовлення % зафіксовано', OLD.id;
    END IF;
    IF NEW.status IN ('ISSUED', 'CANCELLED') AND EXISTS (
        SELECT FROM part_reservations WHERE repair_id = OLD.id AND state = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'Спочатку закрийте активні резерви замовлення %', OLD.id;
    END IF;
    IF NEW.status IN ('ISSUED', 'CANCELLED') AND NEW.closed_at IS NULL THEN
        NEW.closed_at := clock_timestamp();
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER repair_order_before_update
BEFORE UPDATE ON repair_orders
FOR EACH ROW EXECUTE FUNCTION guard_order_update();

-- Перевірка також діє для прямої вставки в warranty_claims.
CREATE FUNCTION guard_warranty_claim()
RETURNS trigger
LANGUAGE plpgsql SET TimeZone = 'Europe/Kyiv' AS $$
DECLARE
    v_original_repair_id bigint;
    v_previous repair_orders%ROWTYPE;
    v_current repair_orders%ROWTYPE;
    v_warranty_until date;
    v_installed_qty integer;
    v_part_state text;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'Підставу зареєстрованого гарантійного звернення зафіксовано';
    END IF;

    PERFORM lock_open_repair(NEW.repair_id);
    SELECT * INTO v_current FROM repair_orders WHERE id = NEW.repair_id;

    IF num_nonnulls(NEW.repair_part_id, NEW.repair_service_id) <> 1 THEN
        RAISE EXCEPTION 'Укажіть одну гарантійну позицію: роботу або деталь';
    END IF;
    IF EXISTS (SELECT FROM repair_services WHERE repair_id = NEW.repair_id)
       OR EXISTS (
           SELECT FROM part_reservations r
           JOIN repair_parts p ON p.reservation_id = r.id
           WHERE r.repair_id = NEW.repair_id
       ) THEN
        RAISE EXCEPTION 'Оформіть гарантію до виконання робіт і встановлення деталей';
    END IF;

    IF NEW.repair_part_id IS NOT NULL THEN
        SELECT r.repair_id, p.warranty_until, r.qty
        INTO v_original_repair_id, v_warranty_until, v_installed_qty
        FROM repair_parts p
        JOIN part_reservations r ON r.id = p.reservation_id
        WHERE p.id = NEW.repair_part_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Позицію деталі % не знайдено', NEW.repair_part_id;
        END IF;
    ELSE
        SELECT s.repair_id,
               CASE WHEN s.warranty_days > 0
                    THEN (s.performed_at AT TIME ZONE 'Europe/Kyiv')::date + s.warranty_days END
        INTO v_original_repair_id, v_warranty_until
        FROM repair_services s
        WHERE s.id = NEW.repair_service_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Позицію роботи % не знайдено', NEW.repair_service_id;
        END IF;
    END IF;

    SELECT * INTO v_previous
    FROM repair_orders
    WHERE id = v_original_repair_id AND status = 'ISSUED'
    FOR SHARE;

    IF NOT FOUND OR v_previous.closed_at > v_current.opened_at THEN
        RAISE EXCEPTION 'Попередній ремонт ще не видано або він завершився пізніше за звернення';
    END IF;
    IF v_previous.device_id <> v_current.device_id THEN
        RAISE EXCEPTION 'Гарантійна позиція належить іншому пристрою';
    END IF;
    IF NEW.repair_part_id IS NOT NULL THEN
        SELECT r.state INTO v_part_state
        FROM repair_parts p JOIN part_reservations r ON r.id = p.reservation_id
        WHERE p.id = NEW.repair_part_id;

        IF v_part_state <> 'INSTALLED' OR NEW.claimed_qty > v_installed_qty THEN
            RAISE EXCEPTION 'Гарантійна кількість перевищує кількість встановлених деталей';
        END IF;
    END IF;
    IF v_warranty_until IS NULL THEN
        RAISE EXCEPTION 'Для цієї позиції гарантія не передбачена';
    END IF;
    IF v_warranty_until < GREATEST(
        CURRENT_DATE,
        (v_current.opened_at AT TIME ZONE 'Europe/Kyiv')::date
    ) THEN
        RAISE EXCEPTION 'Гарантія закінчилася %', v_warranty_until;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER warranty_claim_before_change
BEFORE INSERT OR UPDATE OR DELETE ON warranty_claims
FOR EACH ROW EXECUTE FUNCTION guard_warranty_claim();

CREATE FUNCTION snapshot_repair_service()
RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_catalog services_catalog%ROWTYPE;
BEGIN
    PERFORM lock_open_repair(NEW.repair_id);
    SELECT * INTO v_catalog FROM services_catalog WHERE id = NEW.service_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Роботу % не знайдено в каталозі', NEW.service_id;
    END IF;

    NEW.unit_price := COALESCE(NEW.unit_price, v_catalog.list_price);
    NEW.warranty_days := COALESCE(NEW.warranty_days, v_catalog.warranty_days);
    IF EXISTS (
        SELECT
        FROM warranty_claims w
        JOIN repair_services covered ON covered.id = w.repair_service_id
        WHERE w.repair_id = NEW.repair_id AND covered.service_id = NEW.service_id
    ) AND NOT EXISTS (
        SELECT FROM repair_services
        WHERE repair_id = NEW.repair_id AND service_id = NEW.service_id
    ) THEN
        NEW.unit_price := 0;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER repair_service_before_insert
BEFORE INSERT ON repair_services
FOR EACH ROW EXECUTE FUNCTION snapshot_repair_service();

CREATE FUNCTION guard_repair_position_change()
RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'Історичну ціну та умови гарантії виконаної позиції зафіксовано';
END;
$$;

CREATE TRIGGER repair_service_immutable
BEFORE UPDATE OR DELETE ON repair_services
FOR EACH ROW EXECUTE FUNCTION guard_repair_position_change();

CREATE TRIGGER repair_part_immutable
BEFORE UPDATE OR DELETE ON repair_parts
FOR EACH ROW EXECUTE FUNCTION guard_repair_position_change();

CREATE PROCEDURE sp_receive_stock(p_part_id bigint, p_qty integer, p_master_id bigint)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_qty IS NULL OR p_qty <= 0 THEN
        RAISE EXCEPTION 'Кількість надходження має бути додатною';
    END IF;

    INSERT INTO warehouse_stock (part_id, physical_qty)
    VALUES (p_part_id, p_qty)
    ON CONFLICT (part_id) DO UPDATE
    SET physical_qty = warehouse_stock.physical_qty + EXCLUDED.physical_qty;

    INSERT INTO stock_movements (movement_type, master_id, received_part_id, received_qty)
    VALUES ('RECEIPT', p_master_id, p_part_id, p_qty);
END;
$$;

CREATE PROCEDURE sp_reserve_part(
    p_repair_id bigint, p_part_id bigint, p_qty integer, p_master_id bigint
)
LANGUAGE plpgsql AS $$
DECLARE
    v_available integer;
    v_reservation_id bigint;
BEGIN
    IF p_qty IS NULL OR p_qty <= 0 THEN
        RAISE EXCEPTION 'Кількість резерву має бути додатною';
    END IF;
    PERFORM lock_open_repair(p_repair_id);

    -- Конкурентний резерв прочитає новий залишок після звільнення блокування.
    SELECT physical_qty - reserved_qty INTO v_available
    FROM warehouse_stock
    WHERE part_id = p_part_id
    FOR UPDATE;

    IF COALESCE(v_available, 0) < p_qty THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P1001',
            MESSAGE = format(
                'Недостатньо доступного залишку запчастини %s: потрібно %s, доступно %s',
                p_part_id, p_qty, COALESCE(v_available, 0)
            );
    END IF;

    INSERT INTO part_reservations (repair_id, part_id, qty)
    VALUES (p_repair_id, p_part_id, p_qty)
    RETURNING id INTO v_reservation_id;

    UPDATE warehouse_stock SET reserved_qty = reserved_qty + p_qty WHERE part_id = p_part_id;

    INSERT INTO stock_movements (movement_type, master_id, reservation_id)
    VALUES ('RESERVATION', p_master_id, v_reservation_id);
END;
$$;

-- Шукаємо замовлення без блокування, а після його блокування перечитуємо резерв.
CREATE FUNCTION lock_repair_reservation(p_reservation_id bigint)
RETURNS part_reservations
LANGUAGE plpgsql AS $$
DECLARE
    v_reservation part_reservations%ROWTYPE;
BEGIN
    SELECT repair_id INTO v_reservation.repair_id
    FROM part_reservations WHERE id = p_reservation_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Резерв % не знайдено', p_reservation_id;
    END IF;
    PERFORM lock_open_repair(v_reservation.repair_id);
    SELECT * INTO STRICT v_reservation
    FROM part_reservations WHERE id = p_reservation_id FOR UPDATE;
    RETURN v_reservation;
END;
$$;

CREATE PROCEDURE sp_install_reserved_part(p_reservation_id bigint, p_master_id bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_reservation part_reservations := lock_repair_reservation(p_reservation_id);
    v_part parts_catalog%ROWTYPE;
    v_price numeric(12, 2);
    v_covered_qty integer;
    v_installed_qty bigint;
    v_installed_at timestamptz := clock_timestamp();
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
        SELECT COALESCE(SUM(r.qty), 0) INTO v_installed_qty
        FROM part_reservations r
        JOIN repair_parts p ON p.reservation_id = r.id
        WHERE r.repair_id = v_reservation.repair_id AND r.part_id = v_reservation.part_id
          AND r.state = 'INSTALLED' AND p.unit_price = 0;

        IF v_installed_qty < v_covered_qty THEN
            IF v_installed_qty + v_reservation.qty > v_covered_qty THEN
                RAISE EXCEPTION 'Для гарантійної та платної кількості оформіть окремі резерви';
            END IF;
            v_price := 0;
        END IF;
    END IF;

    UPDATE warehouse_stock
    SET physical_qty = physical_qty - v_reservation.qty,
        reserved_qty = reserved_qty - v_reservation.qty
    WHERE part_id = v_reservation.part_id;

    UPDATE part_reservations SET state = 'INSTALLED', closed_at = v_installed_at
    WHERE id = p_reservation_id;

    INSERT INTO repair_parts (reservation_id, installed_at, unit_price, warranty_until)
    VALUES (p_reservation_id, v_installed_at, v_price,
            CASE WHEN v_part.warranty_days > 0
                 THEN (v_installed_at AT TIME ZONE 'Europe/Kyiv')::date + v_part.warranty_days END);

    INSERT INTO stock_movements (movement_type, master_id, reservation_id)
    VALUES ('WRITE_OFF', p_master_id, p_reservation_id);
END;
$$;

-- Повернення активного резерву звільняє зарезервовані одиниці.
-- Повернення вже списаної деталі до видачі відновлює фізичний залишок.
CREATE PROCEDURE sp_return_part(p_reservation_id bigint, p_master_id bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_reservation part_reservations := lock_repair_reservation(p_reservation_id);
BEGIN
    IF v_reservation.state NOT IN ('ACTIVE', 'INSTALLED') THEN
        RAISE EXCEPTION 'Резерв % уже повернено', p_reservation_id;
    END IF;

    UPDATE warehouse_stock
    SET physical_qty = physical_qty + CASE WHEN v_reservation.state = 'INSTALLED'
                                          THEN v_reservation.qty ELSE 0 END,
        reserved_qty = reserved_qty - CASE WHEN v_reservation.state = 'ACTIVE'
                                          THEN v_reservation.qty ELSE 0 END
    WHERE part_id = v_reservation.part_id;

    UPDATE part_reservations
    SET state = CASE WHEN v_reservation.state = 'ACTIVE' THEN 'RELEASED' ELSE 'RETURNED' END,
        closed_at = clock_timestamp()
    WHERE id = p_reservation_id;

    INSERT INTO stock_movements (movement_type, master_id, reservation_id)
    VALUES ('RETURN', p_master_id, p_reservation_id);
END;
$$;

CREATE PROCEDURE sp_create_warranty_repair(
    p_device_id bigint, p_client_id bigint, p_master_id bigint, p_complaint text,
    p_repair_part_id bigint, p_repair_service_id bigint,
    INOUT p_new_repair_id bigint DEFAULT NULL, IN p_claimed_qty integer DEFAULT 1
)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO repair_orders (device_id, client_id, master_id, complaint, opened_at)
    VALUES (p_device_id, p_client_id, p_master_id, p_complaint, clock_timestamp())
    RETURNING id INTO p_new_repair_id;

    INSERT INTO warranty_claims (repair_id, repair_part_id, repair_service_id, claimed_qty)
    VALUES (p_new_repair_id, p_repair_part_id, p_repair_service_id, p_claimed_qty);
END;
$$;

COMMIT;
