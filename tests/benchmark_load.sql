\set ON_ERROR_STOP on
\timing on
BEGIN;
SET LOCAL jit = off;

\echo 'Генеруємо 15 000 ремонтів і 60 000 рухів у тимчасовому середовищі.'
CREATE TEMP TABLE bench_refs ON COMMIT DROP AS
SELECT (SELECT id FROM clients ORDER BY id LIMIT 1) AS client_id,
       (SELECT id FROM masters ORDER BY id LIMIT 1) AS master_id,
       (SELECT id FROM laptop_models ORDER BY id LIMIT 1) AS model_id,
       (SELECT id FROM services_catalog ORDER BY id LIMIT 1) AS service_id;

WITH added AS (
    INSERT INTO parts_catalog (sku, part_name, list_price, warranty_days)
    VALUES ('BENCH-FIFO', 'Тестова плата дисплея', 45, 90)
    RETURNING id
)
INSERT INTO warehouse_stock (part_id, physical_qty)
SELECT id, 15000 FROM added;

INSERT INTO devices (serial_number, model_id)
SELECT 'BENCH-' || lpad(i::text, 5, '0'), model_id FROM generate_series(1, 15000) g(i), bench_refs;

INSERT INTO repair_orders (device_id, client_id, master_id, complaint, status, opened_at)
SELECT d.id, x.client_id, x.master_id,
       CASE WHEN right(d.serial_number, 3) = '000' THEN 'Підсвітка мерехтить після запуску'
            ELSE (ARRAY['Акумулятор не заряджається', 'Клавіатура пропускає натискання',
                        'Вентилятор працює надто голосно', 'Повільне завантаження'])
                 [1 + (d.id % 4)::integer] END,
       'IN_REPAIR', CURRENT_TIMESTAMP - interval '100 days'
FROM devices d CROSS JOIN bench_refs x WHERE d.serial_number LIKE 'BENCH-%';

CREATE TEMP TABLE bench_orders ON COMMIT DROP AS
SELECT row_number() OVER (ORDER BY o.id) AS item_no, o.id
FROM repair_orders o JOIN devices d ON d.id = o.device_id WHERE d.serial_number LIKE 'BENCH-%';

INSERT INTO diagnostics (repair_id, master_id, findings, diagnosed_at)
SELECT o.id, x.master_id,
       CASE WHEN o.item_no % 1000 = 0 THEN 'Підсвітка мерехтить через помилку контролера'
            ELSE 'Виконано діагностику живлення й перевірено навантаження' END,
       CURRENT_TIMESTAMP - interval '90 days'
FROM bench_orders o CROSS JOIN bench_refs x;

INSERT INTO repair_services (repair_id, service_id, master_id, performed_at, unit_price)
SELECT o.id, x.service_id, x.master_id, CURRENT_TIMESTAMP - interval '60 days', 100.00
FROM bench_orders o CROSS JOIN bench_refs x;

WITH receipts AS (
    INSERT INTO stock_movements (movement_type, master_id, received_part_id, received_qty, moved_at)
    SELECT 'RECEIPT', x.master_id, p.id, 1, CURRENT_TIMESTAMP - interval '110 days' + i * interval '1 second'
    FROM generate_series(1, 30000) g(i) CROSS JOIN bench_refs x
    CROSS JOIN parts_catalog p WHERE p.sku = 'BENCH-FIFO'
    RETURNING id, received_part_id, moved_at
), numbered AS (
    SELECT r.*, row_number() OVER (ORDER BY moved_at, id) AS item_no FROM receipts r
)
INSERT INTO stock_batches (
    part_id, supplier, invoice_number, received_at, initial_qty, remaining_qty, purchase_cost, receipt_movement_id
)
SELECT received_part_id, 'Постачальник ' || (item_no % 8 + 1), 'BENCH-' || item_no, moved_at,
       1, CASE WHEN item_no <= 15000 THEN 0 ELSE 1 END, 20 + item_no % 5, id
FROM numbered;

CREATE TEMP TABLE bench_allocations ON COMMIT DROP AS
WITH reservations AS (
    INSERT INTO part_reservations (repair_id, part_id, qty, state, reserved_at, closed_at)
    SELECT o.id, p.id, 1, 'INSTALLED', CURRENT_TIMESTAMP - interval '65 days',
           CURRENT_TIMESTAMP - interval '59 days'
    FROM bench_orders o CROSS JOIN parts_catalog p WHERE p.sku = 'BENCH-FIFO'
    RETURNING id, repair_id, reserved_at, closed_at
), positions AS (
    INSERT INTO repair_parts (reservation_id, installed_at, unit_price, warranty_until, actual_parts_cost)
    SELECT r.id, r.closed_at, 45, CURRENT_DATE + 31, b.purchase_cost
    FROM reservations r JOIN bench_orders o ON o.id = r.repair_id
    JOIN stock_batches b ON b.invoice_number = 'BENCH-' || o.item_no
    RETURNING id, reservation_id
)
SELECT p.id AS repair_part_id, b.id AS batch_id, r.id AS reservation_id, r.repair_id,
       r.reserved_at, r.closed_at
