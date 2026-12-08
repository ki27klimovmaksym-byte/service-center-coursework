BEGIN;

CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public;

-- simple зберігає українські й англійські лексеми без мовного стемінгу.
ALTER TABLE repair_orders ADD COLUMN complaint_search tsvector
    GENERATED ALWAYS AS (to_tsvector('pg_catalog.simple'::regconfig, complaint)) STORED;
ALTER TABLE diagnostics ADD COLUMN findings_search tsvector
    GENERATED ALWAYS AS (to_tsvector('pg_catalog.simple'::regconfig, findings)) STORED;

CREATE INDEX repair_orders_complaint_search_idx ON repair_orders USING gin (complaint_search)
    WHERE status = 'ISSUED';
CREATE INDEX repair_orders_complaint_trgm_idx ON repair_orders USING gin (lower(complaint) gin_trgm_ops)
    WHERE status = 'ISSUED';
CREATE INDEX diagnostics_findings_search_idx ON diagnostics USING gin (findings_search);
CREATE INDEX diagnostics_findings_trgm_idx ON diagnostics USING gin (lower(findings) gin_trgm_ops);
CREATE INDEX devices_serial_trgm_idx ON devices USING gin (serial_number gin_trgm_ops);
CREATE INDEX repair_orders_issued_device_idx ON repair_orders (device_id, closed_at DESC, id)
    WHERE status = 'ISSUED';
CREATE INDEX repair_orders_issued_closed_idx ON repair_orders (closed_at DESC, id)
    WHERE status = 'ISSUED';
CREATE INDEX part_reservations_installed_order_idx ON part_reservations (repair_id, id)
    WHERE state = 'INSTALLED';

CREATE FUNCTION find_similar_repairs(p_model_id bigint, p_query text, p_limit integer DEFAULT 10)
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
        ORDER BY ts_rank_cd(x.findings_search, s.tokens)
                   + public.word_similarity(s.phrase, lower(x.findings)) DESC,
                 x.diagnosed_at DESC, x.id DESC
        LIMIT 1
    ) diagnostic ON TRUE
    ORDER BY m.score DESC, m.closed_at DESC, m.id
$$;

-- Функція використовує права та RLS ролі, яка її викликає.
GRANT EXECUTE ON FUNCTION find_similar_repairs(bigint,text,integer),
    word_similarity(text,text), word_similarity_commutator_op(text,text)
TO app_gateway, app_receptionist, app_master;

COMMIT;
