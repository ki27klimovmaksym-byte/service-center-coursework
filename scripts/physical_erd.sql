WITH columns AS (
    SELECT table_name, column_name, ordinal_position,
           replace(udt_name, '_', '') AS data_type
    FROM information_schema.columns c
    JOIN information_schema.tables t USING (table_catalog, table_schema, table_name)
    WHERE c.table_schema = 'public' AND t.table_type = 'BASE TABLE'
), constraints AS (
    SELECT conrelid::regclass::text AS child, confrelid::regclass::text AS parent,
           c.contype, a.attname AS column_name, c.conname, a.attnotnull
    FROM pg_constraint c
    JOIN pg_class relation ON relation.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = relation.relnamespace AND n.nspname = 'public'
    CROSS JOIN LATERAL unnest(c.conkey) AS key(attnum)
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = key.attnum
    WHERE c.contype IN ('p', 'f')
), attributes AS (
    SELECT t.table_name, t.ordinal_position, t.data_type || ' ' || t.column_name ||
           CASE WHEN count(*) FILTER (WHERE c.contype = 'p') > 0 THEN ' PK' ELSE '' END ||
           CASE WHEN count(*) FILTER (WHERE c.contype = 'f') > 0 THEN
                CASE WHEN count(*) FILTER (WHERE c.contype = 'p') > 0 THEN ', FK' ELSE ' FK' END
                ELSE '' END AS line
    FROM columns t LEFT JOIN constraints c ON c.child = t.table_name AND c.column_name = t.column_name
    GROUP BY t.table_name, t.ordinal_position, t.data_type, t.column_name
), links AS (
    SELECT DISTINCT parent, child, column_name, attnotnull,
           EXISTS (SELECT FROM pg_index i WHERE i.indrelid = child::regclass
                   AND i.indisunique AND i.indnkeyatts = 1 AND i.indpred IS NULL
                   AND i.indkey[0] = (SELECT a.attnum FROM pg_attribute a
                                      WHERE a.attrelid = child::regclass AND a.attname = c.column_name)) AS child_unique
    FROM constraints c WHERE contype = 'f'
)
SELECT 'erDiagram' || E'\n' ||
       (SELECT string_agg('    ' || table_name || ' {' || E'\n        ' || fields || E'\n    }', E'\n' ORDER BY table_name)
        FROM (SELECT table_name, string_agg(line, E'\n        ' ORDER BY ordinal_position) AS fields FROM attributes GROUP BY table_name) tables) ||
       E'\n' ||
       (SELECT string_agg('    ' || parent || CASE WHEN attnotnull THEN ' ||--' ELSE ' o|--' END ||
                         CASE WHEN child_unique THEN 'o| ' ELSE 'o{ ' END ||
                         child || ' : ' || column_name, E'\n' ORDER BY parent, child, column_name) FROM links);
