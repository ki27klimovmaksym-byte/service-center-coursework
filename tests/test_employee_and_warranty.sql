\set ON_ERROR_STOP on
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
    v_device bigint;
    v_client bigint;
    v_master bigint;
    v_part bigint;
    v_old_batch bigint;
    v_new_batch bigint;
    v_order bigint;
    v_reservation bigint;
    v_installed bigint;
    v_claim bigint;
    v_updated boolean;
    v_orders_before bigint;
    v_message text;
BEGIN
    SELECT id INTO STRICT v_device FROM devices WHERE serial_number = 'SC-NB-001';
    SELECT id INTO STRICT v_client FROM clients WHERE phone = '+380500001001';
    SELECT id INTO STRICT v_master FROM masters WHERE email = 'ivan@example.test';
    SELECT id INTO STRICT v_part FROM parts_catalog WHERE sku = 'LCD-UX3402';

    CALL sp_receive_stock(v_part, 2, v_master, 'SQL batch', 'SQL-EARLY', now() - interval '1 day', 10);
    CALL sp_receive_stock(v_part, 1, v_master, 'SQL batch', 'SQL-LATE', now(), 20);
    SELECT id INTO STRICT v_old_batch FROM stock_batches WHERE invoice_number = 'SQL-EARLY';
    SELECT id INTO STRICT v_new_batch FROM stock_batches WHERE invoice_number = 'SQL-LATE';
    CALL sp_create_repair_order(v_device, v_client, v_master, 'Тест підтвердження гарантійної партії', v_order);
    BEGIN
        CALL sp_patch_repair_order(v_order, 'IN_REPAIR', FALSE, NULL, NULL, v_updated);
        ASSERT FALSE, 'Версія обов’язкова і на рівні збереженої процедури';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;
    CALL sp_patch_repair_order(v_order, 'IN_REPAIR', FALSE, NULL, 1, v_updated);
    CALL sp_reserve_part(v_order, v_part, 3, v_master);
    SELECT id INTO STRICT v_reservation FROM part_reservations WHERE repair_id = v_order;
    CALL sp_install_reserved_part(v_reservation, v_master);
    SELECT id INTO STRICT v_installed FROM repair_parts WHERE reservation_id = v_reservation;
    CALL sp_patch_repair_order(v_order, 'READY', FALSE, NULL, 2, v_updated);
    CALL sp_patch_repair_order(v_order, 'ISSUED', FALSE, NULL, 3, v_updated);

    SELECT COUNT(*) INTO v_orders_before FROM repair_orders;
    BEGIN
        CALL sp_create_warranty_repair_attributed(v_device, v_client, v_master, 'Неповна сума партій',
            v_installed, NULL, 2, jsonb_build_array(jsonb_build_object('batch_id', v_new_batch, 'qty', 1)), v_claim);
        SET CONSTRAINTS warranty_batch_total IMMEDIATE;
        ASSERT FALSE, 'Неповне підтвердження не має фіксуватися';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        ASSERT v_message = 'Сума кількостей з партій має дорівнювати гарантійній кількості';
    END;
    ASSERT (SELECT COUNT(*) = v_orders_before FROM repair_orders);

    CALL sp_create_warranty_repair_attributed(v_device, v_client, v_master, 'Підтверджені дві партії',
        v_installed, NULL, 2, jsonb_build_array(
            jsonb_build_object('batch_id', v_new_batch, 'qty', 1),
            jsonb_build_object('batch_id', v_old_batch, 'qty', 1)
        ), v_claim);
    SET CONSTRAINTS warranty_batch_total IMMEDIATE;
    ASSERT (SELECT sum(qty) = 2 FROM warranty_claim_batch_allocations WHERE repair_id = v_claim);
    ASSERT (SELECT row_version = 1 FROM repair_orders WHERE id = v_claim);
    ASSERT (SELECT (confirmed_return_qty, inferred_return_qty) = (1, 0)
            FROM v_supplier_defect_rate WHERE batch_id = v_new_batch);
    ASSERT (SELECT (confirmed_return_qty, inferred_return_qty) = (1, 0)
            FROM v_supplier_defect_rate WHERE batch_id = v_old_batch);
    BEGIN
        UPDATE warranty_claim_batch_allocations SET qty = 2 WHERE repair_id = v_claim AND batch_id = v_new_batch;
        ASSERT FALSE, 'Підтверджене джерело має лишатися зафіксованим';
    EXCEPTION WHEN raise_exception THEN
        NULL;
    END;
    ASSERT NOT has_table_privilege('app_gateway', 'api_employees', 'SELECT,INSERT,UPDATE,DELETE');
    ASSERT has_function_privilege('app_gateway', 'lookup_api_employee(text)', 'EXECUTE');
END;
$$;

ROLLBACK;
\echo 'Перевірено обов’язкову версію, цілісність підтверджених партій і права облікових записів.'
