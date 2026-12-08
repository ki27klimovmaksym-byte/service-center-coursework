BEGIN;

-- У BEFORE-тригері значення GENERATED ще не обчислене. Порівнюємо
-- базові поля, щоб вектор пошуку не спричиняв хибного оновлення версії.
CREATE OR REPLACE FUNCTION bump_repair_row_version()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.row_version := OLD.row_version;
    IF (NEW.id, NEW.device_id, NEW.client_id, NEW.master_id, NEW.complaint,
        NEW.status, NEW.opened_at, NEW.closed_at)
       IS DISTINCT FROM
       (OLD.id, OLD.device_id, OLD.client_id, OLD.master_id, OLD.complaint,
        OLD.status, OLD.opened_at, OLD.closed_at) THEN
        NEW.row_version := OLD.row_version + 1;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION guard_order_update()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status IN ('ISSUED', 'CANCELLED')
       AND (NEW.id, NEW.device_id, NEW.client_id, NEW.master_id, NEW.complaint,
            NEW.status, NEW.opened_at, NEW.closed_at, NEW.row_version)
           IS DISTINCT FROM
           (OLD.id, OLD.device_id, OLD.client_id, OLD.master_id, OLD.complaint,
            OLD.status, OLD.opened_at, OLD.closed_at, OLD.row_version) THEN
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

COMMENT ON FUNCTION bump_repair_row_version() IS 'Порівнює базові поля без GENERATED tsvector';

COMMIT;
