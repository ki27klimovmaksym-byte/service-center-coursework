BEGIN;

CREATE TABLE estimate_versions (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repair_order_id bigint NOT NULL REFERENCES repair_orders,
    version_number integer NOT NULL CHECK (version_number > 0),
    created_by_master_id bigint NOT NULL REFERENCES masters,
    comment text NOT NULL CHECK (btrim(comment) <> ''),
    total_services_amount numeric(12, 2) NOT NULL DEFAULT 0 CHECK (total_services_amount >= 0),
    total_parts_amount numeric(12, 2) NOT NULL DEFAULT 0 CHECK (total_parts_amount >= 0),
    total_amount numeric(12, 2) GENERATED ALWAYS AS (total_services_amount + total_parts_amount) STORED,
    is_approved boolean NOT NULL DEFAULT FALSE,
    approved_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    finalized_at timestamptz,
    UNIQUE (repair_order_id, version_number),
    CHECK (finalized_at >= created_at),
    CHECK (approved_at IS NULL OR (finalized_at IS NOT NULL AND approved_at >= finalized_at)),
    CHECK (NOT is_approved OR approved_at IS NOT NULL)
);

CREATE UNIQUE INDEX estimate_versions_one_approved_idx
ON estimate_versions (repair_order_id) WHERE is_approved = TRUE;

CREATE TABLE estimate_items (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    estimate_version_id bigint NOT NULL REFERENCES estimate_versions,
    position_type text NOT NULL CHECK (position_type IN ('SERVICE', 'PART')),
    service_id bigint REFERENCES services_catalog,
    part_id bigint REFERENCES parts_catalog,
    quantity integer NOT NULL CHECK (quantity > 0),
    unit_price numeric(12, 2) NOT NULL CHECK (unit_price >= 0),
    CHECK (
        (position_type = 'SERVICE' AND service_id IS NOT NULL AND part_id IS NULL)
        OR (position_type = 'PART' AND part_id IS NOT NULL AND service_id IS NULL)
    )
);

CREATE TABLE repair_status_history (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repair_order_id bigint NOT NULL REFERENCES repair_orders,
    old_status text CHECK (old_status IN ('RECEIVED', 'DIAGNOSIS', 'WAITING_PARTS',
        'IN_REPAIR', 'READY', 'ISSUED', 'CANCELLED')),
    new_status text NOT NULL CHECK (new_status IN ('RECEIVED', 'DIAGNOSIS', 'WAITING_PARTS',
        'IN_REPAIR', 'READY', 'ISSUED', 'CANCELLED')),
    changed_by_master_id bigint REFERENCES masters,
    changed_by_role text NOT NULL DEFAULT session_user,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    is_backfilled boolean NOT NULL DEFAULT FALSE,
    CHECK (old_status IS DISTINCT FROM new_status)
);

CREATE TABLE repair_assignment_history (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repair_order_id bigint NOT NULL REFERENCES repair_orders,
    old_master_id bigint REFERENCES masters,
    new_master_id bigint REFERENCES masters,
    changed_by_master_id bigint REFERENCES masters,
    changed_by_role text NOT NULL DEFAULT session_user,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    is_backfilled boolean NOT NULL DEFAULT FALSE,
    CHECK (old_master_id IS DISTINCT FROM new_master_id)
);

CREATE INDEX estimate_versions_master_idx ON estimate_versions (created_by_master_id);
CREATE INDEX estimate_items_version_idx ON estimate_items (estimate_version_id);
CREATE INDEX estimate_items_service_idx ON estimate_items (service_id) WHERE service_id IS NOT NULL;
CREATE INDEX estimate_items_part_idx ON estimate_items (part_id) WHERE part_id IS NOT NULL;
CREATE INDEX repair_status_history_order_time_idx ON repair_status_history (repair_order_id, changed_at, id);
CREATE INDEX repair_status_history_actor_idx ON repair_status_history (changed_by_master_id);
CREATE INDEX repair_assignment_history_order_time_idx ON repair_assignment_history (repair_order_id, changed_at, id);
CREATE INDEX repair_assignment_history_old_master_idx ON repair_assignment_history (old_master_id);
CREATE INDEX repair_assignment_history_new_master_idx ON repair_assignment_history (new_master_id);
CREATE INDEX repair_assignment_history_actor_idx ON repair_assignment_history (changed_by_master_id);

-- Нове скасування з причиною співіснує з поверненням Етапу 1.
ALTER TABLE part_reservations
    DROP CONSTRAINT part_reservations_state_check,
    ADD CONSTRAINT part_reservations_state_check
        CHECK (state IN ('ACTIVE', 'INSTALLED', 'RELEASED', 'RETURNED', 'CANCELLED'));

ALTER TABLE stock_movements ADD COLUMN reason text
    CHECK (reason IS NULL OR (movement_type = 'RETURN' AND btrim(reason) <> ''));

-- Перші фактичні діагностика і робота відновлюють історичні межі етапів.
-- Для старих ремонтів немає часу переходу в очікування деталей або у READY.
WITH measured AS (
    SELECT o.id, o.opened_at, o.closed_at, o.status,
           (
               SELECT MIN(d.diagnosed_at) FROM diagnostics d
               WHERE d.repair_id = o.id
                 AND d.diagnosed_at BETWEEN o.opened_at AND COALESCE(o.closed_at, CURRENT_TIMESTAMP)
           ) AS diagnosed_at,
           (
               SELECT MIN(work.performed_at)
               FROM (
                   SELECT s.performed_at FROM repair_services s WHERE s.repair_id = o.id
                   UNION ALL
                   SELECT p.installed_at FROM repair_parts p
                   JOIN part_reservations r ON r.id = p.reservation_id WHERE r.repair_id = o.id
               ) work
               WHERE work.performed_at BETWEEN o.opened_at AND COALESCE(o.closed_at, CURRENT_TIMESTAMP)
           ) AS worked_at
    FROM repair_orders o
), events AS (
    SELECT id, 1 AS event_order, 'RECEIVED' AS status, opened_at AS event_at FROM measured
    UNION ALL
    SELECT id, 2, 'DIAGNOSIS', diagnosed_at FROM measured
    WHERE closed_at IS NOT NULL AND diagnosed_at IS NOT NULL AND diagnosed_at <= COALESCE(worked_at, closed_at)
    UNION ALL
    SELECT id, 3, 'IN_REPAIR', worked_at FROM measured WHERE closed_at IS NOT NULL AND worked_at IS NOT NULL
    UNION ALL
    SELECT id, 4, status, COALESCE(closed_at, GREATEST(opened_at, CURRENT_TIMESTAMP))
    FROM measured WHERE status <> 'RECEIVED'
)
INSERT INTO repair_status_history (repair_order_id, old_status, new_status, changed_at, is_backfilled)
SELECT id, LAG(status) OVER (PARTITION BY id ORDER BY event_at, event_order), status, event_at, TRUE
FROM events
ORDER BY id, event_at, event_order;

-- Відома поточна історична прив'язка, а попередні передачі в старих даних відсутні.
INSERT INTO repair_assignment_history (repair_order_id, new_master_id, changed_at, is_backfilled)
SELECT id, master_id, opened_at, TRUE
FROM repair_orders WHERE master_id IS NOT NULL;

COMMIT;
