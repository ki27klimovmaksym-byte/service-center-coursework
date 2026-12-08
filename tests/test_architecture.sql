\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    v_part bigint;
    v_master bigint;
    v_device bigint;
    v_client bigint;
    v_repair bigint;
    v_other bigint;
    v_claim bigint;
    v_reservation bigint;
    v_position bigint;
    v_service bigint;
    v_model bigint;
    v_updated boolean;
    v_message text;
BEGIN
    SELECT id INTO STRICT v_master FROM masters WHERE email = 'ivan@example.test';
    SELECT id, model_id INTO STRICT v_device, v_model FROM devices WHERE serial_number = 'SC-NB-001';
    SELECT id INTO STRICT v_client FROM clients WHERE phone = '+380500001001';
    SELECT id INTO STRICT v_service FROM services_catalog WHERE service_code = 'SSD-FIT';
    INSERT INTO parts_catalog (sku, part_name, list_price, warranty_days)
    VALUES ('TEST-FIFO', 'Тестовий контролер', 40, 30) RETURNING id INTO v_part;

    -- Навмисно спочатку заводимо новішу партію.
    CALL sp_receive_stock(v_part, 2, v_master, 'Постачальник B', 'FIFO-B',
        statement_timestamp() - interval '1 day', 15.00);
    CALL sp_receive_stock(v_part, 2, v_master, 'Постачальник A', 'FIFO-A',
        statement_timestamp() - interval '2 days', 10.00);
    CALL sp_create_repair_order(v_device, v_client, v_master, 'Помилка тестового контролера світлодіода', v_repair);
    CALL sp_patch_repair_order(v_repair, 'DIAGNOSIS', FALSE, NULL, 1, v_updated);
    ASSERT v_updated AND (SELECT row_version = 2 FROM repair_orders WHERE id = v_repair);
    CALL sp_patch_repair_order(v_repair, 'DIAGNOSIS', FALSE, NULL, 2, v_updated);
    ASSERT v_updated AND (SELECT row_version = 2 FROM repair_orders WHERE id = v_repair), 'Порожня зміна не збільшує версію';
    BEGIN
        CALL sp_patch_repair_order(v_repair, 'IN_REPAIR', FALSE, NULL, 1, v_updated);
        ASSERT FALSE, 'Застаріла версія має відхилятися';
    EXCEPTION WHEN SQLSTATE 'P1002' THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message = 'Дані замовлення були змінені іншим користувачем';
    END;

    INSERT INTO diagnostics (repair_id, master_id, findings)
    VALUES (v_repair, v_master, 'Помилка підсвітки: контролер світлодіода вийшов з ладу');
    CALL sp_reserve_part(v_repair, v_part, 3, v_master);
    ASSERT (SELECT sum(remaining_qty) = 4 FROM stock_batches WHERE part_id = v_part);
    SELECT id INTO STRICT v_reservation FROM part_reservations WHERE repair_id = v_repair;
    CALL sp_install_reserved_part(v_reservation, v_master);
    SELECT id INTO STRICT v_position FROM repair_parts WHERE reservation_id = v_reservation;
    ASSERT (SELECT actual_parts_cost = 35.00 FROM repair_parts WHERE id = v_position);
    ASSERT (SELECT array_agg(a.qty ORDER BY b.received_at, b.id) = ARRAY[2,1]
            FROM repair_part_batch_allocations a JOIN stock_batches b ON b.id = a.batch_id
            WHERE a.repair_part_id = v_position);
    ASSERT (SELECT array_agg(remaining_qty ORDER BY received_at, id) = ARRAY[0,1]
            FROM stock_batches WHERE part_id = v_part);

    -- Списання і повернення останньої одиниці мають змінити ту саму партію.
    CALL sp_create_repair_order(v_device, v_client, v_master, 'Тест повернення партії', v_other);
    CALL sp_reserve_part(v_other, v_part, 1, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations WHERE repair_id = v_other;
    CALL sp_install_reserved_part(v_reservation, v_master);
    ASSERT (SELECT remaining_qty = 0 FROM stock_batches WHERE part_id = v_part AND invoice_number = 'FIFO-B');
    CALL sp_return_part(v_reservation, v_master);
    ASSERT (SELECT remaining_qty = 1 FROM stock_batches WHERE part_id = v_part AND invoice_number = 'FIFO-B');
    ASSERT (SELECT (physical_qty,reserved_qty) = (1,0) FROM warehouse_stock WHERE part_id = v_part);

    INSERT INTO repair_services (repair_id, service_id, master_id, unit_price)
    VALUES (v_repair, v_service, v_master, 50.00);
    UPDATE repair_orders SET status = 'READY' WHERE id = v_repair;
    UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_repair;
    UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_repair;
    ASSERT (SELECT row_version = 4 FROM repair_orders WHERE id = v_repair);
    ASSERT (SELECT (revenue,parts_cost,net_margin) = (170,35,135)
            FROM v_repair_profitability WHERE repair_order_id = v_repair);
    ASSERT EXISTS (SELECT FROM v_repair_profitability p JOIN repair_orders o ON o.id = p.repair_order_id
                   WHERE o.complaint = 'ДЕМО ГАРАНТІЯ: встановлення двох модулів RAM'
                     AND p.parts_cost IS NULL AND p.net_margin IS NULL);

    CALL sp_create_warranty_repair(v_device, v_client, v_master, 'Повторна помилка світлодіода',
        v_position, NULL, v_claim, 1);
    ASSERT (SELECT installed_qty = 2 AND warranty_return_qty = 1 AND warranty_return_pct = 50
            FROM v_supplier_defect_rate WHERE part_id = v_part AND invoice_number = 'FIFO-A');
    ASSERT (SELECT installed_qty = 1 AND warranty_return_qty = 0 AND warranty_return_pct = 0
            FROM v_supplier_defect_rate WHERE part_id = v_part AND invoice_number = 'FIFO-B');
    UPDATE repair_orders SET status = 'CANCELLED' WHERE id = v_claim;
    ASSERT (SELECT warranty_return_qty = 0
            FROM v_supplier_defect_rate WHERE part_id = v_part AND invoice_number = 'FIFO-A');

    CALL sp_create_repair_order(v_device, v_client, v_master, 'Скасовано після списання деталі', v_other);
    CALL sp_reserve_part(v_other, v_part, 1, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations WHERE repair_id = v_other;
    CALL sp_install_reserved_part(v_reservation, v_master);
    UPDATE repair_orders SET status = 'CANCELLED' WHERE id = v_other;
    ASSERT (SELECT status = 'CANCELLED' AND (revenue,parts_cost,net_margin) = (0,15,-15)
            FROM v_repair_profitability WHERE repair_order_id = v_other);

    ASSERT EXISTS (SELECT FROM find_similar_repairs(v_model, 'світлодіода', 5)
                   WHERE repair_order_id = v_repair AND score > 0);
    ASSERT EXISTS (SELECT FROM find_similar_repairs(v_model, 'підсвітки', 5)
                   WHERE repair_order_id = v_repair AND findings LIKE 'Помилка підсвітки%');
    ASSERT EXISTS (SELECT FROM find_similar_repairs(v_model, 'світлодода', 5) WHERE repair_order_id = v_repair);
    ASSERT NOT EXISTS (SELECT FROM find_similar_repairs(v_model + 1000, 'підсвітки', 5));

    ASSERT begin_idempotent_request('reserve-part', 'sql-test', '{"request":1}') IS NULL;
    CALL finish_idempotent_request('reserve-part', 'sql-test', '{"id":12}');
    ASSERT begin_idempotent_request('reserve-part', 'sql-test', '{"request":1}') = '{"id":12}'::jsonb;
    BEGIN
        PERFORM begin_idempotent_request('reserve-part', 'sql-test', '{"request":2}');
        ASSERT FALSE, 'Інший запит з цим ключем має відхилятися';
    EXCEPTION WHEN SQLSTATE 'P1003' THEN
        NULL;
    END;
    BEGIN
        PERFORM begin_idempotent_request('reserve-part', 'sql-incomplete', '{"request":3}');
        SET CONSTRAINTS idempotency_response_required IMMEDIATE;
        ASSERT FALSE, 'Незавершений ключ не можна зафіксувати';
    EXCEPTION WHEN SQLSTATE 'P1003' THEN
        NULL;
    END;
    ASSERT NOT EXISTS (SELECT FROM idempotency_keys WHERE request_key = 'sql-incomplete');
END;
$$;

DO $$
DECLARE
    v_role text;
    v_table text;
BEGIN
    FOREACH v_role IN ARRAY ARRAY['app_receptionist', 'app_master', 'app_warehouse', 'app_readonly', 'app_gateway'] LOOP
        FOREACH v_table IN ARRAY ARRAY[
            'warehouse_stock', 'stock_batches', 'stock_movements', 'part_reservations',
            'repair_part_batch_allocations', 'estimate_versions', 'estimate_items',
            'repair_status_history', 'repair_assignment_history', 'idempotency_keys'
        ] LOOP
            ASSERT NOT has_table_privilege(v_role, v_table, 'INSERT,UPDATE,DELETE,TRUNCATE');
        END LOOP;
    END LOOP;
    ASSERT NOT has_function_privilege('app_master',
        'record_stock_receipt(bigint,integer,bigint,text,text,timestamptz,numeric)', 'EXECUTE');
    ASSERT NOT has_function_privilege('app_readonly', 'sp_install_reserved_part(bigint,bigint)', 'EXECUTE');
    ASSERT NOT (SELECT rolbypassrls OR rolsuper FROM pg_roles WHERE rolname = 'app_routine_owner');
END;
$$;

CREATE ROLE fifo_test_master_login NOLOGIN;
GRANT app_master TO fifo_test_master_login;
INSERT INTO app_master_identities (login_role, master_id)
SELECT 'fifo_test_master_login', id FROM masters WHERE email = 'ivan@example.test';

SET SESSION AUTHORIZATION fifo_test_master_login;
DO $$
DECLARE
    v_master bigint := session_master_id();
BEGIN
    ASSERT v_master IS NOT NULL AND EXISTS (SELECT FROM diagnostics WHERE master_id = v_master);
    ASSERT NOT EXISTS (SELECT FROM diagnostics WHERE master_id <> v_master);
    PERFORM set_config('service_center.master_id', (v_master + 1)::text, true);
    ASSERT NOT EXISTS (SELECT FROM diagnostics WHERE master_id <> v_master), 'RLS не довіряє змінним сесії';
    BEGIN
        UPDATE warehouse_stock SET physical_qty = physical_qty + 1;
        ASSERT FALSE, 'Пряма зміна складу заборонена';
    EXCEPTION WHEN SQLSTATE '42501' THEN
        NULL;
    END;
END;
$$;
RESET SESSION AUTHORIZATION;

ROLLBACK;
\echo 'Перевірено FIFO, собівартість, маржу, дефекти, row_version, ідемпотентність, RLS і пошук.'