FROM positions p JOIN reservations r ON r.id = p.reservation_id
JOIN bench_orders o ON o.id = r.repair_id
JOIN stock_batches b ON b.invoice_number = 'BENCH-' || o.item_no;

INSERT INTO repair_part_batch_allocations (repair_part_id, batch_id, qty)
SELECT repair_part_id, batch_id, 1 FROM bench_allocations;

INSERT INTO stock_movements (movement_type, master_id, reservation_id, moved_at)
SELECT v.kind, x.master_id, a.reservation_id,
       CASE WHEN v.kind = 'RESERVATION' THEN a.reserved_at ELSE a.closed_at END
FROM bench_allocations a CROSS JOIN bench_refs x
CROSS JOIN (VALUES ('RESERVATION'), ('WRITE_OFF')) v(kind);

UPDATE repair_orders SET status = 'READY' WHERE id IN (SELECT id FROM bench_orders);
UPDATE repair_orders o SET status = 'ISSUED',
    closed_at = CURRENT_TIMESTAMP - interval '45 days' + (b.item_no % 45) * interval '1 day'
FROM bench_orders b WHERE o.id = b.id;

DO $$
DECLARE
    v_case record;
    v_claim bigint;
BEGIN
    FOR v_case IN
        SELECT o.device_id, o.client_id, o.master_id, a.repair_part_id
        FROM bench_allocations a JOIN bench_orders b ON b.id = a.repair_id
        JOIN repair_orders o ON o.id = a.repair_id
        WHERE b.item_no % 100 = 0
    LOOP
        CALL sp_create_warranty_repair(v_case.device_id, v_case.client_id, v_case.master_id,
            'BENCH: гарантійне звернення', v_case.repair_part_id, NULL, v_claim);
    END LOOP;
END;
$$;

-- Виводимо записи з pending list перед вимірюванням усталеного стану індексів.
SELECT relname, gin_clean_pending_list(oid) AS flushed_pages
FROM pg_class WHERE relname IN ('devices_serial_trgm_idx', 'repair_orders_complaint_search_idx',
    'repair_orders_complaint_trgm_idx', 'diagnostics_findings_search_idx', 'diagnostics_findings_trgm_idx')
ORDER BY relname;
ANALYZE devices;
ANALYZE repair_orders;
ANALYZE diagnostics;
ANALYZE repair_services;
ANALYZE part_reservations;
ANALYZE repair_parts;
ANALYZE repair_part_batch_allocations;
ANALYZE stock_batches;
ANALYZE stock_movements;
ANALYZE repair_status_history;
ANALYZE warranty_claims;

SELECT model_id AS bench_model FROM bench_refs \gset
SELECT max(id) AS bench_repair FROM bench_orders \gset

SELECT (SELECT count(*) FROM bench_orders) AS benchmark_repairs,
       (SELECT count(*) FROM stock_movements m
        WHERE m.received_part_id = p.id OR m.reservation_id IN (SELECT reservation_id FROM bench_allocations))
           AS benchmark_stock_movements,
       (SELECT count(*) FROM repair_orders WHERE complaint = 'BENCH: гарантійне звернення') AS benchmark_claims
FROM parts_catalog p WHERE p.sku = 'BENCH-FIFO';

\echo 'EXPLAIN 1. Серійний номер (точний).'
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, o.status FROM devices d JOIN repair_orders o ON o.device_id = d.id
WHERE d.serial_number = 'BENCH-14999';

\echo 'EXPLAIN 2. Серійний номер (фрагмент без урахування регістру).'
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, o.status FROM devices d JOIN repair_orders o ON o.device_id = d.id
WHERE d.serial_number ILIKE '%bench-1499%';

\echo 'EXPLAIN 3. Прибутковість за останні сім днів.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM v_repair_profitability WHERE closed_at >= CURRENT_TIMESTAMP - interval '7 days'
ORDER BY closed_at DESC, repair_order_id LIMIT 200;

\echo 'EXPLAIN 4. Агрегована частка гарантій за постачальником.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT supplier, SUM(warranty_return_qty), SUM(installed_qty),
    ROUND(100.0 * SUM(warranty_return_qty) / NULLIF(SUM(installed_qty), 0), 2)
FROM v_supplier_defect_rate GROUP BY supplier ORDER BY supplier;

\echo 'EXPLAIN 5. Повнотекстовий і триграмний пошук діагностик.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM find_similar_repairs(:bench_model, 'підсвітка мерехтить', 10);

\echo 'EXPLAIN 6. SLA для окремого ремонту.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM v_repair_stage_durations WHERE repair_order_id = :bench_repair
ORDER BY started_at, history_id;

ROLLBACK;
