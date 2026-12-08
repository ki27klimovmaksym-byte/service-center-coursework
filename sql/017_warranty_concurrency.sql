BEGIN;

CREATE OR REPLACE FUNCTION guard_warranty_batch_allocation()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_installed_qty integer;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'Підтверджені партії гарантійного звернення зафіксовано';
    END IF;

    -- Створюємо нову MVCC-версію спільного рядка без зміни даних. Це
    -- серіалізує перевірку суми і відхиляє застарілий REPEATABLE READ-знімок.
    UPDATE repair_orders SET complaint = complaint WHERE id = NEW.repair_id;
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

COMMENT ON FUNCTION guard_warranty_batch_allocation() IS 'Серіалізує підтвердження партій через MVCC-версію гарантійного ремонту';

COMMIT;
