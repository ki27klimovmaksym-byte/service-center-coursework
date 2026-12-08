BEGIN;

-- Усі особи, серійні номери та звернення в цьому наборі демонстраційні.
INSERT INTO clients (full_name, phone) VALUES
    ('Олена Бондар', '+380500001001'), ('Тарас Коваленко', '+380500001002'),
    ('Ірина Мельник', '+380500001003'), ('Андрій Шевченко', '+380500001004'),
    ('Юлія Савчук', '+380500001005'), ('Богдан Романюк', '+380500001006'),
    ('Наталія Іваненко', '+380500001007'), ('Роман Лисенко', '+380500001008');

INSERT INTO laptop_models (manufacturer, model_code, display_name) VALUES
    ('Lenovo', '20W0', 'ThinkPad T14 Gen 2'), ('Dell', 'LAT5420', 'Latitude 5420'),
    ('ASUS', 'UX3402', 'Zenbook 14'), ('HP', '840G8', 'EliteBook 840 G8'),
    ('Acer', 'A515-56', 'Aspire 5');

INSERT INTO devices (serial_number, model_id)
SELECT 'SC-NB-' || LPAD(n::text, 3, '0'), (n - 1) % 5 + 1
FROM generate_series(1, 10) AS s(n)
ORDER BY n;

INSERT INTO masters (full_name, email) VALUES
    ('Іван Петренко', 'ivan@example.test'), ('Марія Кравець', 'maria@example.test'),
    ('Остап Гнатюк', 'ostap@example.test');

INSERT INTO services_catalog (service_code, service_name, list_price, warranty_days) VALUES
    ('CLEAN', 'Чищення системи охолодження', 650.00, 30),
    ('OS', 'Встановлення операційної системи', 800.00, 30),
    ('SSD-FIT', 'Заміна SSD і перевірка SMART', 550.00, 90),
    ('CONN', 'Відновлення роз’єму живлення', 1100.00, 90),
    ('RAM-TEST', 'Діагностика оперативної пам’яті', 400.00, 0);

INSERT INTO parts_catalog (sku, part_name, list_price, warranty_days) VALUES
    ('SSD-980PRO-1TB', 'Samsung 980 PRO 1TB', 3799.00, 365),
    ('SSD-SN570-500', 'WD Blue SN570 500GB', 1899.00, 365),
    ('SSD-MX500-1TB', 'Crucial MX500 1TB', 3099.00, 365),
    ('RAM-DDR4-8', 'Kingston DDR4 SO-DIMM 8GB', 879.00, 365),
    ('RAM-DDR4-16', 'Crucial DDR4 SO-DIMM 16GB', 1599.00, 365),
    ('FAN-T14', 'Вентилятор Lenovo ThinkPad T14', 850.00, 90),
    ('BAT-5420', 'Акумулятор Dell Latitude 5420', 2390.00, 180),
    ('KEY-840G8', 'Клавіатура HP EliteBook 840 G8', 1450.00, 90),
    ('DC-A515', 'Роз’єм живлення Acer Aspire 5', 320.00, 90),
    ('LCD-UX3402', 'Матриця ASUS Zenbook UX3402', 5990.00, 180),
    ('PASTE-MX4', 'Термопаста Arctic MX-4', 169.00, 0),
    ('WiFi-AX210', 'Модуль Intel AX210', 849.00, 180);

DO $$
DECLARE
    v_part parts_catalog%ROWTYPE;
    v_order_id bigint;
    v_master_id bigint;
    v_i integer;
    v_reservation_id bigint;
    v_part_id bigint;
    v_new_order bigint;
BEGIN
    FOR v_part IN SELECT * FROM parts_catalog WHERE sku <> 'LCD-UX3402' ORDER BY id LOOP
        CALL sp_receive_stock(v_part.id,
            CASE WHEN v_part.sku = 'SSD-980PRO-1TB' THEN 1 ELSE 3 END, 1::bigint);
    END LOOP;

    FOR v_i IN 1..15 LOOP
        v_master_id := (v_i - 1) % 3 + 1;
        INSERT INTO repair_orders (device_id, client_id, master_id, complaint, opened_at)
        VALUES ((v_i - 1) % 10 + 1, ((v_i - 1) % 10) % 8 + 1, v_master_id,
                (ARRAY['Перегрів під навантаженням', 'Повільне завантаження системи',
                       'Систему не завантажено', 'Не заряджається', 'Випадкові перезавантаження'])
                    [(v_i - 1) % 5 + 1],
                CURRENT_TIMESTAMP - make_interval(days => 120 + v_i))
        RETURNING id INTO v_order_id;

        INSERT INTO diagnostics (repair_id, master_id, findings, diagnosed_at)
        VALUES (v_order_id, v_master_id,
                (ARRAY['Є пил на радіаторі, термоінтерфейс висох', 'Пошкоджені системні файли',
                       'Після перепідключення накопичувач пройшов перевірку SMART',
                       'Розхитаний роз’єм живлення', 'Помилки читання в тесті пам’яті'])
                    [(v_i - 1) % 5 + 1],
                CURRENT_TIMESTAMP - make_interval(days => 120 + v_i) + interval '2 hours');

        INSERT INTO repair_services (repair_id, service_id, master_id, performed_at)
        VALUES (v_order_id, (v_i - 1) % 5 + 1, v_master_id,
                CURRENT_TIMESTAMP - make_interval(days => 119 + v_i));

        UPDATE repair_orders
        SET status = 'ISSUED', closed_at = opened_at + interval '2 days'
        WHERE id = v_order_id;
    END LOOP;

    -- Свіжа заміна іншого SSD дає початкові рядки для гарантійного звіту.
    INSERT INTO repair_orders (device_id, client_id, master_id, complaint)
    VALUES (3, 3, 1, 'Накопичувач WD не визначається')
    RETURNING id INTO v_order_id;

    SELECT id INTO STRICT v_part_id FROM parts_catalog WHERE sku = 'SSD-SN570-500';
    CALL sp_reserve_part(v_order_id, v_part_id, 1, 1::bigint);
    SELECT id INTO STRICT v_reservation_id FROM part_reservations WHERE repair_id = v_order_id;
    CALL sp_install_reserved_part(v_reservation_id, 1::bigint);
    UPDATE repair_orders SET status = 'ISSUED' WHERE id = v_order_id;

    SELECT id INTO STRICT v_part_id FROM repair_parts WHERE reservation_id = v_reservation_id;
    CALL sp_create_warranty_repair(3::bigint, 3::bigint, 1::bigint,
        'Після заміни накопичувач WD періодично зникає', v_part_id, NULL, v_new_order);

    -- Два різні відкриті замовлення для демонстрації конкуренції за останній SSD.
    INSERT INTO repair_orders (device_id, client_id, master_id, complaint, status) VALUES
        (1, 1, 1, 'ДЕМО LOCK A: заміна SSD', 'IN_REPAIR'),
        (2, 2, 2, 'ДЕМО LOCK B: очікування SSD', 'WAITING_PARTS'),
        (4, 4, 3, 'Тріщина матриці після падіння', 'WAITING_PARTS');

    INSERT INTO repair_part_needs (repair_id, part_id, needed_qty)
    SELECT o.id, p.id, 1
    FROM repair_orders o
    JOIN parts_catalog p ON p.sku = CASE
        WHEN o.complaint = 'ДЕМО LOCK B: очікування SSD' THEN 'SSD-980PRO-1TB'
        ELSE 'LCD-UX3402'
    END
    WHERE o.complaint IN ('ДЕМО LOCK B: очікування SSD', 'Тріщина матриці після падіння');
END;
$$;

COMMIT;
