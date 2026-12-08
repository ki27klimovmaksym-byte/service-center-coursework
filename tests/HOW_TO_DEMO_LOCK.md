# Демонстрація блокування за останній SSD

У каталозі проєкту запустіть `make up`. Для початкового набору має бути один вільний Samsung 980 PRO 1TB. За потреби `make reset-db` видалить том проєкту й відновить демонстраційні дані.

1. Відкрийте **термінал A** і виконайте:

   ```sh
   docker compose exec db psql -X -U service_center -d service_center
   ```

   У psql виконайте:

   ```sql
   SET application_name = 'repair_demo_a';
   \i /tests/demo_session_1.sql
   ```

   Скрипт відкриває `BEGIN ISOLATION LEVEL READ COMMITTED`, виконує `CALL sp_reserve_part(...)` і залишає транзакцію відкритою. Запрошення psql міститиме `*`.

2. Відкрийте **термінал B**, зайдіть у psql тією ж командою і виконайте:

   ```sql
   SET application_name = 'repair_demo_b';
   \i /tests/demo_session_2.sql
   ```

   Другий `CALL sp_reserve_part(...)` чекає. У **A** можна перевірити блокування:

   ```sql
   SELECT wait_event_type, wait_event, pg_blocking_pids(pid)
   FROM pg_stat_activity
   WHERE application_name = 'repair_demo_b';
   ```

   У результаті має бути `wait_event_type = 'Lock'` і PID сесії A в масиві блокувальників.

3. У **A** зафіксуйте резерв:

   ```sql
   COMMIT;
   ```

   У **B** з'явиться повідомлення «Недостатньо доступного залишку … потрібно 1, доступно 0» та `SQLSTATE=P1001`. Скрипт виконає `ROLLBACK`.

4. В одній із сесій звірте результат:

   ```sql
   SELECT sku, physical_qty, reserved_qty, available_qty
   FROM v_warehouse_available_stock
   WHERE sku = 'SSD-980PRO-1TB';
   ```

   Очікувані кількості — фізично **1**, у резерві **1**, доступно **0**.

5. Щоб повторити демо, поверніть резерв через процедуру. Залишок знову стане **1 / 0 / 1**.

   ```sql
   SELECT r.id AS reservation_id
   FROM part_reservations r
   JOIN repair_orders o ON o.id = r.repair_id
   JOIN parts_catalog p ON p.id = r.part_id
   WHERE o.complaint = 'ДЕМО LOCK A: заміна SSD'
     AND p.sku = 'SSD-980PRO-1TB'
     AND r.state = 'ACTIVE'
   \gset

   SELECT id AS master_id FROM masters WHERE email = 'ivan@example.test' \gset
   CALL sp_return_part(:reservation_id, :master_id);
   ```

`make test-lock` виконує той самий сценарій двома сесіями й перевіряє блокування автоматично. Після тесту резерв звільняється. Журнал зберігає події резервування та повернення.
