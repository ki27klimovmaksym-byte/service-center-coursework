\set ON_ERROR_STOP on
BEGIN ISOLATION LEVEL READ COMMITTED;

SELECT id AS repair_id FROM repair_orders
WHERE complaint = 'ДЕМО LOCK A: заміна SSD' \gset
SELECT id AS part_id FROM parts_catalog WHERE sku = 'SSD-980PRO-1TB' \gset
SELECT id AS master_id FROM masters WHERE email = 'ivan@example.test' \gset

CALL sp_reserve_part(:repair_id, :part_id, 1, :master_id);

\echo 'Сесія A зарезервувала SSD. Транзакція відкрита.'
\echo 'Запустіть сесію B, дочекайтеся блокування та введіть COMMIT; у сесії A.'
