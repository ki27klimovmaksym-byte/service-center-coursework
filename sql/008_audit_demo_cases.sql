BEGIN;

-- Незавершену чернетку можна відредагувати. Захист збережених позицій
-- виконує estimate_items_before_write незалежно від джерела виклику.
CREATE PROCEDURE sp_update_estimate_item(
    p_estimate_id bigint, p_item_id bigint, p_quantity integer, p_unit_price numeric
)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_quantity IS NULL AND p_unit_price IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Укажіть кількість або ціну позиції';
    END IF;

    UPDATE estimate_items
    SET quantity = COALESCE(p_quantity, quantity), unit_price = COALESCE(p_unit_price, unit_price)
    WHERE id = p_item_id AND estimate_version_id = p_estimate_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Позицію % кошторису % не знайдено', p_item_id, p_estimate_id;
    END IF;
END;
$$;

DO $$
DECLARE
    v_demo repair_orders;
    v_order bigint;
    v_master bigint;
    v_part bigint;
    v_service bigint;
    v_reservation bigint;
    v_estimate bigint;
    v_items jsonb;
BEGIN
    SELECT id INTO STRICT v_master FROM masters WHERE email = 'ivan@example.test';
    SELECT * INTO STRICT v_demo FROM repair_orders WHERE complaint = 'ДЕМО LOCK A: заміна SSD';
    SELECT id INTO STRICT v_part FROM parts_catalog WHERE sku = 'SSD-980PRO-1TB';
    SELECT id INTO STRICT v_service FROM services_catalog WHERE service_code = 'SSD-FIT';

    -- Погоджена v2 збільшує кошторис після діагностики без витрачання останнього SSD.
    -- Для оновленої БД залишаємо версії, які вже створили для цього замовлення.
    IF v_demo.status NOT IN ('ISSUED', 'CANCELLED')
       AND NOT EXISTS (SELECT FROM estimate_versions WHERE repair_order_id = v_demo.id) THEN
        v_items := jsonb_build_array(
            jsonb_build_object('position_type', 'SERVICE', 'service_id', v_service,
                               'quantity', 1, 'unit_price', 550),
            jsonb_build_object('position_type', 'PART', 'part_id', v_part,
                               'quantity', 1, 'unit_price', 3799)
        );
        CALL sp_create_estimate_version(v_demo.id, v_master, 'Первинна оцінка заміни SSD', v_items, v_estimate);
        v_items := jsonb_set(v_items, '{0,unit_price}', '750');
        CALL sp_create_estimate_version(v_demo.id, v_master, 'Після діагностики додано перенесення даних',
                                        v_items, v_estimate);
        CALL sp_approve_estimate(v_estimate);
    END IF;

    -- Окрема видана позиція з двома одиницями для нового або часткового звернення.
    -- Використовуємо інший артикул, щоб зберегти останній Samsung для демо блокування.
    IF NOT EXISTS (SELECT FROM repair_orders WHERE complaint = 'ДЕМО ГАРАНТІЯ: встановлення двох модулів RAM') THEN
        SELECT id INTO STRICT v_part FROM parts_catalog WHERE sku = 'RAM-DDR4-8';

        INSERT INTO repair_orders (device_id, client_id, master_id, complaint)
        SELECT d.id, c.id, v_master, 'ДЕМО ГАРАНТІЯ: встановлення двох модулів RAM'
        FROM devices d, clients c
        WHERE d.serial_number = 'SC-NB-005' AND c.phone = '+380500001005'
        RETURNING id INTO STRICT v_order;

        IF (SELECT available_qty FROM v_warehouse_available_stock WHERE part_id = v_part) < 2 THEN
            CALL sp_receive_stock(v_part, 2, v_master);
        END IF;
        UPDATE repair_orders SET status = 'IN_REPAIR' WHERE id = v_order;
        CALL sp_reserve_part(v_order, v_part, 2, v_master);
        SELECT id INTO STRICT v_reservation FROM part_reservations
        WHERE repair_id = v_order AND part_id = v_part;
        CALL sp_install_reserved_part(v_reservation, v_master);
        UPDATE repair_orders SET status = 'READY' WHERE id = v_order;
        UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_order;
    END IF;
END;
$$;

COMMIT;
