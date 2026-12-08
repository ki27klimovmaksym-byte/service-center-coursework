\set ON_ERROR_STOP on
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT id AS repair_id FROM repair_orders
WHERE complaint = 'ДЕМО LOCK B: очікування SSD' \gset
SELECT id AS part_id FROM parts_catalog WHERE sku = 'SSD-980PRO-1TB' \gset
SELECT id AS master_id FROM masters WHERE email = 'maria@example.test' \gset

\echo 'Сесія B запитує той самий SSD. Зачекайте на COMMIT у сесії A.'
\set ON_ERROR_STOP off
CALL sp_reserve_part(:repair_id, :part_id, 1, :master_id);
\echo SQLSTATE=:SQLSTATE
ROLLBACK;
\set ON_ERROR_STOP on
