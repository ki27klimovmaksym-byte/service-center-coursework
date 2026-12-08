\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    v_device bigint;
    v_other_device bigint;
    v_client bigint;
    v_master bigint;
    v_ssd bigint;
    v_service bigint;
    v_repair bigint;
    v_reservation bigint;
    v_part_position bigint;
    v_service_position bigint;
    v_expired_service bigint;
    v_warranty_repair bigint;
    v_service_repair bigint;
    v_retry bigint;
    v_old_order_count bigint;
    v_old_price numeric(12, 2);
    v_days integer;
    v_message text;
BEGIN
    ASSERT current_setting('server_version_num')::integer / 10000 = 16;
    ASSERT (SELECT count(*) FROM clients) >= 8;
    ASSERT (SELECT count(*) FROM devices) >= 10;
    ASSERT (SELECT count(*) FROM parts_catalog) >= 12;
    ASSERT (SELECT count(*) FROM repair_orders
            WHERE status = 'ISSUED' AND closed_at < CURRENT_TIMESTAMP - interval '30 days') >= 15;

    SELECT id INTO STRICT v_device FROM devices WHERE serial_number = 'SC-NB-001';
    SELECT id INTO STRICT v_other_device FROM devices WHERE serial_number = 'SC-NB-002';
    SELECT id INTO STRICT v_client FROM clients WHERE phone = '+380500001001';
    SELECT id INTO STRICT v_master FROM masters WHERE email = 'ivan@example.test';
    SELECT id, list_price, warranty_days INTO STRICT v_ssd, v_old_price, v_days
    FROM parts_catalog WHERE sku = 'SSD-980PRO-1TB';
    SELECT id INTO STRICT v_service FROM services_catalog WHERE service_code = 'SSD-FIT';
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (1, 0, 1)
            FROM v_warehouse_available_stock WHERE part_id = v_ssd), 'Початковий залишок SSD';

    BEGIN
        UPDATE warehouse_stock SET reserved_qty = 2 WHERE part_id = v_ssd;
        ASSERT false, 'Не можна зарезервувати більше за фізичний залишок';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- Приймання, діагностика, потреба й резерв останньої одиниці.
    INSERT INTO repair_orders (device_id, client_id, master_id, complaint)
    VALUES (v_device, v_client, v_master, 'ТЕСТ: SSD не визначається')
    RETURNING id INTO v_repair;
    ASSERT (SELECT status = 'RECEIVED' AND closed_at IS NULL
            FROM repair_orders WHERE id = v_repair), 'Приймання';

    INSERT INTO diagnostics (repair_id, master_id, findings)
    VALUES (v_repair, v_master, 'ТЕСТ: накопичувач не відповідає на SMART');
    UPDATE repair_orders SET status = 'WAITING_PARTS' WHERE id = v_repair;
    INSERT INTO repair_part_needs (repair_id, part_id, needed_qty) VALUES (v_repair, v_ssd, 1);

    CALL sp_reserve_part(v_repair, v_ssd, 1, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations
    WHERE repair_id = v_repair AND part_id = v_ssd;

    ASSERT (SELECT state = 'ACTIVE' AND closed_at IS NULL AND qty = 1
            FROM part_reservations WHERE id = v_reservation), 'Активний резерв';
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (1, 1, 0)
            FROM v_warehouse_available_stock WHERE part_id = v_ssd), 'Залишок після резерву';
    ASSERT (SELECT count(*) = 1 FROM v_stock_movement_details
            WHERE reservation_id = v_reservation AND movement_type = 'RESERVATION' AND qty = 1);
    ASSERT (SELECT count(*) = 1 FROM v_orders_waiting_parts
            WHERE part_id = v_ssd AND shortage_qty = 1 AND serial_number = 'SC-NB-002');
    ASSERT NOT EXISTS (SELECT FROM v_orders_waiting_parts WHERE repair_id = v_repair);
    ASSERT EXISTS (SELECT FROM v_orders_waiting_parts WHERE sku = 'LCD-UX3402' AND shortage_qty = 1);

    BEGIN
        UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_repair;
        ASSERT false, 'Не можна видати замовлення з активним резервом';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Спочатку закрийте активні резерви%';
    END;

    -- Встановлення, списання і фіксація ціни та гарантії.
    UPDATE repair_orders SET status = 'IN_REPAIR' WHERE id = v_repair;
    CALL sp_install_reserved_part(v_reservation, v_master);
    SELECT id INTO STRICT v_part_position FROM repair_parts WHERE reservation_id = v_reservation;
    ASSERT (SELECT state = 'INSTALLED' AND closed_at IS NOT NULL
            FROM part_reservations WHERE id = v_reservation);
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (0, 0, 0)
            FROM v_warehouse_available_stock WHERE part_id = v_ssd), 'Списання';
    ASSERT (SELECT unit_price = v_old_price
                   AND warranty_until = (installed_at AT TIME ZONE 'Europe/Kyiv')::date + v_days
            FROM repair_parts WHERE id = v_part_position), 'Ціна та гарантія встановленого SSD';
    ASSERT (SELECT count(*) = 1 FROM v_stock_movement_details
            WHERE reservation_id = v_reservation AND movement_type = 'WRITE_OFF' AND qty = 1);

    BEGIN
        CALL sp_install_reserved_part(v_reservation, v_master);
        ASSERT false, 'Повторне встановлення має відхилятися';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Резерв % не активний';
    END;

    INSERT INTO repair_services (repair_id, service_id, master_id)
    VALUES (v_repair, v_service, v_master) RETURNING id INTO v_service_position;
    ASSERT (SELECT s.unit_price = c.list_price AND s.warranty_days = c.warranty_days
            FROM repair_services s JOIN services_catalog c ON c.id = s.service_id
            WHERE s.id = v_service_position);

    SELECT count(*) INTO v_old_order_count FROM repair_orders;
    BEGIN
        CALL sp_create_warranty_repair(v_device, v_client, v_master, 'ТЕСТ: ще не видано',
                                      v_part_position, NULL, v_retry);
        ASSERT false, 'Гарантійне звернення до видачі має відхилятися';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Попередній ремонт ще не видано%';
    END;
    ASSERT (SELECT count(*) = v_old_order_count FROM repair_orders);

    UPDATE repair_orders SET status = 'READY' WHERE id = v_repair;
    UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_repair;
    ASSERT (SELECT status = 'ISSUED' AND closed_at >= opened_at
            FROM repair_orders WHERE id = v_repair), 'Видача';

    BEGIN
        CALL sp_create_warranty_repair(v_other_device, v_client, v_master, 'ТЕСТ: чужий ноутбук',
                                      v_part_position, NULL, v_retry);
        ASSERT false, 'Чужа гарантійна позиція має відхилятися';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE '%іншому пристрою';
    END;

    SELECT s.id INTO STRICT v_expired_service
    FROM repair_services s JOIN repair_orders o ON o.id = s.repair_id
    JOIN services_catalog c ON c.id = s.service_id
    WHERE o.device_id = v_device AND c.service_code = 'CLEAN'
    ORDER BY s.performed_at LIMIT 1;

    BEGIN
        CALL sp_create_warranty_repair(v_device, v_client, v_master, 'ТЕСТ: сплив строк',
                                      NULL, v_expired_service, v_retry);
        ASSERT false, 'Прострочене звернення має відхилятися';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message LIKE 'Гарантія закінчилася%';
    END;
    ASSERT (SELECT count(*) = v_old_order_count FROM repair_orders), 'Помилка відкочує нове замовлення';

    -- Клієнт повернувся, гарантія чинна, заміна безкоштовна.
    CALL sp_create_warranty_repair(v_device, v_client, v_master, 'ТЕСТ: повторна поломка SSD',
                                  v_part_position, NULL, v_warranty_repair);
    ASSERT (SELECT is_warranty AND status = 'RECEIVED' AND original_repair_id = v_repair
                   AND repair_part_id = v_part_position AND claimed_qty = 1
            FROM v_repair_orders WHERE id = v_warranty_repair);
    ASSERT (SELECT (installed_qty, warranty_return_qty, warranty_return_pct) = (1, 1, 100.00)
            FROM v_parts_warranty_return_rate WHERE part_id = v_ssd), 'Звіт за гарантією';

    BEGIN
        CALL sp_create_warranty_repair(v_device, v_client, v_master, 'ТЕСТ: дублікат гарантії',
                                      v_part_position, NULL, v_retry);
        ASSERT false, 'Повторне звернення на ту саму позицію має відхилятися';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;
    ASSERT (SELECT count(*) = v_old_order_count + 1 FROM repair_orders);

    UPDATE parts_catalog SET list_price = list_price + 100, warranty_days = warranty_days + 10
    WHERE id = v_ssd;
    ASSERT (SELECT unit_price = v_old_price
                   AND warranty_until = (installed_at AT TIME ZONE 'Europe/Kyiv')::date + v_days
            FROM repair_parts WHERE id = v_part_position), 'Умови попереднього ремонту зафіксовано';

    CALL sp_receive_stock(v_ssd, 2, v_master);
    CALL sp_reserve_part(v_warranty_repair, v_ssd, 1, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations WHERE repair_id = v_warranty_repair;
    CALL sp_install_reserved_part(v_reservation, v_master);
    ASSERT (SELECT unit_price = 0 FROM repair_parts WHERE reservation_id = v_reservation);

    -- Перевіряємо обидва види повернень і весь рух залишків.
    CALL sp_return_part(v_reservation, v_master);
    ASSERT (SELECT state = 'RETURNED' FROM part_reservations WHERE id = v_reservation);
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (2, 0, 2)
            FROM v_warehouse_available_stock WHERE part_id = v_ssd);

    CALL sp_reserve_part(v_warranty_repair, v_ssd, 2, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations
    WHERE repair_id = v_warranty_repair AND state = 'ACTIVE';
    CALL sp_return_part(v_reservation, v_master);
    ASSERT (SELECT state = 'RELEASED' FROM part_reservations WHERE id = v_reservation);
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (2, 0, 2)
            FROM v_warehouse_available_stock WHERE part_id = v_ssd);
    ASSERT (SELECT count(*) = 2 FROM v_stock_movement_details
            WHERE repair_id = v_warranty_repair AND movement_type = 'RETURN');
    ASSERT (SELECT sum(qty) = 3 FROM v_stock_movement_details
            WHERE part_id = v_ssd AND movement_type = 'RECEIPT');
    ASSERT NOT EXISTS (SELECT FROM v_orders_waiting_parts WHERE part_id = v_ssd);

    CALL sp_create_warranty_repair(v_device, v_client, v_master, 'ТЕСТ: гарантія на роботу',
                                  NULL, v_service_position, v_service_repair);
    INSERT INTO repair_services (repair_id, service_id, master_id)
    VALUES (v_service_repair, v_service, v_master);
    ASSERT (SELECT is_warranty AND repair_service_id = v_service_position
            FROM v_repair_orders WHERE id = v_service_repair);
    ASSERT (SELECT unit_price = 0.00 FROM repair_services WHERE repair_id = v_service_repair);

    ASSERT (SELECT array_agg(event_type ORDER BY event_at, event_type) =
                   ARRAY['INTAKE', 'DIAGNOSIS', 'PART_INSTALLED', 'SERVICE', 'ISSUED']
            FROM v_device_full_history
            WHERE serial_number = 'SC-NB-001' AND repair_id = v_repair), 'Хронологія ремонту';
    ASSERT EXISTS (SELECT FROM v_device_full_history
                   WHERE repair_id = v_warranty_repair AND is_warranty AND event_type = 'PART_RETURNED');
END;
$$;

ROLLBACK;
\echo 'Наскрізний сценарій і перевірки обмежень пройдено.'
