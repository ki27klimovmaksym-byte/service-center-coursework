BEGIN;

-- У скасованому замовленні виручка нульова. Якщо деталі лишилися
-- списаними, їхня собівартість залишається витратою.
CREATE OR REPLACE VIEW v_repair_profitability AS
SELECT o.id AS repair_order_id, o.closed_at, s.amount AS service_revenue, p.revenue AS part_revenue,
       s.amount + p.revenue AS revenue, p.cost AS parts_cost,
       s.amount + p.revenue - p.cost AS net_margin, o.status
FROM repair_orders o
CROSS JOIN LATERAL (
    SELECT CASE WHEN o.status = 'ISSUED' THEN COALESCE(SUM(s.unit_price), 0)
                ELSE 0 END AS amount
    FROM repair_services s WHERE s.repair_id = o.id
) s
CROSS JOIN LATERAL (
    SELECT CASE WHEN o.status = 'ISSUED' THEN COALESCE(SUM(r.qty * p.unit_price), 0)
                ELSE 0 END AS revenue,
           CASE WHEN COUNT(*) FILTER (WHERE p.actual_parts_cost IS NULL) = 0
                THEN COALESCE(SUM(p.actual_parts_cost), 0) END AS cost
    FROM part_reservations r JOIN repair_parts p ON p.reservation_id = r.id
    WHERE r.repair_id = o.id AND r.state = 'INSTALLED'
) p
WHERE o.status IN ('ISSUED', 'CANCELLED');

DROP INDEX repair_orders_issued_closed_idx;
CREATE INDEX repair_orders_closed_at_idx ON repair_orders (closed_at DESC, id)
    WHERE status IN ('ISSUED', 'CANCELLED');

CREATE OR REPLACE VIEW v_supplier_defect_rate AS
WITH allocations AS (
    SELECT a.repair_part_id, a.batch_id, a.qty,
           COALESCE(SUM(a.qty) OVER (
               PARTITION BY a.repair_part_id ORDER BY b.received_at, b.id
               ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
           ), 0) AS preceding_qty
    FROM repair_part_batch_allocations a
    JOIN stock_batches b ON b.id = a.batch_id
    JOIN repair_parts p ON p.id = a.repair_part_id
    JOIN part_reservations r ON r.id = p.reservation_id AND r.state = 'INSTALLED'
    JOIN repair_orders o ON o.id = r.repair_id AND o.status = 'ISSUED'
), counts AS (
    SELECT a.batch_id, SUM(a.qty) AS installed_qty,
           SUM(CASE WHEN claimed.status <> 'CANCELLED'
                    THEN GREATEST(0, LEAST(a.qty, w.claimed_qty - a.preceding_qty)) ELSE 0 END) AS returned_qty
    FROM allocations a
    LEFT JOIN warranty_claims w ON w.repair_part_id = a.repair_part_id
    LEFT JOIN repair_orders claimed ON claimed.id = w.repair_id
    GROUP BY a.batch_id
)
SELECT b.id AS batch_id, b.part_id, b.supplier, b.invoice_number, b.received_at,
       b.purchase_cost, COALESCE(c.installed_qty, 0) AS installed_qty,
       COALESCE(c.returned_qty, 0) AS warranty_return_qty,
       ROUND(100.0 * c.returned_qty / NULLIF(c.installed_qty, 0), 2) AS warranty_return_pct,
       COALESCE(SUM(c.installed_qty) OVER supplier, 0) AS supplier_installed_qty,
       COALESCE(SUM(c.returned_qty) OVER supplier, 0) AS supplier_warranty_return_qty,
       ROUND(100.0 * SUM(c.returned_qty) OVER supplier / NULLIF(SUM(c.installed_qty) OVER supplier, 0), 2)
           AS supplier_warranty_return_pct
FROM stock_batches b LEFT JOIN counts c ON c.batch_id = b.id
WINDOW supplier AS (PARTITION BY b.supplier);

COMMIT;
