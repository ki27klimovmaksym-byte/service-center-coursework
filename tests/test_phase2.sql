\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    v_order bigint;
    v_master bigint;
    v_other_master bigint;
    v_part bigint;
    v_service bigint;
    v_first bigint;
    v_second bigint;
    v_reservation bigint;
    v_items jsonb;
    v_first_approved_at timestamptz;
BEGIN
    SELECT id INTO STRICT v_master FROM masters WHERE email = 'ivan@example.test';
    SELECT id INTO STRICT v_other_master FROM masters WHERE email = 'maria@example.test';
    SELECT id INTO STRICT v_part FROM parts_catalog WHERE sku = 'SSD-980PRO-1TB';
    SELECT id INTO STRICT v_service FROM services_catalog WHERE service_code = 'SSD-FIT';

    ASSERT (SELECT COUNT(DISTINCT h.repair_order_id) >= 15
            FROM repair_status_history h JOIN repair_orders o ON o.id = h.repair_order_id
            WHERE h.is_backfilled AND h.new_status = 'ISSUED'
              AND o.closed_at < CURRENT_TIMESTAMP - interval '30 days');
    ASSERT (SELECT COUNT(DISTINCT repair_order_id) >= 15 FROM v_repair_stage_durations
            WHERE is_backfilled AND status = 'DIAGNOSIS' AND duration_minutes > 0 AND ended_at IS NOT NULL);
    ASSERT (SELECT COUNT(DISTINCT repair_order_id) >= 15 FROM repair_assignment_history WHERE is_backfilled);

    PERFORM set_config('service_center.actor_master_id', v_master::text, true);
    INSERT INTO repair_orders (device_id, client_id, master_id, complaint)
    SELECT d.id, c.id, v_master, 'ТЕСТ Етапу 2: кошторис і аудит'
    FROM devices d, clients c WHERE d.serial_number = 'SC-NB-001' AND c.phone = '+380500001001'
    RETURNING id INTO v_order;

    ASSERT (SELECT (old_status IS NULL AND new_status = 'RECEIVED' AND changed_by_master_id = v_master)
            FROM repair_status_history WHERE repair_order_id = v_order);
    ASSERT (SELECT (old_master_id IS NULL AND new_master_id = v_master AND changed_by_master_id = v_master)
            FROM repair_assignment_history WHERE repair_order_id = v_order);

    v_items := jsonb_build_array(
        jsonb_build_object('position_type', 'SERVICE', 'service_id', v_service, 'quantity', 2, 'unit_price', 125.25),
        jsonb_build_object('position_type', 'PART', 'part_id', v_part, 'quantity', 1)
    );
    UPDATE parts_catalog SET list_price = 2500.50 WHERE id = v_part;
    CALL sp_create_estimate_version(v_order, v_master, 'Первинна оцінка', v_items, v_first);
    CALL sp_approve_estimate(v_first);
    SELECT approved_at INTO v_first_approved_at FROM estimate_versions WHERE id = v_first;
    ASSERT v_first_approved_at IS NOT NULL;
    ASSERT (SELECT version_number = 1 AND is_approved AND
                   (total_services_amount, total_parts_amount, total_amount) = (250.50, 2500.50, 2751.00)
            FROM estimate_versions WHERE id = v_first);

    PERFORM set_config('service_center.actor_master_id', '', true);
    UPDATE repair_orders SET status = 'DIAGNOSIS', master_id = v_other_master WHERE id = v_order;
    UPDATE repair_orders SET master_id = v_other_master WHERE id = v_order;
    ASSERT (SELECT COUNT(*) = 2 FROM repair_assignment_history WHERE repair_order_id = v_order);
    ASSERT EXISTS (SELECT FROM repair_assignment_history WHERE repair_order_id = v_order
                   AND old_master_id = v_master AND new_master_id = v_other_master
                   AND changed_by_master_id IS NULL AND changed_by_role = session_user);
    ASSERT EXISTS (SELECT FROM repair_status_history WHERE repair_order_id = v_order
                   AND old_status = 'RECEIVED' AND new_status = 'DIAGNOSIS'
                   AND changed_by_master_id IS NULL AND changed_by_role = session_user);

    UPDATE parts_catalog SET list_price = list_price + 150.25 WHERE id = v_part;
    CALL sp_create_estimate_version(v_order, v_other_master, 'Деталі уточнено після діагностики', v_items, v_second);
    ASSERT (SELECT approved_version_id = v_first AND latest_version_id = v_second AND delta_amount = 150.25
            FROM v_repair_estimates_comparison WHERE repair_order_id = v_order);
    BEGIN
        UPDATE estimate_versions SET is_approved = TRUE, approved_at = clock_timestamp() WHERE id = v_second;
        ASSERT FALSE, 'Частковий індекс має блокувати два погодження';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;
    CALL sp_approve_estimate(v_second);
    CALL sp_approve_estimate(v_second);
    ASSERT (SELECT NOT is_approved AND approved_at = v_first_approved_at AND total_amount = 2751.00
            FROM estimate_versions WHERE id = v_first);
    ASSERT (SELECT version_number = 2 AND is_approved AND approved_at IS NOT NULL AND total_amount = 2901.25
            FROM estimate_versions WHERE id = v_second);
    ASSERT (SELECT COUNT(*) = 1 FROM estimate_versions WHERE repair_order_id = v_order AND is_approved);
    ASSERT (SELECT v1_id = v_first AND approved_version_id = v_second AND delta_amount = 150.25
            FROM v_repair_estimates_comparison WHERE repair_order_id = v_order);

    BEGIN
        UPDATE estimate_items SET unit_price = 0 WHERE estimate_version_id = v_first;
        ASSERT FALSE, 'Збережений кошторис має залишатися історичним знімком';
    EXCEPTION WHEN raise_exception THEN
        NULL;
    END;
    BEGIN
        UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_order;
        ASSERT FALSE, 'Діагностику не можна завершити прямим переходом до видачі';
    EXCEPTION WHEN SQLSTATE 'P1002' THEN
        NULL;
    END;

    UPDATE repair_orders SET status = 'WAITING_PARTS' WHERE id = v_order;
    CALL sp_reserve_part(v_order, v_part, 1, v_other_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations
    WHERE repair_id = v_order AND part_id = v_part;
    UPDATE repair_orders SET status = 'IN_REPAIR' WHERE id = v_order;
    UPDATE repair_orders SET status = 'READY' WHERE id = v_order;
    BEGIN
        UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_order;
        ASSERT FALSE, 'Видача з активним резервом має відхилятися';
    EXCEPTION WHEN raise_exception THEN
        NULL;
    END;

    PERFORM set_config('service_center.actor_master_id', v_master::text, true);
    CALL sp_release_reservation(v_reservation, 'Клієнт відмовився від запчастини');
    ASSERT (SELECT state = 'CANCELLED' AND closed_at IS NOT NULL FROM part_reservations WHERE id = v_reservation);
    ASSERT (SELECT (physical_qty, reserved_qty, available_qty) = (1, 0, 1)
            FROM v_warehouse_available_stock WHERE part_id = v_part);
    ASSERT (SELECT reason = 'Клієнт відмовився від запчастини' AND master_id = v_master
            FROM v_stock_movement_details WHERE reservation_id = v_reservation AND movement_type = 'RETURN');

    BEGIN
        CALL sp_release_reservation(v_reservation, 'Повторний виклик');
        ASSERT FALSE, 'Повторне зняття не має змінити залишок удруге';
    EXCEPTION WHEN raise_exception THEN
        NULL;
    END;
    UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_order;
    ASSERT (SELECT COUNT(*) = 6 FROM repair_status_history WHERE repair_order_id = v_order);
    ASSERT (SELECT array_agg(status ORDER BY started_at, history_id) =
                   ARRAY['RECEIVED', 'DIAGNOSIS', 'WAITING_PARTS', 'IN_REPAIR', 'READY']
                   AND bool_and(duration_minutes >= 0 AND ended_at >= started_at)
            FROM v_repair_stage_durations WHERE repair_order_id = v_order);
END;
$$;

ROLLBACK;
\echo 'Кошториси, аудит, SLA і зняття резерву перевірено.'
