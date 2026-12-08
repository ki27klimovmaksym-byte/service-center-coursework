BEGIN;

CREATE VIEW v_repair_orders AS
SELECT o.*, w.repair_id IS NOT NULL AS is_warranty,
       COALESCE(original_part.repair_id, original_service.repair_id) AS original_repair_id,
       w.repair_part_id, w.repair_service_id, w.claimed_qty
FROM repair_orders o
LEFT JOIN warranty_claims w ON w.repair_id = o.id
LEFT JOIN repair_parts p ON p.id = w.repair_part_id
LEFT JOIN part_reservations original_part ON original_part.id = p.reservation_id
LEFT JOIN repair_services original_service ON original_service.id = w.repair_service_id;

-- Події в окремих рядках усувають перемноження робіт, діагностик і деталей.
CREATE VIEW v_device_full_history AS
SELECT d.serial_number, o.device_id, o.id AS repair_id, o.status, o.is_warranty,
       e.event_type, e.event_id, e.event_at, e.description, e.master_id,
       e.qty, e.unit_price, e.warranty_until
FROM v_repair_orders o
JOIN devices d ON d.id = o.device_id
JOIN (
    SELECT id AS repair_id, 'INTAKE' AS event_type, id AS event_id, opened_at AS event_at,
           complaint AS description, master_id, NULL::integer AS qty,
           NULL::numeric(12, 2) AS unit_price, NULL::date AS warranty_until
    FROM repair_orders
    UNION ALL
    SELECT id, status, id, closed_at, complaint, master_id, NULL, NULL, NULL
    FROM repair_orders WHERE closed_at IS NOT NULL
    UNION ALL
    SELECT repair_id, 'DIAGNOSIS', id, diagnosed_at, findings, master_id, NULL, NULL, NULL
    FROM diagnostics
    UNION ALL
    SELECT s.repair_id, 'SERVICE', s.id, s.performed_at, c.service_name, s.master_id,
           1, s.unit_price,
           CASE WHEN s.warranty_days > 0
                THEN (s.performed_at AT TIME ZONE 'Europe/Kyiv')::date + s.warranty_days END
    FROM repair_services s
    JOIN services_catalog c ON c.id = s.service_id
    UNION ALL
    SELECT r.repair_id, 'PART_INSTALLED', p.id, p.installed_at, c.part_name, m.master_id,
           r.qty, p.unit_price, p.warranty_until
    FROM repair_parts p
    JOIN part_reservations r ON r.id = p.reservation_id
    JOIN parts_catalog c ON c.id = r.part_id
    JOIN stock_movements m ON m.reservation_id = r.id AND m.movement_type = 'WRITE_OFF'
    UNION ALL
    SELECT r.repair_id, 'PART_RETURNED', p.id, m.moved_at, c.part_name, m.master_id,
           r.qty, NULL, NULL
    FROM repair_parts p
    JOIN part_reservations r ON r.id = p.reservation_id
    JOIN parts_catalog c ON c.id = r.part_id
    JOIN stock_movements m ON m.reservation_id = r.id AND m.movement_type = 'RETURN'
) e ON e.repair_id = o.id;

CREATE VIEW v_warehouse_available_stock AS
SELECT p.id AS part_id, p.sku, p.part_name,
       COALESCE(s.physical_qty, 0) AS physical_qty,
       COALESCE(s.reserved_qty, 0) AS reserved_qty,
       COALESCE(s.physical_qty - s.reserved_qty, 0) AS available_qty
FROM parts_catalog p
LEFT JOIN warehouse_stock s ON s.part_id = p.id;

CREATE VIEW v_orders_waiting_parts AS
WITH allocated AS (
    SELECT repair_id, part_id, sum(qty) AS allocated_qty
    FROM part_reservations
    WHERE state IN ('ACTIVE', 'INSTALLED')
    GROUP BY repair_id, part_id
)
SELECT o.id AS repair_id, d.serial_number, o.opened_at, n.part_id, s.sku, s.part_name,
       n.needed_qty, COALESCE(a.allocated_qty, 0) AS allocated_qty, s.available_qty,
       n.needed_qty - COALESCE(a.allocated_qty, 0) - s.available_qty AS shortage_qty
FROM repair_orders o
JOIN devices d ON d.id = o.device_id
JOIN repair_part_needs n ON n.repair_id = o.id
JOIN v_warehouse_available_stock s ON s.part_id = n.part_id
LEFT JOIN allocated a ON a.repair_id = n.repair_id AND a.part_id = n.part_id
WHERE o.status = 'WAITING_PARTS'
  AND n.needed_qty > COALESCE(a.allocated_qty, 0) + s.available_qty;

-- Частка в одиницях для виданих ремонтів. Скасовані звернення не враховуються.
CREATE VIEW v_parts_warranty_return_rate AS
WITH issued_installations AS (
    SELECT r.part_id, r.qty, p.id AS repair_part_id
    FROM repair_parts p
    JOIN part_reservations r ON r.id = p.reservation_id
    JOIN repair_orders o ON o.id = r.repair_id
    WHERE r.state = 'INSTALLED' AND o.status = 'ISSUED'
),
counts AS (
    SELECT i.part_id, SUM(i.qty) AS installed_qty,
           SUM(w.claimed_qty) FILTER (WHERE claim.status <> 'CANCELLED') AS returned_qty
    FROM issued_installations i
    LEFT JOIN warranty_claims w ON w.repair_part_id = i.repair_part_id
    LEFT JOIN repair_orders claim ON claim.id = w.repair_id
    GROUP BY i.part_id
)
SELECT p.id AS part_id, p.sku, p.part_name, COALESCE(c.installed_qty, 0) AS installed_qty,
       COALESCE(c.returned_qty, 0) AS warranty_return_qty,
       ROUND(100.0 * COALESCE(c.returned_qty, 0) / NULLIF(c.installed_qty, 0), 2)
           AS warranty_return_pct
FROM parts_catalog p
LEFT JOIN counts c ON c.part_id = p.id;

-- Перегляд журналу з артикулом, замовленням і кількістю кожної операції.
CREATE VIEW v_stock_movement_details AS
SELECT m.id, m.movement_type, COALESCE(m.received_part_id, r.part_id) AS part_id,
       r.repair_id, m.reservation_id, COALESCE(m.received_qty, r.qty) AS qty,
       m.master_id, m.moved_at
FROM stock_movements m
LEFT JOIN part_reservations r ON r.id = m.reservation_id;

COMMIT;
