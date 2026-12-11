-- Виконуйте по одному блоку. Негативні приклади повертають контрольовану помилку.
-- 1. Обсяг даних для перевірки.
SELECT count(*) AS repairs, count(*) FILTER (WHERE status = 'ISSUED') AS issued
FROM repair_orders;

-- 2. З-1. Тривалість етапів за LEAD() і місце серед етапів того ж ремонту.
SELECT repair_order_id, stage, duration_hours,
       dense_rank() OVER (PARTITION BY repair_order_id ORDER BY duration_minutes DESC) AS duration_rank
FROM v_repair_stage_durations
WHERE repair_order_id = (SELECT id FROM repair_orders WHERE status = 'ISSUED' ORDER BY id DESC LIMIT 1)
ORDER BY started_at, history_id;

-- 3. БП-1. Перехід RECEIVED → ISSUED має відхилити тригер (P0001).
-- WHERE знаходить рівно одне відкрите замовлення. ROLLBACK працює і після очікуваного ERROR.
BEGIN;
UPDATE repair_orders SET status = 'ISSUED'
WHERE id = (SELECT id FROM repair_orders WHERE status = 'RECEIVED' ORDER BY id LIMIT 1);
ROLLBACK;

-- 4. БП-2. Дубль серійного номера має відхилити UNIQUE (23505).
BEGIN;
INSERT INTO devices (serial_number, model_id)
SELECT serial_number, model_id FROM devices ORDER BY id LIMIT 1;
ROLLBACK;

-- 5а. Виконайте під teacher_ro. Має повернути три рядки.
SELECT id, status, opened_at FROM repair_orders ORDER BY id LIMIT 3;

-- 5б. Виконайте під teacher_ro. Має бути insufficient_privilege (42501).
BEGIN;
INSERT INTO clients (full_name, phone) VALUES ('Перевірка дозволів', '0000000000');
ROLLBACK;

-- 6. Теорія. В одному клієнта кілька ремонтів, а контакт зберігається в одному рядку.
-- У плоскому журналі діє repair_id → client_id → phone. JOIN відновлює потрібний вигляд.
SELECT c.id AS client_id, c.phone, count(*) AS repair_count
FROM clients c JOIN repair_orders r ON r.client_id = c.id
GROUP BY c.id, c.phone HAVING count(*) > 1
ORDER BY repair_count DESC, client_id LIMIT 5;
