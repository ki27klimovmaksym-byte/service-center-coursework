# Фактична схема PostgreSQL

Знімок каталогу public розгорнутого контейнера. Команда оновлення наведена в документі з нормалізації.

## Таблиці й колонки

| Таблиця | Колонка | Тип | NULL | Значення за замовчуванням або генерація |
|---|---|---|---|---|
| `api_employees` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `api_employees` | `username` | `text` | ні | — |
| `api_employees` | `master_id` | `bigint` | ні | — |
| `api_employees` | `role_name` | `text` | ні | — |
| `api_employees` | `password_salt` | `bytea` | ні | — |
| `api_employees` | `password_hash` | `bytea` | ні | — |
| `api_employees` | `is_active` | `boolean` | ні | `true` |
| `app_master_identities` | `login_role` | `name` | ні | — |
| `app_master_identities` | `master_id` | `bigint` | ні | — |
| `clients` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `clients` | `full_name` | `text` | ні | — |
| `clients` | `phone` | `text` | ні | — |
| `devices` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `devices` | `serial_number` | `text` | ні | — |
| `devices` | `model_id` | `bigint` | ні | — |
| `diagnostics` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `diagnostics` | `repair_id` | `bigint` | ні | — |
| `diagnostics` | `master_id` | `bigint` | ні | — |
| `diagnostics` | `findings` | `text` | ні | — |
| `diagnostics` | `diagnosed_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `diagnostics` | `findings_search` | `tsvector` | так | `GENERATED ALWAYS AS (to_tsvector('simple'::regconfig, findings)) STORED` |
| `estimate_items` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `estimate_items` | `estimate_version_id` | `bigint` | ні | — |
| `estimate_items` | `position_type` | `text` | ні | — |
| `estimate_items` | `service_id` | `bigint` | так | — |
| `estimate_items` | `part_id` | `bigint` | так | — |
| `estimate_items` | `quantity` | `integer` | ні | — |
| `estimate_items` | `unit_price` | `numeric(12,2)` | ні | — |
| `estimate_versions` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `estimate_versions` | `repair_order_id` | `bigint` | ні | — |
| `estimate_versions` | `version_number` | `integer` | ні | — |
| `estimate_versions` | `created_by_master_id` | `bigint` | ні | — |
| `estimate_versions` | `comment` | `text` | ні | — |
| `estimate_versions` | `total_services_amount` | `numeric(12,2)` | ні | `0` |
| `estimate_versions` | `total_parts_amount` | `numeric(12,2)` | ні | `0` |
| `estimate_versions` | `total_amount` | `numeric(12,2)` | так | `GENERATED ALWAYS AS ((total_services_amount + total_parts_amount)) STORED` |
| `estimate_versions` | `is_approved` | `boolean` | ні | `false` |
| `estimate_versions` | `approved_at` | `timestamp with time zone` | так | — |
| `estimate_versions` | `created_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `estimate_versions` | `finalized_at` | `timestamp with time zone` | так | — |
| `estimate_versions` | `approved_by_master_id` | `bigint` | так | — |
| `idempotency_keys` | `operation` | `text` | ні | — |
| `idempotency_keys` | `request_key` | `text` | ні | — |
| `idempotency_keys` | `request_body` | `jsonb` | ні | — |
| `idempotency_keys` | `response_body` | `jsonb` | так | — |
| `idempotency_keys` | `created_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `laptop_models` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `laptop_models` | `manufacturer` | `text` | ні | — |
| `laptop_models` | `model_code` | `text` | ні | — |
| `laptop_models` | `display_name` | `text` | ні | — |
| `masters` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `masters` | `full_name` | `text` | ні | — |
| `masters` | `email` | `text` | ні | — |
| `part_reservations` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `part_reservations` | `repair_id` | `bigint` | ні | — |
| `part_reservations` | `part_id` | `bigint` | ні | — |
| `part_reservations` | `qty` | `integer` | ні | — |
| `part_reservations` | `state` | `text` | ні | `'ACTIVE'::text` |
| `part_reservations` | `reserved_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `part_reservations` | `closed_at` | `timestamp with time zone` | так | — |
| `parts_catalog` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `parts_catalog` | `sku` | `text` | ні | — |
| `parts_catalog` | `part_name` | `text` | ні | — |
| `parts_catalog` | `list_price` | `numeric(12,2)` | ні | — |
| `parts_catalog` | `warranty_days` | `integer` | ні | — |
| `repair_assignment_history` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `repair_assignment_history` | `repair_order_id` | `bigint` | ні | — |
| `repair_assignment_history` | `old_master_id` | `bigint` | так | — |
| `repair_assignment_history` | `new_master_id` | `bigint` | так | — |
| `repair_assignment_history` | `changed_by_master_id` | `bigint` | так | — |
| `repair_assignment_history` | `changed_by_role` | `text` | ні | `SESSION_USER` |
| `repair_assignment_history` | `changed_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `repair_assignment_history` | `is_backfilled` | `boolean` | ні | `false` |
| `repair_orders` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `repair_orders` | `device_id` | `bigint` | ні | — |
| `repair_orders` | `client_id` | `bigint` | ні | — |
| `repair_orders` | `master_id` | `bigint` | так | — |
| `repair_orders` | `complaint` | `text` | ні | — |
| `repair_orders` | `status` | `text` | ні | `'RECEIVED'::text` |
| `repair_orders` | `opened_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `repair_orders` | `closed_at` | `timestamp with time zone` | так | — |
| `repair_orders` | `row_version` | `integer` | ні | `1` |
| `repair_orders` | `complaint_search` | `tsvector` | так | `GENERATED ALWAYS AS (to_tsvector('simple'::regconfig, complaint)) STORED` |
| `repair_part_batch_allocations` | `repair_part_id` | `bigint` | ні | — |
| `repair_part_batch_allocations` | `batch_id` | `bigint` | ні | — |
| `repair_part_batch_allocations` | `qty` | `integer` | ні | — |
| `repair_part_needs` | `repair_id` | `bigint` | ні | — |
| `repair_part_needs` | `part_id` | `bigint` | ні | — |
| `repair_part_needs` | `needed_qty` | `integer` | ні | — |
| `repair_parts` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `repair_parts` | `reservation_id` | `bigint` | ні | — |
| `repair_parts` | `installed_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `repair_parts` | `unit_price` | `numeric(12,2)` | ні | — |
| `repair_parts` | `warranty_until` | `date` | так | — |
| `repair_parts` | `actual_parts_cost` | `numeric(22,2)` | так | — |
| `repair_services` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `repair_services` | `repair_id` | `bigint` | ні | — |
| `repair_services` | `service_id` | `bigint` | ні | — |
| `repair_services` | `master_id` | `bigint` | ні | — |
| `repair_services` | `performed_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `repair_services` | `unit_price` | `numeric(12,2)` | ні | — |
| `repair_services` | `warranty_days` | `integer` | ні | — |
| `repair_status_history` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `repair_status_history` | `repair_order_id` | `bigint` | ні | — |
| `repair_status_history` | `old_status` | `text` | так | — |
| `repair_status_history` | `new_status` | `text` | ні | — |
| `repair_status_history` | `changed_by_master_id` | `bigint` | так | — |
| `repair_status_history` | `changed_by_role` | `text` | ні | `SESSION_USER` |
| `repair_status_history` | `changed_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `repair_status_history` | `is_backfilled` | `boolean` | ні | `false` |
| `services_catalog` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `services_catalog` | `service_code` | `text` | ні | — |
| `services_catalog` | `service_name` | `text` | ні | — |
| `services_catalog` | `list_price` | `numeric(12,2)` | ні | — |
| `services_catalog` | `warranty_days` | `integer` | ні | — |
| `stock_batches` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `stock_batches` | `part_id` | `bigint` | ні | — |
| `stock_batches` | `supplier` | `text` | ні | — |
| `stock_batches` | `invoice_number` | `text` | ні | — |
| `stock_batches` | `received_at` | `timestamp with time zone` | ні | — |
| `stock_batches` | `initial_qty` | `integer` | ні | — |
| `stock_batches` | `remaining_qty` | `integer` | ні | — |
| `stock_batches` | `purchase_cost` | `numeric(12,2)` | так | — |
| `stock_batches` | `receipt_movement_id` | `bigint` | так | — |
| `stock_movements` | `id` | `bigint` | ні | `GENERATED ALWAYS AS IDENTITY` |
| `stock_movements` | `movement_type` | `text` | ні | — |
| `stock_movements` | `master_id` | `bigint` | ні | — |
| `stock_movements` | `moved_at` | `timestamp with time zone` | ні | `clock_timestamp()` |
| `stock_movements` | `received_part_id` | `bigint` | так | — |
| `stock_movements` | `received_qty` | `integer` | так | — |
| `stock_movements` | `reservation_id` | `bigint` | так | — |
| `stock_movements` | `reason` | `text` | так | — |
| `warehouse_stock` | `part_id` | `bigint` | ні | — |
| `warehouse_stock` | `physical_qty` | `integer` | ні | `0` |
| `warehouse_stock` | `reserved_qty` | `integer` | ні | `0` |
| `warranty_claim_batch_allocations` | `repair_id` | `bigint` | ні | — |
| `warranty_claim_batch_allocations` | `batch_id` | `bigint` | ні | — |
| `warranty_claim_batch_allocations` | `qty` | `integer` | ні | — |
| `warranty_claims` | `repair_id` | `bigint` | ні | — |
| `warranty_claims` | `repair_part_id` | `bigint` | так | — |
| `warranty_claims` | `repair_service_id` | `bigint` | так | — |
| `warranty_claims` | `claimed_qty` | `integer` | ні | `1` |

## CHECK, первинні, унікальні й зовнішні ключі

| Таблиця | Обмеження | Визначення |
|---|---|---|
| `api_employees` | `api_employees_password_hash_check` | `CHECK ((octet_length(password_hash) = 32))` |
| `api_employees` | `api_employees_password_salt_check` | `CHECK ((octet_length(password_salt) = 16))` |
| `api_employees` | `api_employees_role_name_check` | `CHECK ((role_name = ANY (ARRAY['app_receptionist'::text, 'app_master'::text, 'app_warehouse'::text, 'app_readonly'::text])))` |
| `api_employees` | `api_employees_username_check` | `CHECK ((username ~ '^[a-z0-9][a-z0-9_.-]{2,63}$'::text))` |
| `api_employees` | `api_employees_master_id_fkey` | `FOREIGN KEY (master_id) REFERENCES masters(id)` |
| `api_employees` | `api_employees_pkey` | `PRIMARY KEY (id)` |
| `api_employees` | `api_employees_username_key` | `UNIQUE (username)` |
| `app_master_identities` | `app_master_identities_master_id_fkey` | `FOREIGN KEY (master_id) REFERENCES masters(id)` |
| `app_master_identities` | `app_master_identities_pkey` | `PRIMARY KEY (login_role)` |
| `clients` | `clients_full_name_check` | `CHECK ((btrim(full_name) <> ''::text))` |
| `clients` | `clients_phone_check` | `CHECK ((btrim(phone) <> ''::text))` |
| `clients` | `clients_pkey` | `PRIMARY KEY (id)` |
| `devices` | `devices_serial_number_check` | `CHECK ((btrim(serial_number) <> ''::text))` |
| `devices` | `devices_model_id_fkey` | `FOREIGN KEY (model_id) REFERENCES laptop_models(id)` |
| `devices` | `devices_pkey` | `PRIMARY KEY (id)` |
| `devices` | `devices_serial_number_key` | `UNIQUE (serial_number)` |
| `diagnostics` | `diagnostics_findings_check` | `CHECK ((btrim(findings) <> ''::text))` |
| `diagnostics` | `diagnostics_master_id_fkey` | `FOREIGN KEY (master_id) REFERENCES masters(id)` |
| `diagnostics` | `diagnostics_repair_id_fkey` | `FOREIGN KEY (repair_id) REFERENCES repair_orders(id)` |
| `diagnostics` | `diagnostics_pkey` | `PRIMARY KEY (id)` |
| `estimate_items` | `estimate_items_check` | `CHECK ((((position_type = 'SERVICE'::text) AND (service_id IS NOT NULL) AND (part_id IS NULL)) OR ((position_type = 'PART'::text) AND (part_id IS NOT NULL) AND (service_id IS NULL))))` |
| `estimate_items` | `estimate_items_position_type_check` | `CHECK ((position_type = ANY (ARRAY['SERVICE'::text, 'PART'::text])))` |
| `estimate_items` | `estimate_items_quantity_check` | `CHECK ((quantity > 0))` |
| `estimate_items` | `estimate_items_unit_price_check` | `CHECK ((unit_price >= (0)::numeric))` |
| `estimate_items` | `estimate_items_estimate_version_id_fkey` | `FOREIGN KEY (estimate_version_id) REFERENCES estimate_versions(id)` |
| `estimate_items` | `estimate_items_part_id_fkey` | `FOREIGN KEY (part_id) REFERENCES parts_catalog(id)` |
| `estimate_items` | `estimate_items_service_id_fkey` | `FOREIGN KEY (service_id) REFERENCES services_catalog(id)` |
| `estimate_items` | `estimate_items_pkey` | `PRIMARY KEY (id)` |
| `estimate_versions` | `estimate_versions_check` | `CHECK ((finalized_at >= created_at))` |
| `estimate_versions` | `estimate_versions_check1` | `CHECK (((approved_at IS NULL) OR ((finalized_at IS NOT NULL) AND (approved_at >= finalized_at))))` |
| `estimate_versions` | `estimate_versions_check2` | `CHECK (((NOT is_approved) OR (approved_at IS NOT NULL)))` |
| `estimate_versions` | `estimate_versions_comment_check` | `CHECK ((btrim(comment) <> ''::text))` |
| `estimate_versions` | `estimate_versions_total_parts_amount_check` | `CHECK ((total_parts_amount >= (0)::numeric))` |
| `estimate_versions` | `estimate_versions_total_services_amount_check` | `CHECK ((total_services_amount >= (0)::numeric))` |
| `estimate_versions` | `estimate_versions_version_number_check` | `CHECK ((version_number > 0))` |
| `estimate_versions` | `estimate_versions_approved_by_master_id_fkey` | `FOREIGN KEY (approved_by_master_id) REFERENCES masters(id)` |
| `estimate_versions` | `estimate_versions_created_by_master_id_fkey` | `FOREIGN KEY (created_by_master_id) REFERENCES masters(id)` |
| `estimate_versions` | `estimate_versions_repair_order_id_fkey` | `FOREIGN KEY (repair_order_id) REFERENCES repair_orders(id)` |
| `estimate_versions` | `estimate_versions_pkey` | `PRIMARY KEY (id)` |
| `estimate_versions` | `estimate_versions_repair_order_id_version_number_key` | `UNIQUE (repair_order_id, version_number)` |
| `idempotency_keys` | `idempotency_keys_operation_check` | `CHECK ((operation = ANY (ARRAY['reserve-part'::text, 'warranty-claim'::text])))` |
| `idempotency_keys` | `idempotency_keys_request_body_check` | `CHECK ((jsonb_typeof(request_body) = 'object'::text))` |
| `idempotency_keys` | `idempotency_keys_request_key_check` | `CHECK ((((length(request_key) >= 1) AND (length(request_key) <= 200)) AND (request_key = btrim(request_key))))` |
| `idempotency_keys` | `idempotency_keys_response_body_check` | `CHECK ((jsonb_typeof(response_body) = 'object'::text))` |
| `idempotency_keys` | `idempotency_keys_pkey` | `PRIMARY KEY (operation, request_key)` |
| `laptop_models` | `laptop_models_pkey` | `PRIMARY KEY (id)` |
| `laptop_models` | `laptop_models_manufacturer_model_code_key` | `UNIQUE (manufacturer, model_code)` |
| `masters` | `masters_pkey` | `PRIMARY KEY (id)` |
| `masters` | `masters_email_key` | `UNIQUE (email)` |
| `part_reservations` | `part_reservations_check` | `CHECK (((state = 'ACTIVE'::text) = (closed_at IS NULL)))` |
| `part_reservations` | `part_reservations_check1` | `CHECK ((closed_at >= reserved_at))` |
| `part_reservations` | `part_reservations_qty_check` | `CHECK ((qty > 0))` |
| `part_reservations` | `part_reservations_state_check` | `CHECK ((state = ANY (ARRAY['ACTIVE'::text, 'INSTALLED'::text, 'RELEASED'::text, 'RETURNED'::text, 'CANCELLED'::text])))` |
| `part_reservations` | `part_reservations_part_id_fkey` | `FOREIGN KEY (part_id) REFERENCES warehouse_stock(part_id)` |
| `part_reservations` | `part_reservations_repair_id_fkey` | `FOREIGN KEY (repair_id) REFERENCES repair_orders(id)` |
| `part_reservations` | `part_reservations_pkey` | `PRIMARY KEY (id)` |
| `parts_catalog` | `parts_catalog_list_price_check` | `CHECK ((list_price >= (0)::numeric))` |
| `parts_catalog` | `parts_catalog_warranty_days_check` | `CHECK ((warranty_days >= 0))` |
| `parts_catalog` | `parts_catalog_pkey` | `PRIMARY KEY (id)` |
| `parts_catalog` | `parts_catalog_sku_key` | `UNIQUE (sku)` |
| `repair_assignment_history` | `repair_assignment_history_check` | `CHECK ((old_master_id IS DISTINCT FROM new_master_id))` |
| `repair_assignment_history` | `repair_assignment_history_changed_by_master_id_fkey` | `FOREIGN KEY (changed_by_master_id) REFERENCES masters(id)` |
| `repair_assignment_history` | `repair_assignment_history_new_master_id_fkey` | `FOREIGN KEY (new_master_id) REFERENCES masters(id)` |
| `repair_assignment_history` | `repair_assignment_history_old_master_id_fkey` | `FOREIGN KEY (old_master_id) REFERENCES masters(id)` |
| `repair_assignment_history` | `repair_assignment_history_repair_order_id_fkey` | `FOREIGN KEY (repair_order_id) REFERENCES repair_orders(id)` |
| `repair_assignment_history` | `repair_assignment_history_pkey` | `PRIMARY KEY (id)` |
| `repair_orders` | `repair_orders_check` | `CHECK (((status = ANY (ARRAY['ISSUED'::text, 'CANCELLED'::text])) = (closed_at IS NOT NULL)))` |
| `repair_orders` | `repair_orders_check1` | `CHECK ((closed_at >= opened_at))` |
| `repair_orders` | `repair_orders_complaint_check` | `CHECK ((btrim(complaint) <> ''::text))` |
| `repair_orders` | `repair_orders_row_version_check` | `CHECK ((row_version > 0))` |
| `repair_orders` | `repair_orders_status_check` | `CHECK ((status = ANY (ARRAY['RECEIVED'::text, 'DIAGNOSIS'::text, 'WAITING_PARTS'::text, 'IN_REPAIR'::text, 'READY'::text, 'ISSUED'::text, 'CANCELLED'::text])))` |
| `repair_orders` | `repair_orders_client_id_fkey` | `FOREIGN KEY (client_id) REFERENCES clients(id)` |
| `repair_orders` | `repair_orders_device_id_fkey` | `FOREIGN KEY (device_id) REFERENCES devices(id)` |
| `repair_orders` | `repair_orders_master_id_fkey` | `FOREIGN KEY (master_id) REFERENCES masters(id)` |
| `repair_orders` | `repair_orders_pkey` | `PRIMARY KEY (id)` |
| `repair_part_batch_allocations` | `repair_part_batch_allocations_qty_check` | `CHECK ((qty > 0))` |
| `repair_part_batch_allocations` | `repair_part_batch_allocations_batch_id_fkey` | `FOREIGN KEY (batch_id) REFERENCES stock_batches(id)` |
| `repair_part_batch_allocations` | `repair_part_batch_allocations_repair_part_id_fkey` | `FOREIGN KEY (repair_part_id) REFERENCES repair_parts(id)` |
| `repair_part_batch_allocations` | `repair_part_batch_allocations_pkey` | `PRIMARY KEY (repair_part_id, batch_id)` |
| `repair_part_needs` | `repair_part_needs_needed_qty_check` | `CHECK ((needed_qty > 0))` |
| `repair_part_needs` | `repair_part_needs_part_id_fkey` | `FOREIGN KEY (part_id) REFERENCES parts_catalog(id)` |
| `repair_part_needs` | `repair_part_needs_repair_id_fkey` | `FOREIGN KEY (repair_id) REFERENCES repair_orders(id)` |
| `repair_part_needs` | `repair_part_needs_pkey` | `PRIMARY KEY (repair_id, part_id)` |
| `repair_parts` | `repair_parts_actual_parts_cost_check` | `CHECK (((actual_parts_cost >= (0)::numeric) AND (actual_parts_cost < 'Infinity'::numeric)))` |
| `repair_parts` | `repair_parts_check` | `CHECK ((warranty_until >= ((installed_at AT TIME ZONE 'Europe/Kyiv'::text))::date))` |
| `repair_parts` | `repair_parts_unit_price_check` | `CHECK ((unit_price >= (0)::numeric))` |
| `repair_parts` | `repair_parts_reservation_id_fkey` | `FOREIGN KEY (reservation_id) REFERENCES part_reservations(id)` |
| `repair_parts` | `repair_parts_pkey` | `PRIMARY KEY (id)` |
| `repair_parts` | `repair_parts_reservation_id_key` | `UNIQUE (reservation_id)` |
| `repair_services` | `repair_services_unit_price_check` | `CHECK ((unit_price >= (0)::numeric))` |
| `repair_services` | `repair_services_warranty_days_check` | `CHECK ((warranty_days >= 0))` |
| `repair_services` | `repair_services_master_id_fkey` | `FOREIGN KEY (master_id) REFERENCES masters(id)` |
| `repair_services` | `repair_services_repair_id_fkey` | `FOREIGN KEY (repair_id) REFERENCES repair_orders(id)` |
| `repair_services` | `repair_services_service_id_fkey` | `FOREIGN KEY (service_id) REFERENCES services_catalog(id)` |
| `repair_services` | `repair_services_pkey` | `PRIMARY KEY (id)` |
| `repair_status_history` | `repair_status_history_check` | `CHECK ((old_status IS DISTINCT FROM new_status))` |
| `repair_status_history` | `repair_status_history_new_status_check` | `CHECK ((new_status = ANY (ARRAY['RECEIVED'::text, 'DIAGNOSIS'::text, 'WAITING_PARTS'::text, 'IN_REPAIR'::text, 'READY'::text, 'ISSUED'::text, 'CANCELLED'::text])))` |
| `repair_status_history` | `repair_status_history_old_status_check` | `CHECK ((old_status = ANY (ARRAY['RECEIVED'::text, 'DIAGNOSIS'::text, 'WAITING_PARTS'::text, 'IN_REPAIR'::text, 'READY'::text, 'ISSUED'::text, 'CANCELLED'::text])))` |
| `repair_status_history` | `repair_status_history_changed_by_master_id_fkey` | `FOREIGN KEY (changed_by_master_id) REFERENCES masters(id)` |
| `repair_status_history` | `repair_status_history_repair_order_id_fkey` | `FOREIGN KEY (repair_order_id) REFERENCES repair_orders(id)` |
| `repair_status_history` | `repair_status_history_pkey` | `PRIMARY KEY (id)` |
| `services_catalog` | `services_catalog_list_price_check` | `CHECK ((list_price >= (0)::numeric))` |
| `services_catalog` | `services_catalog_warranty_days_check` | `CHECK ((warranty_days >= 0))` |
| `services_catalog` | `services_catalog_pkey` | `PRIMARY KEY (id)` |
| `services_catalog` | `services_catalog_service_code_key` | `UNIQUE (service_code)` |
| `stock_batches` | `stock_batches_check` | `CHECK (((remaining_qty >= 0) AND (remaining_qty <= initial_qty)))` |
| `stock_batches` | `stock_batches_initial_qty_check` | `CHECK ((initial_qty > 0))` |
| `stock_batches` | `stock_batches_invoice_number_check` | `CHECK ((btrim(invoice_number) <> ''::text))` |
| `stock_batches` | `stock_batches_purchase_cost_check` | `CHECK (((purchase_cost >= (0)::numeric) AND (purchase_cost < 'Infinity'::numeric)))` |
| `stock_batches` | `stock_batches_supplier_check` | `CHECK ((btrim(supplier) <> ''::text))` |
| `stock_batches` | `stock_batches_part_id_fkey` | `FOREIGN KEY (part_id) REFERENCES warehouse_stock(part_id)` |
| `stock_batches` | `stock_batches_receipt_movement_id_fkey` | `FOREIGN KEY (receipt_movement_id) REFERENCES stock_movements(id)` |
| `stock_batches` | `stock_batches_pkey` | `PRIMARY KEY (id)` |
| `stock_batches` | `stock_batches_receipt_movement_id_key` | `UNIQUE (receipt_movement_id)` |
| `stock_movements` | `stock_movements_check` | `CHECK ((((movement_type = 'RECEIPT'::text) AND (received_part_id IS NOT NULL) AND (received_qty IS NOT NULL) AND (reservation_id IS NULL)) OR ((movement_type <> 'RECEIPT'::text) AND (received_part_id IS NULL) AND (received_qty IS NULL) AND (reservation_id IS NOT NULL))))` |
| `stock_movements` | `stock_movements_check1` | `CHECK (((reason IS NULL) OR ((movement_type = 'RETURN'::text) AND (btrim(reason) <> ''::text))))` |
| `stock_movements` | `stock_movements_movement_type_check` | `CHECK ((movement_type = ANY (ARRAY['RECEIPT'::text, 'RESERVATION'::text, 'WRITE_OFF'::text, 'RETURN'::text])))` |
| `stock_movements` | `stock_movements_received_qty_check` | `CHECK ((received_qty > 0))` |
| `stock_movements` | `stock_movements_master_id_fkey` | `FOREIGN KEY (master_id) REFERENCES masters(id)` |
| `stock_movements` | `stock_movements_received_part_id_fkey` | `FOREIGN KEY (received_part_id) REFERENCES warehouse_stock(part_id)` |
| `stock_movements` | `stock_movements_reservation_id_fkey` | `FOREIGN KEY (reservation_id) REFERENCES part_reservations(id)` |
| `stock_movements` | `stock_movements_pkey` | `PRIMARY KEY (id)` |
| `stock_movements` | `stock_movements_reservation_id_movement_type_key` | `UNIQUE (reservation_id, movement_type)` |
| `warehouse_stock` | `warehouse_stock_check` | `CHECK (((physical_qty >= 0) AND (reserved_qty >= 0) AND (reserved_qty <= physical_qty)))` |
| `warehouse_stock` | `warehouse_stock_part_id_fkey` | `FOREIGN KEY (part_id) REFERENCES parts_catalog(id)` |
| `warehouse_stock` | `warehouse_stock_pkey` | `PRIMARY KEY (part_id)` |
| `warranty_claim_batch_allocations` | `warranty_claim_batch_allocations_qty_check` | `CHECK ((qty > 0))` |
| `warranty_claim_batch_allocations` | `warranty_claim_batch_allocations_batch_id_fkey` | `FOREIGN KEY (batch_id) REFERENCES stock_batches(id)` |
| `warranty_claim_batch_allocations` | `warranty_claim_batch_allocations_repair_id_fkey` | `FOREIGN KEY (repair_id) REFERENCES warranty_claims(repair_id)` |
| `warranty_claim_batch_allocations` | `warranty_claim_batch_allocations_pkey` | `PRIMARY KEY (repair_id, batch_id)` |
| `warranty_claims` | `warranty_claims_check` | `CHECK ((num_nonnulls(repair_part_id, repair_service_id) = 1))` |
| `warranty_claims` | `warranty_claims_check1` | `CHECK (((repair_service_id IS NULL) OR (claimed_qty = 1)))` |
| `warranty_claims` | `warranty_claims_claimed_qty_check` | `CHECK ((claimed_qty > 0))` |
| `warranty_claims` | `warranty_claims_repair_id_fkey` | `FOREIGN KEY (repair_id) REFERENCES repair_orders(id)` |
| `warranty_claims` | `warranty_claims_repair_part_id_fkey` | `FOREIGN KEY (repair_part_id) REFERENCES repair_parts(id)` |
| `warranty_claims` | `warranty_claims_repair_service_id_fkey` | `FOREIGN KEY (repair_service_id) REFERENCES repair_services(id)` |
| `warranty_claims` | `warranty_claims_pkey` | `PRIMARY KEY (repair_id)` |
| `warranty_claims` | `warranty_claims_repair_part_id_key` | `UNIQUE (repair_part_id)` |
| `warranty_claims` | `warranty_claims_repair_service_id_key` | `UNIQUE (repair_service_id)` |

## Унікальні індекси

Перелік включає індекси первинних ключів і частковий індекс погодженого кошторису.

| Таблиця | Індекс | Визначення |
|---|---|---|
| `api_employees` | `api_employees_pkey` | `CREATE UNIQUE INDEX api_employees_pkey ON public.api_employees USING btree (id)` |
| `api_employees` | `api_employees_username_key` | `CREATE UNIQUE INDEX api_employees_username_key ON public.api_employees USING btree (username)` |
| `app_master_identities` | `app_master_identities_pkey` | `CREATE UNIQUE INDEX app_master_identities_pkey ON public.app_master_identities USING btree (login_role)` |
| `clients` | `clients_pkey` | `CREATE UNIQUE INDEX clients_pkey ON public.clients USING btree (id)` |
| `devices` | `devices_pkey` | `CREATE UNIQUE INDEX devices_pkey ON public.devices USING btree (id)` |
| `devices` | `devices_serial_number_key` | `CREATE UNIQUE INDEX devices_serial_number_key ON public.devices USING btree (serial_number)` |
| `diagnostics` | `diagnostics_pkey` | `CREATE UNIQUE INDEX diagnostics_pkey ON public.diagnostics USING btree (id)` |
| `estimate_items` | `estimate_items_pkey` | `CREATE UNIQUE INDEX estimate_items_pkey ON public.estimate_items USING btree (id)` |
| `estimate_versions` | `estimate_versions_one_approved_idx` | `CREATE UNIQUE INDEX estimate_versions_one_approved_idx ON public.estimate_versions USING btree (repair_order_id) WHERE (is_approved = true)` |
| `estimate_versions` | `estimate_versions_pkey` | `CREATE UNIQUE INDEX estimate_versions_pkey ON public.estimate_versions USING btree (id)` |
| `estimate_versions` | `estimate_versions_repair_order_id_version_number_key` | `CREATE UNIQUE INDEX estimate_versions_repair_order_id_version_number_key ON public.estimate_versions USING btree (repair_order_id, version_number)` |
| `idempotency_keys` | `idempotency_keys_pkey` | `CREATE UNIQUE INDEX idempotency_keys_pkey ON public.idempotency_keys USING btree (operation, request_key)` |
| `laptop_models` | `laptop_models_manufacturer_model_code_key` | `CREATE UNIQUE INDEX laptop_models_manufacturer_model_code_key ON public.laptop_models USING btree (manufacturer, model_code)` |
| `laptop_models` | `laptop_models_pkey` | `CREATE UNIQUE INDEX laptop_models_pkey ON public.laptop_models USING btree (id)` |
| `masters` | `masters_email_key` | `CREATE UNIQUE INDEX masters_email_key ON public.masters USING btree (email)` |
| `masters` | `masters_pkey` | `CREATE UNIQUE INDEX masters_pkey ON public.masters USING btree (id)` |
| `part_reservations` | `part_reservations_pkey` | `CREATE UNIQUE INDEX part_reservations_pkey ON public.part_reservations USING btree (id)` |
| `parts_catalog` | `parts_catalog_pkey` | `CREATE UNIQUE INDEX parts_catalog_pkey ON public.parts_catalog USING btree (id)` |
| `parts_catalog` | `parts_catalog_sku_key` | `CREATE UNIQUE INDEX parts_catalog_sku_key ON public.parts_catalog USING btree (sku)` |
| `repair_assignment_history` | `repair_assignment_history_pkey` | `CREATE UNIQUE INDEX repair_assignment_history_pkey ON public.repair_assignment_history USING btree (id)` |
| `repair_orders` | `repair_orders_pkey` | `CREATE UNIQUE INDEX repair_orders_pkey ON public.repair_orders USING btree (id)` |
| `repair_part_batch_allocations` | `repair_part_batch_allocations_pkey` | `CREATE UNIQUE INDEX repair_part_batch_allocations_pkey ON public.repair_part_batch_allocations USING btree (repair_part_id, batch_id)` |
| `repair_part_needs` | `repair_part_needs_pkey` | `CREATE UNIQUE INDEX repair_part_needs_pkey ON public.repair_part_needs USING btree (repair_id, part_id)` |
| `repair_parts` | `repair_parts_pkey` | `CREATE UNIQUE INDEX repair_parts_pkey ON public.repair_parts USING btree (id)` |
| `repair_parts` | `repair_parts_reservation_id_key` | `CREATE UNIQUE INDEX repair_parts_reservation_id_key ON public.repair_parts USING btree (reservation_id)` |
| `repair_services` | `repair_services_pkey` | `CREATE UNIQUE INDEX repair_services_pkey ON public.repair_services USING btree (id)` |
| `repair_status_history` | `repair_status_history_pkey` | `CREATE UNIQUE INDEX repair_status_history_pkey ON public.repair_status_history USING btree (id)` |
| `services_catalog` | `services_catalog_pkey` | `CREATE UNIQUE INDEX services_catalog_pkey ON public.services_catalog USING btree (id)` |
| `services_catalog` | `services_catalog_service_code_key` | `CREATE UNIQUE INDEX services_catalog_service_code_key ON public.services_catalog USING btree (service_code)` |
| `stock_batches` | `stock_batches_pkey` | `CREATE UNIQUE INDEX stock_batches_pkey ON public.stock_batches USING btree (id)` |
| `stock_batches` | `stock_batches_receipt_movement_id_key` | `CREATE UNIQUE INDEX stock_batches_receipt_movement_id_key ON public.stock_batches USING btree (receipt_movement_id)` |
| `stock_movements` | `stock_movements_pkey` | `CREATE UNIQUE INDEX stock_movements_pkey ON public.stock_movements USING btree (id)` |
| `stock_movements` | `stock_movements_reservation_id_movement_type_key` | `CREATE UNIQUE INDEX stock_movements_reservation_id_movement_type_key ON public.stock_movements USING btree (reservation_id, movement_type)` |
| `warehouse_stock` | `warehouse_stock_pkey` | `CREATE UNIQUE INDEX warehouse_stock_pkey ON public.warehouse_stock USING btree (part_id)` |
| `warranty_claim_batch_allocations` | `warranty_claim_batch_allocations_pkey` | `CREATE UNIQUE INDEX warranty_claim_batch_allocations_pkey ON public.warranty_claim_batch_allocations USING btree (repair_id, batch_id)` |
| `warranty_claims` | `warranty_claims_pkey` | `CREATE UNIQUE INDEX warranty_claims_pkey ON public.warranty_claims USING btree (repair_id)` |
| `warranty_claims` | `warranty_claims_repair_part_id_key` | `CREATE UNIQUE INDEX warranty_claims_repair_part_id_key ON public.warranty_claims USING btree (repair_part_id)` |
| `warranty_claims` | `warranty_claims_repair_service_id_key` | `CREATE UNIQUE INDEX warranty_claims_repair_service_id_key ON public.warranty_claims USING btree (repair_service_id)` |

## Індекси доступу

| Таблиця | Індекс | Визначення |
|---|---|---|
| `api_employees` | `api_employees_master_idx` | `CREATE INDEX api_employees_master_idx ON public.api_employees USING btree (master_id)` |
| `app_master_identities` | `app_master_identities_master_idx` | `CREATE INDEX app_master_identities_master_idx ON public.app_master_identities USING btree (master_id)` |
| `clients` | `clients_phone_idx` | `CREATE INDEX clients_phone_idx ON public.clients USING btree (phone)` |
| `devices` | `devices_model_idx` | `CREATE INDEX devices_model_idx ON public.devices USING btree (model_id)` |
| `devices` | `devices_serial_trgm_idx` | `CREATE INDEX devices_serial_trgm_idx ON public.devices USING gin (serial_number gin_trgm_ops)` |
| `diagnostics` | `diagnostics_findings_search_idx` | `CREATE INDEX diagnostics_findings_search_idx ON public.diagnostics USING gin (findings_search)` |
| `diagnostics` | `diagnostics_findings_trgm_idx` | `CREATE INDEX diagnostics_findings_trgm_idx ON public.diagnostics USING gin (lower(findings) gin_trgm_ops)` |
| `diagnostics` | `diagnostics_master_idx` | `CREATE INDEX diagnostics_master_idx ON public.diagnostics USING btree (master_id)` |
| `diagnostics` | `diagnostics_repair_idx` | `CREATE INDEX diagnostics_repair_idx ON public.diagnostics USING btree (repair_id, diagnosed_at)` |
| `estimate_items` | `estimate_items_part_idx` | `CREATE INDEX estimate_items_part_idx ON public.estimate_items USING btree (part_id) WHERE (part_id IS NOT NULL)` |
| `estimate_items` | `estimate_items_service_idx` | `CREATE INDEX estimate_items_service_idx ON public.estimate_items USING btree (service_id) WHERE (service_id IS NOT NULL)` |
| `estimate_items` | `estimate_items_version_idx` | `CREATE INDEX estimate_items_version_idx ON public.estimate_items USING btree (estimate_version_id)` |
| `estimate_versions` | `estimate_versions_approved_by_idx` | `CREATE INDEX estimate_versions_approved_by_idx ON public.estimate_versions USING btree (approved_by_master_id)` |
| `estimate_versions` | `estimate_versions_master_idx` | `CREATE INDEX estimate_versions_master_idx ON public.estimate_versions USING btree (created_by_master_id)` |
| `part_reservations` | `part_reservations_installed_order_idx` | `CREATE INDEX part_reservations_installed_order_idx ON public.part_reservations USING btree (repair_id, id) WHERE (state = 'INSTALLED'::text)` |
| `part_reservations` | `part_reservations_part_idx` | `CREATE INDEX part_reservations_part_idx ON public.part_reservations USING btree (part_id)` |
| `part_reservations` | `part_reservations_repair_part_idx` | `CREATE INDEX part_reservations_repair_part_idx ON public.part_reservations USING btree (repair_id, part_id)` |
| `repair_assignment_history` | `repair_assignment_history_actor_idx` | `CREATE INDEX repair_assignment_history_actor_idx ON public.repair_assignment_history USING btree (changed_by_master_id)` |
| `repair_assignment_history` | `repair_assignment_history_new_master_idx` | `CREATE INDEX repair_assignment_history_new_master_idx ON public.repair_assignment_history USING btree (new_master_id)` |
| `repair_assignment_history` | `repair_assignment_history_old_master_idx` | `CREATE INDEX repair_assignment_history_old_master_idx ON public.repair_assignment_history USING btree (old_master_id)` |
| `repair_assignment_history` | `repair_assignment_history_order_time_idx` | `CREATE INDEX repair_assignment_history_order_time_idx ON public.repair_assignment_history USING btree (repair_order_id, changed_at, id)` |
| `repair_orders` | `repair_orders_client_idx` | `CREATE INDEX repair_orders_client_idx ON public.repair_orders USING btree (client_id)` |
| `repair_orders` | `repair_orders_closed_at_idx` | `CREATE INDEX repair_orders_closed_at_idx ON public.repair_orders USING btree (closed_at DESC, id) WHERE (status = ANY (ARRAY['ISSUED'::text, 'CANCELLED'::text]))` |
| `repair_orders` | `repair_orders_complaint_search_idx` | `CREATE INDEX repair_orders_complaint_search_idx ON public.repair_orders USING gin (complaint_search) WHERE (status = 'ISSUED'::text)` |
| `repair_orders` | `repair_orders_complaint_trgm_idx` | `CREATE INDEX repair_orders_complaint_trgm_idx ON public.repair_orders USING gin (lower(complaint) gin_trgm_ops) WHERE (status = 'ISSUED'::text)` |
| `repair_orders` | `repair_orders_device_time_idx` | `CREATE INDEX repair_orders_device_time_idx ON public.repair_orders USING btree (device_id, opened_at DESC)` |
| `repair_orders` | `repair_orders_issued_device_idx` | `CREATE INDEX repair_orders_issued_device_idx ON public.repair_orders USING btree (device_id, closed_at DESC, id) WHERE (status = 'ISSUED'::text)` |
| `repair_orders` | `repair_orders_master_idx` | `CREATE INDEX repair_orders_master_idx ON public.repair_orders USING btree (master_id)` |
| `repair_orders` | `repair_orders_status_time_idx` | `CREATE INDEX repair_orders_status_time_idx ON public.repair_orders USING btree (status, opened_at DESC)` |
| `repair_part_batch_allocations` | `repair_part_batch_allocations_batch_idx` | `CREATE INDEX repair_part_batch_allocations_batch_idx ON public.repair_part_batch_allocations USING btree (batch_id, repair_part_id)` |
| `repair_part_needs` | `repair_part_needs_part_idx` | `CREATE INDEX repair_part_needs_part_idx ON public.repair_part_needs USING btree (part_id)` |
| `repair_services` | `repair_services_master_idx` | `CREATE INDEX repair_services_master_idx ON public.repair_services USING btree (master_id)` |
| `repair_services` | `repair_services_repair_idx` | `CREATE INDEX repair_services_repair_idx ON public.repair_services USING btree (repair_id, performed_at)` |
| `repair_services` | `repair_services_service_idx` | `CREATE INDEX repair_services_service_idx ON public.repair_services USING btree (service_id)` |
| `repair_status_history` | `repair_status_history_actor_idx` | `CREATE INDEX repair_status_history_actor_idx ON public.repair_status_history USING btree (changed_by_master_id)` |
| `repair_status_history` | `repair_status_history_order_time_idx` | `CREATE INDEX repair_status_history_order_time_idx ON public.repair_status_history USING btree (repair_order_id, changed_at, id)` |
| `stock_batches` | `stock_batches_fifo_idx` | `CREATE INDEX stock_batches_fifo_idx ON public.stock_batches USING btree (part_id, received_at, id) WHERE (remaining_qty > 0)` |
| `stock_batches` | `stock_batches_part_idx` | `CREATE INDEX stock_batches_part_idx ON public.stock_batches USING btree (part_id)` |
| `stock_movements` | `stock_movements_master_idx` | `CREATE INDEX stock_movements_master_idx ON public.stock_movements USING btree (master_id)` |
| `stock_movements` | `stock_movements_received_part_idx` | `CREATE INDEX stock_movements_received_part_idx ON public.stock_movements USING btree (received_part_id, moved_at)` |
| `warranty_claim_batch_allocations` | `warranty_claim_batch_allocations_batch_idx` | `CREATE INDEX warranty_claim_batch_allocations_batch_idx ON public.warranty_claim_batch_allocations USING btree (batch_id)` |

## Політики Row-Level Security

| Таблиця | Політика | Команда | Ролі | Умова |
|---|---|---|---|---|
| `diagnostics` | `diagnostics_master_read` | `SELECT` | `app_master` | `(master_id = ( SELECT session_master_id() AS session_master_id))` |
| `diagnostics` | `diagnostics_staff_read` | `SELECT` | `app_gateway, app_readonly, app_receptionist` | `true` |

## Представлення

- `v_device_full_history`
- `v_orders_waiting_parts`
- `v_parts_warranty_return_rate`
- `v_repair_estimates_comparison`
- `v_repair_orders`
- `v_repair_profitability`
- `v_repair_stage_durations`
- `v_stock_movement_details`
- `v_supplier_defect_rate`
- `v_warehouse_available_stock`
