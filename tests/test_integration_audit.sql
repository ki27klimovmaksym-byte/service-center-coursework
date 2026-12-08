\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    v_demo repair_orders;
    v_demo_warranty repair_orders;
    v_issued_part bigint;
    v_expired repair_services;
    v_estimate bigint;
    v_item bigint;
    v_part bigint;
    v_master bigint;
    v_claim bigint;
    v_order bigint;
    v_reservation bigint;
    v_boundary_part bigint;
    v_expired_part bigint;
    v_today date := (CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Kyiv')::date;
    v_message text;
    v_orders_before bigint;
BEGIN
    SELECT id INTO STRICT v_master FROM masters WHERE email = 'ivan@example.test';
    SELECT id INTO STRICT v_part FROM parts_catalog WHERE sku = 'SSD-980PRO-1TB';
    SELECT * INTO STRICT v_demo FROM repair_orders WHERE complaint = 'ДЕМО LOCK A: заміна SSD';
    ASSERT v_demo.status = 'IN_REPAIR';
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (1, 0, 1)
            FROM v_warehouse_available_stock WHERE part_id = v_part);
    ASSERT EXISTS (SELECT FROM v_orders_waiting_parts WHERE sku = 'LCD-UX3402'
                   AND available_qty = 0 AND shortage_qty = 1);
    SELECT approved_version_id INTO STRICT v_estimate FROM v_repair_estimates_comparison
    WHERE repair_order_id = v_demo.id AND approved_version_number = 2 AND delta_amount = 200.00
      AND latest_version_number = 2 AND latest_amount = approved_amount;
    SELECT id INTO STRICT v_item FROM estimate_items
    WHERE estimate_version_id = v_estimate AND position_type = 'PART';

    -- Перевіряємо кожен шлях зміни збережених позицій і сум погодженої версії.
    BEGIN
        UPDATE estimate_versions SET total_parts_amount = 0 WHERE id = v_estimate;
        ASSERT FALSE, 'Підсумок погодженої версії має бути захищений';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Дані збереженої версії%';
    END;
    BEGIN
        UPDATE estimate_items SET quantity = quantity + 1 WHERE id = v_item;
        ASSERT FALSE, 'Позицію погодженої версії змінювати не можна';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Позиції збереженої версії%';
    END;
    BEGIN
        INSERT INTO estimate_items (estimate_version_id, position_type, part_id, quantity, unit_price)
        VALUES (v_estimate, 'PART', v_part, 1, 10.00);
        ASSERT FALSE, 'До погодженої версії не можна додати позицію';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Позиції збереженої версії%';
    END;
    BEGIN
        DELETE FROM estimate_items WHERE id = v_item;
        ASSERT FALSE, 'Позицію погодженої версії не можна видалити';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Позиції збереженої версії%';
    END;
    ASSERT (SELECT total_amount = 4549.00 AND is_approved FROM estimate_versions WHERE id = v_estimate);
    ASSERT (SELECT quantity = 1 AND unit_price = 3799.00 FROM estimate_items WHERE id = v_item);

    SELECT * INTO STRICT v_demo_warranty FROM repair_orders
    WHERE complaint = 'ДЕМО ГАРАНТІЯ: встановлення двох модулів RAM' AND status = 'ISSUED';
    SELECT p.id INTO STRICT v_issued_part
    FROM repair_parts p JOIN part_reservations r ON r.id = p.reservation_id
    WHERE r.repair_id = v_demo_warranty.id AND r.state = 'INSTALLED' AND r.qty = 2
      AND p.warranty_until >= (CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Kyiv')::date;
    ASSERT NOT EXISTS (SELECT FROM warranty_claims WHERE repair_part_id = v_issued_part);

    SELECT s.* INTO STRICT v_expired
    FROM repair_services s JOIN repair_orders o ON o.id = s.repair_id
    JOIN services_catalog c ON c.id = s.service_id
    WHERE o.device_id = v_demo.device_id AND o.status = 'ISSUED' AND c.service_code = 'CLEAN'
      AND (s.performed_at AT TIME ZONE 'Europe/Kyiv')::date + s.warranty_days
            < (CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Kyiv')::date
    ORDER BY s.performed_at LIMIT 1;

    SELECT COUNT(*) INTO v_orders_before FROM repair_orders;
    BEGIN
        CALL sp_create_warranty_repair(v_demo_warranty.device_id, v_demo_warranty.client_id, v_master,
            'ТЕСТ: забагато модулів', v_issued_part, NULL, v_claim, 3);
        ASSERT FALSE, 'Не можна заявити 3 одиниці, якщо встановлено 2';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message = 'Гарантійна кількість перевищує кількість встановлених деталей';
    END;
    BEGIN
        CALL sp_create_warranty_repair(v_demo.device_id, v_demo.client_id, v_master,
            'ТЕСТ: давнє чищення', NULL, v_expired.id, v_claim);
        ASSERT FALSE, 'Строк гарантії вже сплив';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Гарантія закінчилася %';
    END;
    ASSERT (SELECT COUNT(*) = v_orders_before FROM repair_orders), 'Невдала претензія не має створювати ремонт';

    CALL sp_create_warranty_repair(v_demo_warranty.device_id, v_demo_warranty.client_id, v_master,
        'ТЕСТ: відмова одного модуля', v_issued_part, NULL, v_claim, 1);
    ASSERT (SELECT is_warranty AND claimed_qty = 1 AND original_repair_id = v_demo_warranty.id
            FROM v_repair_orders WHERE id = v_claim);
    BEGIN
        CALL sp_create_warranty_repair(v_demo_warranty.device_id, v_demo_warranty.client_id, v_master,
            'ТЕСТ: повтор на ту саму позицію', v_issued_part, NULL, v_claim, 1);
        ASSERT FALSE, 'Унікальний індекс має блокувати дубль';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;
    ASSERT (SELECT COUNT(*) = v_orders_before + 1 FROM repair_orders);

    -- Дві історичні тестові позиції для перевірки обох боків межі строку.
    INSERT INTO part_reservations (repair_id, part_id, qty, state, reserved_at, closed_at)
    VALUES (v_expired.repair_id, v_part, 1, 'INSTALLED', v_expired.performed_at, v_expired.performed_at)
    RETURNING id INTO v_reservation;
    INSERT INTO repair_parts (reservation_id, installed_at, unit_price, warranty_until)
    VALUES (v_reservation, v_expired.performed_at, 2500.00, v_today - 1)
    RETURNING id INTO v_expired_part;
    INSERT INTO part_reservations (repair_id, part_id, qty, state, reserved_at, closed_at)
    VALUES (v_expired.repair_id, v_part, 1, 'INSTALLED', v_expired.performed_at, v_expired.performed_at)
    RETURNING id INTO v_reservation;
    INSERT INTO repair_parts (reservation_id, installed_at, unit_price, warranty_until)
    VALUES (v_reservation, v_expired.performed_at, 2500.00, v_today)
    RETURNING id INTO v_boundary_part;
    BEGIN
        CALL sp_create_warranty_repair(v_demo.device_id, v_demo.client_id, v_master,
            'ТЕСТ: гарантія на деталь спливла вчора', v_expired_part, NULL, v_claim);
        ASSERT FALSE, 'Прострочену гарантію на деталь треба відхилити';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Гарантія закінчилася %';
    END;
    CALL sp_create_warranty_repair(v_demo.device_id, v_demo.client_id, v_master,
        'ТЕСТ: останній день гарантії', v_boundary_part, NULL, v_claim);
    ASSERT EXISTS (SELECT FROM warranty_claims WHERE repair_id = v_claim AND repair_part_id = v_boundary_part);

    INSERT INTO repair_orders (device_id, client_id, master_id, complaint, opened_at)
    VALUES (v_demo.device_id, v_demo.client_id, v_master, 'ТЕСТ: відкритий SLA',
            statement_timestamp() - interval '90 minutes')
    RETURNING id INTO v_order;
    ASSERT (SELECT ended_at IS NULL AND duration_minutes = 90 AND duration_hours = 1.5
            FROM v_repair_stage_durations WHERE repair_order_id = v_order AND status = 'RECEIVED');
    INSERT INTO estimate_versions (repair_order_id, version_number, created_by_master_id, comment)
    VALUES (v_order, 1, v_master, 'Перевірка редагування чернетки')
    RETURNING id INTO v_estimate;
    INSERT INTO estimate_items (estimate_version_id, position_type, part_id, quantity, unit_price)
    VALUES (v_estimate, 'PART', v_part, 1, 150.25)
    RETURNING id INTO v_item;
    CALL sp_update_estimate_item(v_estimate, v_item, 2, NULL);
    UPDATE estimate_versions SET finalized_at = clock_timestamp() WHERE id = v_estimate;
    ASSERT (SELECT total_amount = 300.50 FROM estimate_versions WHERE id = v_estimate);

    UPDATE repair_orders SET status = 'IN_REPAIR' WHERE id = v_order;
    CALL sp_reserve_part(v_order, v_part, 1, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations WHERE repair_id = v_order;
    UPDATE repair_orders SET status = 'READY' WHERE id = v_order;
    BEGIN
        UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_order;
        ASSERT FALSE, 'Активний резерв має блокувати видачу';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Спочатку закрийте активні резерви%';
    END;

    CALL sp_install_reserved_part(v_reservation, v_master);
    BEGIN
        CALL sp_install_reserved_part(v_reservation, v_master);
        ASSERT FALSE, 'Резерв можна списати лише раз';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Резерв % не активний';
    END;
    BEGIN
        CALL sp_release_reservation(v_reservation, 'Списаний резерв');
        ASSERT FALSE, 'Списаний резерв не можна скасувати';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Резерв % не активний';
    END;
    ASSERT (SELECT COUNT(*) = 1 FROM stock_movements
            WHERE reservation_id = v_reservation AND movement_type = 'WRITE_OFF');
    ASSERT (SELECT NOT EXISTS (SELECT FROM stock_movements
            WHERE reservation_id = v_reservation AND movement_type = 'RETURN'));
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (0, 0, 0)
            FROM v_warehouse_available_stock WHERE part_id = v_part);

    CALL sp_receive_stock(v_part, 1, v_master);
    CALL sp_reserve_part(v_order, v_part, 1, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations
    WHERE repair_id = v_order AND state = 'ACTIVE';
    CALL sp_release_reservation(v_reservation, 'Відмова клієнта');
    BEGIN
        CALL sp_release_reservation(v_reservation, 'Повторна відмова');
        ASSERT FALSE, 'Резерв можна скасувати лише раз';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Резерв % не активний';
    END;
    ASSERT (SELECT COUNT(*) = 1 FROM stock_movements
            WHERE reservation_id = v_reservation AND movement_type = 'RETURN');
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (1, 0, 1)
            FROM v_warehouse_available_stock WHERE part_id = v_part);
    UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_order;
    ASSERT NOT EXISTS (SELECT FROM v_repair_stage_durations WHERE repair_order_id = v_order AND ended_at IS NULL);
END;
$$;

ROLLBACK;
\echo 'Інтеграційний аудит SQL, початкові дані та негативні сценарії пройдено.'
