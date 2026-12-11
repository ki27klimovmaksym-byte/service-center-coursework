# Пошук пристрою за фрагментом серійного номера

Однаковий запит із `ILIKE '%000438%'` повернув один пристрій на 16 510 рядках. Серед них 15 000 додано транзакційно тільки для вимірювання. В обох планах використовувалась та сама вибірка після `ANALYZE`. Планувальник працював із типовими налаштуваннями.

| PostgreSQL 16 у локальному Docker | До індексу | Після GIN з `gin_trgm_ops` |
|---|---:|---:|
| План | Seq Scan | Bitmap Index Scan → Bitmap Heap Scan |
| Рядки, відкинуті фільтром повного сканування | 16 509 | — |
| Буфери виконання, shared hit | 122 | 10 |
| Execution Time, мс | 3,528 | 0,015 |

Це один локальний прогін на прогрітому кеші. На меншій вибірці з 1 510 пристроїв планувальник вибрав `Seq Scan` в обох випадках. Це пояснює, чому порівняння виконували на більшій вибірці.

## Відтворення

Завантажте [демонстраційні дані](../sql/demo_data.sql) і запустіть [сценарій заміру](../scripts/explain_index.psql) через `psql` на локальній базі або в окремій гілці Neon. Сценарій перебудовує індекс у транзакції та відкочує і додаткові записи, і зміну індексу.

## Повторний прогін у Neon

PostgreSQL 16.16, гілка `index-experiment`, однакові 16 510 пристроїв.

| Метрика | До індексу | Після індексу |
|---|---:|---:|
| План | Seq Scan | Bitmap Index Scan → Bitmap Heap Scan |
| Буфери виконання, shared hit | 122 | 10 |
| Execution Time, мс | 6,378 | 0,131 |

<details>
<summary>Повні плани з Neon</summary>

```text
До індексу
                                             QUERY PLAN
----------------------------------------------------------------------------------------------------
 Seq Scan on devices  (cost=0.00..328.38 rows=2 width=23) (actual time=0.011..6.360 rows=1 loops=1)
   Filter: (serial_number ~~* '%000438%'::text)
   Rows Removed by Filter: 16509
   Buffers: shared hit=122
 Planning:
   Buffers: shared hit=2
 Planning Time: 0.107 ms
 Execution Time: 6.378 ms
(8 rows)

CREATE INDEX
Після індексу
                                                           QUERY PLAN
---------------------------------------------------------------------------------------------------------------------------------
 Bitmap Heap Scan on devices  (cost=38.90..46.16 rows=2 width=23) (actual time=0.021..0.021 rows=1 loops=1)
   Recheck Cond: (serial_number ~~* '%000438%'::text)
   Heap Blocks: exact=1
   Buffers: shared hit=10
   ->  Bitmap Index Scan on devices_serial_trgm_idx  (cost=0.00..38.90 rows=2 width=0) (actual time=0.015..0.015 rows=1 loops=1)
         Index Cond: (serial_number ~~* '%000438%'::text)
         Buffers: shared hit=9
 Planning:
   Buffers: shared hit=11
 Planning Time: 0.149 ms
 Execution Time: 0.131 ms
(11 rows)

ROLLBACK
```

</details>
