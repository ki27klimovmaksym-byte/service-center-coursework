BEGIN;

CREATE VIEW v_repair_stage_durations AS
WITH intervals AS (
    SELECT h.*,
           LEAD(changed_at) OVER (PARTITION BY repair_order_id ORDER BY changed_at, id) AS next_stage_at
    FROM repair_status_history h
), elapsed AS (
    SELECT id AS history_id, repair_order_id, new_status AS status, changed_at AS started_at,
           next_stage_at AS ended_at, is_backfilled,
           GREATEST(EXTRACT(EPOCH FROM (COALESCE(next_stage_at, statement_timestamp()) - changed_at)), 0)
               AS duration_seconds
    FROM intervals WHERE new_status NOT IN ('ISSUED', 'CANCELLED')
)
SELECT history_id, repair_order_id, status,
       CASE status
           WHEN 'RECEIVED' THEN 'Очікування діагностики'
           WHEN 'DIAGNOSIS' THEN 'Діагностика'
           WHEN 'WAITING_PARTS' THEN 'Очікування запчастин'
           WHEN 'IN_REPAIR' THEN 'У роботі'
           WHEN 'READY' THEN 'Очікування видачі'
       END AS stage,
       started_at, ended_at, is_backfilled,
       ROUND(duration_seconds / 60, 2) AS duration_minutes,
       ROUND(duration_seconds / 3600, 4) AS duration_hours
FROM elapsed;

CREATE VIEW v_repair_estimates_comparison AS
WITH finalized AS (
    SELECT * FROM estimate_versions WHERE finalized_at IS NOT NULL
), latest AS (
    SELECT DISTINCT ON (repair_order_id) *
    FROM finalized ORDER BY repair_order_id, version_number DESC
)
SELECT first.repair_order_id, first.id AS v1_id, first.total_amount AS v1_amount,
       latest.id AS latest_version_id, latest.version_number AS latest_version_number,
       latest.total_amount AS latest_amount, approved.id AS approved_version_id,
       approved.version_number AS approved_version_number, approved.total_amount AS approved_amount,
       approved.approved_at, (latest.total_amount - first.total_amount)::numeric(12, 2) AS delta_amount
FROM finalized first
JOIN latest ON latest.repair_order_id = first.repair_order_id
LEFT JOIN finalized approved ON approved.repair_order_id = first.repair_order_id AND approved.is_approved
WHERE first.version_number = 1;

CREATE OR REPLACE VIEW v_stock_movement_details AS
SELECT m.id, m.movement_type, COALESCE(m.received_part_id, r.part_id) AS part_id,
       r.repair_id, m.reservation_id, COALESCE(m.received_qty, r.qty) AS qty,
       m.master_id, m.moved_at, m.reason
FROM stock_movements m
LEFT JOIN part_reservations r ON r.id = m.reservation_id;

COMMIT;
