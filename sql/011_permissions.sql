BEGIN;

DO $$
DECLARE
    v_role text;
BEGIN
    FOREACH v_role IN ARRAY ARRAY[
        'app_receptionist', 'app_master', 'app_warehouse', 'app_readonly', 'app_routine_owner'
    ] LOOP
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = v_role) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', v_role);
        END IF;
    END LOOP;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_gateway') THEN
        CREATE ROLE app_gateway LOGIN;
    END IF;
END;
$$;

-- A managed PostgreSQL administrator must be able to SET ROLE to transfer routine ownership.
DO $$
BEGIN
    IF NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) THEN
        EXECUTE format('GRANT app_routine_owner TO %I', current_user);
    END IF;
END;
$$;

REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CREATE ON SCHEMA public TO app_routine_owner;
GRANT USAGE ON SCHEMA public TO app_receptionist, app_master, app_warehouse, app_readonly, app_routine_owner, app_gateway;

CREATE TABLE app_master_identities (
    login_role name PRIMARY KEY,
    master_id bigint NOT NULL REFERENCES masters
);
CREATE INDEX app_master_identities_master_idx ON app_master_identities (master_id);

CREATE FUNCTION session_master_id()
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp AS $$
    SELECT master_id FROM app_master_identities WHERE login_role = session_user
$$;

ALTER TABLE diagnostics ENABLE ROW LEVEL SECURITY;
CREATE POLICY diagnostics_master_read ON diagnostics FOR SELECT TO app_master
USING (master_id = (SELECT session_master_id()));
CREATE POLICY diagnostics_staff_read ON diagnostics FOR SELECT
TO app_receptionist, app_readonly, app_gateway USING (TRUE);

-- Доступ на читання визначено явно. Майстер читає діагностику через RLS,
-- тому йому не видаємо представлення історії, яке читає від імені власника.
GRANT SELECT ON diagnostics, devices, laptop_models, repair_orders, part_reservations, repair_parts,
    estimate_versions, estimate_items, parts_catalog, services_catalog, v_warehouse_available_stock
TO app_master;
GRANT SELECT ON clients, devices, laptop_models, masters, diagnostics, repair_orders, repair_parts,
    repair_services, part_reservations, estimate_versions, estimate_items, parts_catalog, services_catalog,
    v_repair_orders, v_device_full_history, v_warehouse_available_stock, v_orders_waiting_parts,
    v_parts_warranty_return_rate, v_repair_stage_durations, v_repair_estimates_comparison,
    v_repair_profitability, v_supplier_defect_rate TO app_receptionist;
GRANT SELECT ON parts_catalog, stock_batches, warehouse_stock, part_reservations, stock_movements,
    v_stock_movement_details, v_warehouse_available_stock, v_orders_waiting_parts, v_supplier_defect_rate
TO app_warehouse;
GRANT SELECT ON diagnostics, v_repair_orders, v_device_full_history, v_warehouse_available_stock,
    v_orders_waiting_parts, v_parts_warranty_return_rate, v_repair_stage_durations,
    v_repair_estimates_comparison, v_repair_profitability, v_supplier_defect_rate TO app_readonly;
GRANT SELECT ON clients, devices, laptop_models, masters, diagnostics, repair_orders, parts_catalog,
    services_catalog, part_reservations, repair_parts, stock_movements, stock_batches, estimate_versions,
    estimate_items, repair_status_history, repair_assignment_history,
    v_repair_orders, v_device_full_history, v_warehouse_available_stock, v_orders_waiting_parts,
    v_parts_warranty_return_rate, v_repair_stage_durations, v_repair_estimates_comparison,
    v_repair_profitability, v_supplier_defect_rate TO app_gateway;

GRANT SELECT ON ALL TABLES IN SCHEMA public TO app_routine_owner;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO app_routine_owner;
GRANT INSERT, UPDATE ON warehouse_stock, stock_batches, stock_movements, part_reservations,
    repair_parts, repair_part_batch_allocations, warranty_claims, repair_orders,
    repair_status_history, repair_assignment_history, estimate_versions, estimate_items, idempotency_keys
TO app_routine_owner;

-- Виконувані застосунком процедури мають окремого власника без входу
-- і без привілеїв суперкористувача. Внутрішні допоміжні процедури закриті.
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA public FROM PUBLIC;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA public TO app_routine_owner;

DO $$
DECLARE
    v_signature text;
BEGIN
    FOREACH v_signature IN ARRAY ARRAY[
        'sp_receive_stock(bigint,integer,bigint,text,text,timestamptz,numeric)',
        'sp_reserve_part(bigint,bigint,integer,bigint)', 'sp_install_reserved_part(bigint,bigint)',
        'sp_release_reservation(bigint,text)', 'sp_return_part(bigint,bigint)',
        'sp_create_estimate_version(bigint,bigint,text,jsonb,bigint)', 'sp_approve_estimate(bigint)',
        'sp_update_estimate_item(bigint,bigint,integer,numeric)',
        'sp_create_repair_order(bigint,bigint,bigint,text,bigint)',
        'sp_patch_repair_order(bigint,text,boolean,bigint,integer,boolean)',
        'sp_create_warranty_repair(bigint,bigint,bigint,text,bigint,bigint,bigint,integer)',
        'finish_idempotent_request(text,text,jsonb)'
    ] LOOP
        EXECUTE format('ALTER PROCEDURE %s SECURITY DEFINER', v_signature);
        EXECUTE format('ALTER PROCEDURE %s SET search_path = pg_catalog, public, pg_temp', v_signature);
        EXECUTE format('ALTER PROCEDURE %s OWNER TO app_routine_owner', v_signature);
    END LOOP;
END;
$$;

ALTER FUNCTION session_master_id() OWNER TO app_routine_owner;
ALTER FUNCTION begin_idempotent_request(text, text, jsonb) SECURITY DEFINER;
ALTER FUNCTION begin_idempotent_request(text, text, jsonb) SET search_path = pg_catalog, public, pg_temp;
ALTER FUNCTION begin_idempotent_request(text, text, jsonb) OWNER TO app_routine_owner;
ALTER FUNCTION verify_idempotent_response() SECURITY DEFINER;
ALTER FUNCTION verify_idempotent_response() SET search_path = pg_catalog, public, pg_temp;
ALTER FUNCTION verify_idempotent_response() OWNER TO app_routine_owner;

GRANT EXECUTE ON FUNCTION session_master_id() TO app_master;
GRANT EXECUTE ON FUNCTION begin_idempotent_request(text, text, jsonb) TO app_gateway;
GRANT EXECUTE ON PROCEDURE finish_idempotent_request(text, text, jsonb) TO app_gateway;
GRANT EXECUTE ON PROCEDURE sp_create_repair_order(bigint,bigint,bigint,text,bigint),
    sp_patch_repair_order(bigint,text,boolean,bigint,integer,boolean),
    sp_create_warranty_repair(bigint,bigint,bigint,text,bigint,bigint,bigint,integer),
    sp_approve_estimate(bigint) TO app_receptionist, app_gateway;
GRANT EXECUTE ON PROCEDURE sp_create_estimate_version(bigint,bigint,text,jsonb,bigint),
    sp_update_estimate_item(bigint,bigint,integer,numeric), sp_install_reserved_part(bigint,bigint)
TO app_master, app_gateway;
GRANT EXECUTE ON PROCEDURE sp_receive_stock(bigint,integer,bigint,text,text,timestamptz,numeric),
    sp_reserve_part(bigint,bigint,integer,bigint), sp_release_reservation(bigint,text),
    sp_return_part(bigint,bigint) TO app_warehouse, app_gateway;

COMMIT;
