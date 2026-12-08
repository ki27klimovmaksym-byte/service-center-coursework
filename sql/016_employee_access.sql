BEGIN;

CREATE TABLE api_employees (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username text NOT NULL UNIQUE CHECK (username ~ '^[a-z0-9][a-z0-9_.-]{2,63}$'),
    master_id bigint NOT NULL REFERENCES masters,
    role_name text NOT NULL CHECK (role_name IN ('app_receptionist', 'app_master', 'app_warehouse', 'app_readonly')),
    password_salt bytea NOT NULL CHECK (octet_length(password_salt) = 16),
    password_hash bytea NOT NULL CHECK (octet_length(password_hash) = 32),
    is_active boolean NOT NULL DEFAULT TRUE
);
CREATE INDEX api_employees_master_idx ON api_employees (master_id);

CREATE FUNCTION lookup_api_employee(p_username text)
RETURNS TABLE (id bigint, master_id bigint, role_name text, password_salt bytea, password_hash bytea)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
    SELECT e.id, e.master_id, e.role_name, e.password_salt, e.password_hash
    FROM api_employees e WHERE e.username = p_username AND e.is_active
$$;
ALTER FUNCTION lookup_api_employee(text) OWNER TO app_routine_owner;
GRANT SELECT ON api_employees TO app_routine_owner;
GRANT EXECUTE ON FUNCTION lookup_api_employee(text) TO app_gateway;

CREATE OR REPLACE PROCEDURE sp_patch_repair_order(
    p_repair_id bigint, p_status text, p_assign_master boolean, p_master_id bigint,
    p_expected_version integer, INOUT p_updated boolean DEFAULT FALSE
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_version integer;
BEGIN
    IF p_expected_version IS NULL OR p_expected_version <= 0 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Укажіть поточну версію замовлення';
    END IF;
    SELECT row_version INTO v_version FROM repair_orders WHERE id = p_repair_id FOR UPDATE;
    p_updated := FOUND;
    IF NOT p_updated THEN
        RETURN;
    END IF;
    IF p_expected_version <> v_version THEN
        RAISE EXCEPTION USING ERRCODE = 'P1002', MESSAGE = 'Дані замовлення були змінені іншим користувачем';
    END IF;
    UPDATE repair_orders SET status = COALESCE(p_status, status),
        master_id = CASE WHEN p_assign_master THEN p_master_id ELSE master_id END
    WHERE id = p_repair_id;
END;
$$;

ALTER TABLE estimate_versions ADD COLUMN approved_by_master_id bigint REFERENCES masters;
CREATE INDEX estimate_versions_approved_by_idx ON estimate_versions (approved_by_master_id);

CREATE OR REPLACE PROCEDURE sp_approve_estimate(p_estimate_version_id bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
    v_order_id bigint;
BEGIN
    SELECT repair_order_id INTO v_order_id
    FROM estimate_versions WHERE id = p_estimate_version_id AND finalized_at IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Збережену версію кошторису % не знайдено', p_estimate_version_id;
    END IF;
    PERFORM lock_open_repair(v_order_id);
    UPDATE estimate_versions SET is_approved = FALSE
    WHERE repair_order_id = v_order_id AND is_approved AND id <> p_estimate_version_id;
    UPDATE estimate_versions SET is_approved = TRUE, approved_at = clock_timestamp(),
        approved_by_master_id = repair_actor_master_id()
    WHERE id = p_estimate_version_id AND NOT is_approved;
END;
$$;

-- API обмежує діагнози майстра так само, як і RLS при прямому вході.
CREATE FUNCTION find_similar_repairs(p_model_id bigint, p_query text, p_limit integer, p_diagnostic_master_id bigint)
RETURNS TABLE (repair_order_id bigint, serial_number text, complaint text,
               findings text, score real, closed_at timestamptz)
LANGUAGE sql STABLE AS $$
    WITH search AS (
        SELECT websearch_to_tsquery('pg_catalog.simple'::regconfig, p_query) AS tokens,
               lower(btrim(p_query)) AS phrase
    ), signals AS (
        SELECT o.id AS repair_order_id,
               ts_rank_cd(o.complaint_search, s.tokens) + public.word_similarity(s.phrase, lower(o.complaint)) AS score
        FROM public.repair_orders o
        JOIN public.devices d ON d.id = o.device_id
        CROSS JOIN search s
        WHERE o.status = 'ISSUED' AND d.model_id = p_model_id AND s.phrase <> ''
          AND (o.complaint_search @@ s.tokens OR lower(o.complaint) OPERATOR(public.%>) s.phrase)
        UNION ALL
        SELECT o.id,
               ts_rank_cd(x.findings_search, s.tokens) + public.word_similarity(s.phrase, lower(x.findings))
        FROM public.diagnostics x
        JOIN public.repair_orders o ON o.id = x.repair_id
        JOIN public.devices d ON d.id = o.device_id
        CROSS JOIN search s
        WHERE o.status = 'ISSUED' AND d.model_id = p_model_id AND s.phrase <> ''
          AND (p_diagnostic_master_id IS NULL OR x.master_id = p_diagnostic_master_id)
          AND (x.findings_search @@ s.tokens OR lower(x.findings) OPERATOR(public.%>) s.phrase)
    ), best AS (
        SELECT signals.repair_order_id, max(signals.score) AS score
        FROM signals GROUP BY signals.repair_order_id
    ), matches AS (
        SELECT o.id, d.serial_number, o.complaint, b.score, o.closed_at
        FROM best b
        JOIN public.repair_orders o ON o.id = b.repair_order_id
        JOIN public.devices d ON d.id = o.device_id
        ORDER BY b.score DESC, o.closed_at DESC, o.id
        LIMIT LEAST(GREATEST(p_limit, 1), 50)
    )
    SELECT m.id, m.serial_number, m.complaint, diagnostic.findings, m.score, m.closed_at
    FROM matches m
    CROSS JOIN search s
    LEFT JOIN LATERAL (
        SELECT x.findings
        FROM public.diagnostics x WHERE x.repair_id = m.id
          AND (p_diagnostic_master_id IS NULL OR x.master_id = p_diagnostic_master_id)
        ORDER BY ts_rank_cd(x.findings_search, s.tokens)
                   + public.word_similarity(s.phrase, lower(x.findings)) DESC,
                 x.diagnosed_at DESC, x.id DESC
        LIMIT 1
    ) diagnostic ON TRUE
    ORDER BY m.score DESC, m.closed_at DESC, m.id
$$;

GRANT EXECUTE ON FUNCTION find_similar_repairs(bigint,text,integer,bigint) TO app_gateway;

CREATE OR REPLACE FUNCTION find_similar_repairs(p_model_id bigint, p_query text, p_limit integer DEFAULT 10)
RETURNS TABLE (repair_order_id bigint, serial_number text, complaint text,
               findings text, score real, closed_at timestamptz)
LANGUAGE sql STABLE AS $$
    SELECT * FROM public.find_similar_repairs(p_model_id, p_query, p_limit, NULL)
$$;

GRANT EXECUTE ON FUNCTION find_similar_repairs(bigint,text,integer,bigint) TO app_receptionist, app_master;

COMMIT;
