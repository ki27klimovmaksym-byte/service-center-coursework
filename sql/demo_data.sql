BEGIN;

-- Synthetic intake records. The small curated SC-NB scenarios remain available for demonstrations.
CREATE TEMP TABLE coursework_cases ON COMMIT DROP AS
WITH catalogs AS (
    SELECT (SELECT array_agg(id ORDER BY id) FROM laptop_models) AS models,
           (SELECT array_agg(id ORDER BY id) FROM clients) AS customers,
           (SELECT array_agg(id ORDER BY id) FROM masters) AS technicians
)
SELECT 'MKP-' || upper(substr(md5('service-center-device-' || n), 1, 10)) AS serial_number,
       models[1 + n % cardinality(models)] AS model_id,
       customers[1 + (n / 3) % cardinality(customers)] AS client_id,
       technicians[1 + (n / 7) % cardinality(technicians)] AS master_id,
       CURRENT_DATE - (7 + n % 173) + make_time(9 + n % 8, (n * 17) % 60, 0) AS opened_at,
       n % 6 + 1 AS symptom
FROM generate_series(1, 1500) AS series(n)
CROSS JOIN catalogs;

CREATE TEMP TABLE coursework_orders ON COMMIT DROP AS
WITH added_devices AS (
    INSERT INTO devices (serial_number, model_id)
    SELECT serial_number, model_id FROM coursework_cases ORDER BY serial_number
    ON CONFLICT (serial_number) DO NOTHING
    RETURNING id, serial_number
), added_orders AS (
    INSERT INTO repair_orders (device_id, client_id, master_id, complaint, status, opened_at)
    SELECT d.id, c.client_id, c.master_id,
           (ARRAY['Вентилятор шумить під час відеодзвінка, корпус гарячий',
                 'Windows завантажується кілька хвилин і зависає після входу',
                 'Ноутбук вимикається при легкому русі кабелю живлення',
                 'Після виходу зі сну система періодично показує синій екран',
                 'Екран іноді мерехтить, зовнішній монітор працює стабільно',
                 'Акумулятор розряджається за пів години після заряджання'])[c.symptom],
           'RECEIVED', c.opened_at
    FROM coursework_cases c JOIN added_devices d USING (serial_number)
    RETURNING id, device_id, master_id, opened_at
)
SELECT o.*, c.symptom FROM added_orders o JOIN added_devices d ON d.id = o.device_id
JOIN coursework_cases c USING (serial_number);

INSERT INTO diagnostics (repair_id, master_id, findings, diagnosed_at)
SELECT id, master_id,
       (ARRAY['Радіатор забруднений, температура під навантаженням перевищує норму',
             'У журналі системи є помилки читання. Потрібна перевірка SMART',
             'Живлення переривається при русі штекера. Роз’єм потребує ремонту',
             'Тест пам’яті виявив нестабільність після холодного старту',
             'Зображення зникає при зміні кута кришки. Перевірити шлейф матриці',
             'Фактична місткість батареї нижча за половину номінальної'])[symptom],
       opened_at + interval '2 hours'
FROM coursework_orders WHERE symptom <> 6;

UPDATE repair_orders SET status = 'DIAGNOSIS'
WHERE id IN (SELECT id FROM coursework_orders WHERE symptom <> 6);

UPDATE repair_orders SET status = 'WAITING_PARTS'
WHERE id IN (SELECT id FROM coursework_orders WHERE symptom IN (3, 5));

UPDATE repair_orders SET status = 'IN_REPAIR'
WHERE id IN (SELECT id FROM coursework_orders WHERE symptom IN (1, 2, 4));

INSERT INTO repair_services (repair_id, service_id, master_id, performed_at, unit_price)
SELECT o.id, s.id, o.master_id, o.opened_at + interval '1 day', s.list_price
FROM coursework_orders o
JOIN services_catalog s ON s.service_code = CASE o.symptom WHEN 1 THEN 'CLEAN'
                                                          WHEN 2 THEN 'OS' WHEN 4 THEN 'RAM-TEST' END;

UPDATE repair_orders SET status = 'READY'
WHERE id IN (SELECT id FROM coursework_orders WHERE symptom IN (1, 2));

UPDATE repair_orders r SET status = 'ISSUED', closed_at = o.opened_at + interval '2 days'
FROM coursework_orders o WHERE r.id = o.id AND o.symptom = 1;

-- Date the generated historical events consistently with the recorded work.
UPDATE repair_status_history h SET changed_at = o.opened_at + event.elapsed, is_backfilled = true
FROM coursework_orders o
CROSS JOIN (VALUES ('DIAGNOSIS', interval '2 hours'), ('WAITING_PARTS', interval '3 hours'),
                   ('IN_REPAIR', interval '5 hours'), ('READY', interval '1 day 3 hours'),
                   ('ISSUED', interval '2 days')) event(status, elapsed)
WHERE h.repair_order_id = o.id AND h.new_status = event.status;

COMMIT;
