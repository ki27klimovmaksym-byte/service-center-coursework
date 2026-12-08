"""Наскрізні HTTP-перевірки через curl на окремій демонстраційній БД."""

import json
import os
import secrets
import subprocess
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlencode
from uuid import uuid4

from backend.provision_employee import provision


PORT = os.environ.get("SERVICE_CENTER_API_PORT", "58000")
BASE = f"http://127.0.0.1:{PORT}"
ACCOUNTS = {}


def db_query(statement):
    command = ["docker", "compose", "exec", "-T", "db", "psql", "-XqAt",
               "-U", "service_center", "-d", "service_center", "-v", "ON_ERROR_STOP=1", "-c", statement]
    return subprocess.run(command, capture_output=True, check=True, text=True, timeout=15).stdout.strip()


def provision_fixtures():
    first, second = map(int, db_query("SELECT id FROM masters ORDER BY full_name, id LIMIT 2").splitlines())
    for name, master_id, role in (
        ("reception", first, "app_receptionist"),
        ("tech", first, "app_master"),
        ("warehouse", second, "app_warehouse"),
        ("warehouse-alt", first, "app_warehouse"),
        ("readonly", second, "app_readonly"),
    ):
        username, password = f"test-{name}", secrets.token_urlsafe(20)
        provision(username, master_id, role, password)
        ACCOUNTS[name] = (username, password)


def default_employee(method, path):
    if path == "/health":
        return None
    if method == "POST" and path.endswith(("/reserve-part", "/release", "/stock/receipts")):
        return "warehouse"
    if (method == "POST" and path.endswith(("/install", "/estimates"))) or (method == "PATCH" and "/items/" in path):
        return "tech"
    return "reception"


def change_status(order_path, status, expected=200):
    version = request("GET", order_path)["row_version"]
    return request("PATCH", f"{order_path}/status", {"status": status, "expected_version": version}, expected)



def request(method, path, body=None, expected=200, headers=None, employee="default"):
    command = ["curl", "--silent", "--show-error", "--max-time", "15",
               "--write-out", "\n%{http_code}", "--request", method, f"{BASE}{path}"]
    if employee == "default":
        employee = default_employee(method, path)
    if employee is not None:
        username, password = ACCOUNTS[employee] if isinstance(employee, str) else employee
        command += ["--user", f"{username}:{password}"]
    if body is not None:
        command += ["--header", "Content-Type: application/json", "--data", json.dumps(body)]
    for key, value in (headers or {}).items():
        command += ["--header", f"{key}: {value}"]
    output = subprocess.run(command, check=True, capture_output=True, text=True).stdout
    payload, code = output.rsplit("\n", 1)
    result = json.loads(payload)
    allowed = expected if isinstance(expected, tuple) else (expected,)
    assert int(code) in allowed, f"{method} {path}: очікували {expected}, отримали {code}: {result}"
    return result


def test_workflow():
    assert request("GET", "/health")["status"] == "ok"
    request("GET", "/api/me", expected=401, employee=None)
    assert request("GET", "/api/me") == {"role": "app_receptionist"}
    assert request("GET", "/api/me", employee="readonly") == {"role": "app_readonly"}
    request("GET", "/api/catalogs", expected=401, employee=None)
    request("GET", "/api/catalogs", expected=401, employee=("test-reception", "invalid-password"))
    catalogs = request("GET", "/api/catalogs")
    assert set(catalogs) == {"devices", "clients", "masters", "services", "parts"}
    assert all(catalogs.values())
    device = next(row for row in catalogs["devices"] if row["serial_number"] == "SC-NB-001")
    client = catalogs["clients"][0]
    master, other_master = catalogs["masters"][:2]
    part = next(row for row in catalogs["parts"] if row["sku"] == "SSD-980PRO-1TB")
    service = next(row for row in catalogs["services"] if row["service_code"] == "SSD-FIT")
    assert part["available_qty"] == 1, "Для тесту потрібна початкова демонстраційна БД."

    tag = uuid4().hex[:8]
    base_order = {
        "device_id": device["id"], "client_id": client["id"],
        "assigned_master_id": master["id"],
        "complaint": f"HTTP тест {tag}: SSD не визначається",
    }
    request("POST", "/api/orders", base_order, 403, employee="readonly")
    request("POST", "/api/orders", {**base_order, "actor_master_id": other_master["id"]}, 422)
    bad_order = {**base_order, "device_id": 9223372036854775807}
    error = request("POST", "/api/orders", bad_order, 400)
    assert error["sqlstate"] == "23503" and "foreign key" in error["message"]
    request("POST", "/api/orders/9223372036854775808/reserve-part", {
        "part_id": part["id"], "quantity": 1,
    }, 422)

    order = request("POST", "/api/orders", base_order, 201)
    order_id = order["id"]
    order_path = f"/api/orders/{order_id}"
    assert order["status"] == "RECEIVED"
    assert order["row_version"] == 1
    filters = urlencode({"status": "RECEIVED", "serial_number": "nb-001"})
    received = request("GET", f"/api/orders?{filters}")
    assert any(row["id"] == order_id for row in received)
    assert all(row["status"] == "RECEIVED" and "NB-001" in row["serial_number"] for row in received)
    assert not request("GET", "/api/orders?serial_number=missing-device")

    request("PATCH", f"{order_path}/status", {"status": "DIAGNOSIS"}, 422)
    request("PATCH", f"{order_path}/status", {
        "assigned_master_id": other_master["id"], "expected_version": 1,
    }, 403, employee="tech")
    error = change_status(order_path, "ISSUED", 409)
    assert error == {"message": "Некоректний перехід статусу: RECEIVED → ISSUED", "sqlstate": "P1002"}

    def estimate(comment, estimate_price):
        return request("POST", f"{order_path}/estimates", {
            "comment": comment,
            "items": [
                {"position_type": "SERVICE", "service_id": service["id"],
                 "quantity": 2, "unit_price": "125.25"},
                {"position_type": "PART", "part_id": part["id"],
                 "quantity": 1, "unit_price": estimate_price},
            ],
        }, 201)

    first = estimate("Первинна оцінка", "2000.00")
    assert first["version_number"] == 1 and first["total_amount"] == 2250.50
    assert first["created_by_master_id"] == master["id"]
    approval = request("POST", f"/api/estimates/{first['id']}/approve")
    assert approval["is_approved"] and approval["approved_by_master_id"] == master["id"]

    error = request("POST", f"{order_path}/estimates", {
        "comment": "Помилкова позиція з двома посиланнями",
        "items": [{"position_type": "PART", "part_id": part["id"], "service_id": service["id"],
                   "quantity": 1, "unit_price": "1.00"}],
    }, 400)
    assert error["sqlstate"] == "23514" and "check constraint" in error["message"]

    patch_path = f"{order_path}/status"
    reassigned = request("PATCH", patch_path, {
        "status": "DIAGNOSIS", "assigned_master_id": other_master["id"],
        "expected_version": order["row_version"],
    })
    assert reassigned["assigned_master_id"] == other_master["id"] and reassigned["row_version"] == 2
    error = request("PATCH", patch_path, {
        "status": "IN_REPAIR", "expected_version": order["row_version"],
    }, 409)
    assert error == {"message": "Дані замовлення були змінені іншим користувачем", "sqlstate": "P1002"}

    latest = estimate("Оцінка після діагностики", "2200.00")
    assert latest["version_number"] == 2 and latest["total_amount"] == 2450.50
    assert request("POST", f"/api/estimates/{latest['id']}/approve")["is_approved"]
    card = request("GET", order_path)
    approved = next(version for version in card["estimates"] if version["is_approved"])
    item = next(item for item in approved["items"] if item["position_type"] == "PART")
    edit_path = f"/api/estimates/{approved['id']}/items/{item['id']}"
    error = request("PATCH", edit_path, {"quantity": 2, "unit_price": "1.00"}, 409)
    assert error == {
        "message": f"Позиції збереженої версії кошторису {approved['id']} не можна змінювати",
        "sqlstate": "P0001",
    }
    after_edit = request("GET", order_path)["estimates"][1]
    assert after_edit["total_amount"] == approved["total_amount"] and after_edit["items"] == approved["items"]
    comparison = request("GET", "/api/reports/v_repair_estimates_comparison")
    row = next(item for item in comparison if item["repair_order_id"] == order_id)
    assert (row["v1_id"], row["latest_version_id"], row["approved_version_id"], row["delta_amount"]) == (
        first["id"], latest["id"], latest["id"], 200,
    )

    # Дві одночасні операції мають отримати різні послідовні номери.
    with ThreadPoolExecutor(max_workers=2) as pool:
        future_a = pool.submit(estimate, "Одночасна оцінка A", "2400.00")
        future_b = pool.submit(estimate, "Одночасна оцінка B", "2500.00")
        parallel_versions = [future_a.result(), future_b.result()]
        assert sorted(row["version_number"] for row in parallel_versions) == [3, 4]
        approvals = [
            pool.submit(request, "POST", f"/api/estimates/{row['id']}/approve")
            for row in parallel_versions
        ]
        for approval in approvals:
            assert approval.result()["is_approved"]
    card = request("GET", order_path)
    assert [row["is_approved"] for row in card["estimates"][:2]] == [False, False]
    assert sum(row["is_approved"] for row in card["estimates"]) == 1

    change_status(order_path, "WAITING_PARTS")
    reserve_path = f"{order_path}/reserve-part"
    reserve_body = {"part_id": part["id"], "quantity": 1}
    reserve_key = {"Idempotency-Key": f"reserve-{tag}"}
    with ThreadPoolExecutor(max_workers=2) as pool:
        attempts = [pool.submit(request, "POST", reserve_path, reserve_body, 201, reserve_key) for _ in range(2)]
        reservation, replay = (attempt.result() for attempt in attempts)
    assert reservation == replay
    error = request("POST", reserve_path, {**reserve_body, "quantity": 2}, 409, reserve_key)
    assert error["sqlstate"] == "P1003"
    assert reservation["state"] == "ACTIVE"
    card = request("GET", order_path)
    assert [row["id"] for row in card["active_reservations"]] == [reservation["id"]]

    error = request("POST", reserve_path, reserve_body, 409)
    assert error == {
        "message": f"Недостатньо доступного залишку запчастини {part['id']}: потрібно 1, доступно 0",
        "sqlstate": "P1001",
    }
    released = request("POST", f"/api/reservations/{reservation['id']}/release", {
        "reason": "Деталь прибрано з кошторису",
    })
    assert released["state"] == "CANCELLED" and released["reason"] == "Деталь прибрано з кошторису"
    error = request("POST", f"/api/reservations/{reservation['id']}/release", {
        "reason": "Повторне скасування",
    }, 409)
    assert error == {"message": f"Резерв {reservation['id']} не активний", "sqlstate": "P0001"}
    stock = request("GET", "/api/reports/warehouse_available_stock")
    assert next(row for row in stock if row["sku"] == part["sku"])["available_qty"] == 1
    second_employee_reservation = request("POST", reserve_path, reserve_body, 201, reserve_key,
                                          employee="warehouse-alt")
    assert second_employee_reservation["id"] != reservation["id"]
    reservation = second_employee_reservation
    change_status(order_path, "IN_REPAIR")
    change_status(order_path, "READY")
    error = change_status(order_path, "ISSUED", 409)
    assert error["sqlstate"] == "P0001" and "активні резерви" in error["message"]

    installed = request("POST", f"/api/reservations/{reservation['id']}/install", None)
    assert installed["warranty_until"] and installed["reservation_id"] == reservation["id"]
    error = request("POST", f"/api/reservations/{reservation['id']}/install", None, 409)
    assert error == {"message": f"Резерв {reservation['id']} не активний", "sqlstate": "P0001"}
    issued = change_status(order_path, "ISSUED")
    assert issued["closed_at"] and issued["status"] == "ISSUED"
    claim_body = {
        **base_order, "complaint": f"HTTP тест {tag}: SSD знову не визначається", "repair_part_id": installed["id"],
    }
    claim_key = {"Idempotency-Key": f"claim-{tag}"}
    with ThreadPoolExecutor(max_workers=2) as pool:
        attempts = [pool.submit(request, "POST", "/api/warranty-claims", claim_body, 201, claim_key) for _ in range(2)]
        claim, replay = (attempt.result() for attempt in attempts)
    assert claim == replay
    assert claim["is_warranty"] and claim["original_repair_id"] == order_id
    error = request("POST", "/api/warranty-claims", {
        **base_order, "complaint": f"HTTP тест {tag}: дубль гарантії", "repair_part_id": installed["id"],
    }, 409)
    assert error["sqlstate"] == "23505" and "warranty_claims_repair_part_id_key" in error["message"]

    card = request("GET", order_path)
    assert card["device"]["serial_number"] == device["serial_number"]
    assert any(row["repair_id"] == claim["id"] for row in card["device_history"])
    assert isinstance(card["diagnostics"], list)
    assert all(len(row["items"]) == 2 for row in card["estimates"])
    assert not card["active_reservations"] and card["installed_parts"][0]["id"] == installed["id"]
    assert any(
        row["old_master_id"] == master["id"] and row["new_master_id"] == other_master["id"]
        and row["changed_by_master_id"] == master["id"]
        for row in card["assignment_history"]
    )
    assert [row["new_status"] for row in card["status_history"]] == [
        "RECEIVED", "DIAGNOSIS", "WAITING_PARTS", "IN_REPAIR", "READY", "ISSUED",
    ]
    assert len(card["stage_durations"]) == 5 and all(row["ended_at"] for row in card["stage_durations"])
    assert any(row["ended_at"] is None for row in request("GET", f"/api/orders/{claim['id']}")["stage_durations"])

    expired = next(row for row in card["device_history"] if row["event_type"] == "SERVICE"
                   and row["description"] == "Чищення системи охолодження")
    error = request("POST", "/api/warranty-claims", {
        **base_order, "repair_service_id": expired["event_id"],
    }, 409)
    assert error["sqlstate"] == "P0001" and error["message"].startswith("Гарантія закінчилася")

    demo_orders = request("GET", "/api/orders?status=ISSUED&serial_number=SC-NB-005")
    original = next(row for row in demo_orders if row["complaint"] == "ДЕМО ГАРАНТІЯ: встановлення двох модулів RAM")
    original_card = request("GET", f"/api/orders/{original['id']}")
    installed_ram = original_card["installed_parts"][0]
    assert installed_ram["qty"] == 2
    partial_claim = {
        **base_order, "device_id": original["device_id"], "client_id": original["client_id"],
        "repair_part_id": installed_ram["id"], "complaint": f"HTTP тест {tag}: повернення пам’яті",
    }
    retry_key = {"Idempotency-Key": f"partial-{tag}"}
    error = request("POST", "/api/warranty-claims", {**partial_claim, "claimed_qty": 3}, 409, retry_key)
    assert error == {
        "message": "Гарантійна кількість перевищує кількість встановлених деталей",
        "sqlstate": "P0001",
    }
    accepted = request("POST", "/api/warranty-claims", {**partial_claim, "claimed_qty": 1}, 201, retry_key)
    assert accepted["claimed_qty"] == 1 and accepted["original_repair_id"] == original["id"]

    for report, columns in (
        ("v_device_full_history", {"serial_number", "event_type"}),
        ("v_warehouse_available_stock", {"physical_qty", "reserved_qty", "available_qty"}),
        ("v_orders_waiting_parts", {"repair_id", "shortage_qty"}),
        ("v_parts_warranty_return_rate", {"warranty_return_pct", "warranty_return_qty"}),
        ("v_repair_stage_durations", {"stage", "duration_minutes", "duration_hours"}),
        ("v_repair_estimates_comparison", {"approved_version_id", "delta_amount"}),
    ):
        rows = request("GET", f"/api/reports/{report}")
        assert rows and columns.issubset(rows[0]), report
    request("GET", "/api/reports/clients", expected=404)
    request("GET", "/api/orders/9223372036854775807", expected=404)
    print("Основні REST-ендпоінти, конкурентні кошториси, row_version, ідемпотентність та помилки БД перевірено через curl.")


def test_architecture():
    catalogs = request("GET", "/api/catalogs")
    laptop = next(row for row in catalogs["devices"] if row["serial_number"] == "SC-NB-004")
    client_id = catalogs["clients"][0]["id"]
    master_id = catalogs["masters"][0]["id"]
    part = next(row for row in catalogs["parts"] if row["sku"] == "LCD-UX3402")
    assert part["physical_qty"] == 0

    receipt = {"part_id": part["id"], "supplier": "API FIFO",
               "invoice_number": "API-NEW", "quantity": 2, "received_at": "2021-01-01T10:00:00Z",
               "purchase_cost": "30.00"}
    assert request("POST", "/api/stock/receipts", receipt, 201)["quantity"] == 2
    assert request("POST", "/api/stock/receipts", {
        **receipt, "supplier": "API FIFO", "invoice_number": "API-OLD",
        "quantity": 1, "received_at": "2020-01-01T10:00:00Z", "purchase_cost": "20.00",
    }, 201)["quantity"] == 1

    order = request("POST", "/api/orders", {
        "device_id": laptop["id"], "client_id": client_id, "assigned_master_id": master_id,
        "complaint": "Люмінофорна підсвітка мерехтить після запуску",
    }, 201)
    order_id = order["id"]
    order_path = f"/api/orders/{order_id}"
    patch_path = f"{order_path}/status"
    with ThreadPoolExecutor(max_workers=2) as pool:
        attempts = [
            pool.submit(request, "PATCH", patch_path,
                        {"status": status, "expected_version": 1}, (200, 409))
            for status in ("DIAGNOSIS", "IN_REPAIR")
        ]
        results = [attempt.result() for attempt in attempts]
    assert sum(row.get("sqlstate") == "P1002" for row in results) == 1
    assert sum(row.get("row_version") == 2 for row in results) == 1

    reservation = request("POST", f"/api/orders/{order_id}/reserve-part", {
        "part_id": part["id"], "quantity": 2,
    }, 201)
    installed = request("POST", f"/api/reservations/{reservation['id']}/install", None)
    assert installed["actual_parts_cost"] == 50
    change_status(order_path, "READY")
    change_status(order_path, "ISSUED")
    profit = next(row for row in request("GET", "/api/reports/repair_profitability")
                  if row["repair_order_id"] == order_id)
    assert (profit["revenue"], profit["parts_cost"], profit["net_margin"]) == (11980, 50, 11930)

    installed_parts = request("GET", order_path)["installed_parts"]
    row = next(item for item in installed_parts if item["id"] == installed["id"])
    by_invoice = {batch["invoice_number"]: batch for batch in row["batches"]}
    assert {key: value["qty"] for key, value in by_invoice.items()} == {"API-NEW": 1, "API-OLD": 1}
    confirmed_batch = by_invoice["API-NEW"]["batch_id"]
    warranty_body = {"device_id": laptop["id"], "client_id": client_id,
                     "complaint": "Повторне мерехтіння дисплея", "repair_part_id": installed["id"]}
    key = {"Idempotency-Key": f"confirmed-{uuid4().hex}"}
    error = request("POST", "/api/warranty-claims", {
        **warranty_body, "claimed_qty": 1, "batches": [{"batch_id": 9223372036854775807, "qty": 1}],
    }, 400, key)
    assert error["sqlstate"] == "23514" and "не використано" in error["message"]
    error = request("POST", "/api/warranty-claims", {
        **warranty_body, "claimed_qty": 2, "batches": [{"batch_id": confirmed_batch, "qty": 2}],
    }, 400, key)
    assert error["sqlstate"] == "23514" and "перевищує встановлену" in error["message"]
    error = request("POST", "/api/warranty-claims", {
        **warranty_body, "claimed_qty": 2, "batches": [{"batch_id": confirmed_batch, "qty": 1}],
    }, 400, key)
    assert error["sqlstate"] == "23514" and "має дорівнювати" in error["message"]

    claim = request("POST", "/api/warranty-claims", {
        **warranty_body, "batches": [{"batch_id": confirmed_batch, "qty": 1}],
    }, 201, key)
    assert claim["warranty_batches"] == [{"batch_id": confirmed_batch, "qty": 1}]
    assert request("GET", f"/api/orders/{claim['id']}")["warranty_batches"][0]["invoice_number"] == "API-NEW"
    batches = {row["invoice_number"]: row for row in request("GET", "/api/reports/supplier_defect_rate")
               if row["supplier"] == "API FIFO"}
    assert batches["API-OLD"]["warranty_return_pct"] == 0
    assert batches["API-NEW"]["warranty_return_pct"] == 100
    assert batches["API-NEW"]["confirmed_return_qty"] == 1
    assert all(row["inferred_return_qty"] == 0 for row in batches.values())
    assert all(row["supplier_warranty_return_pct"] == 50 for row in batches.values())

    for query in ("люмінофорна підсвітка", "люмінофрна підсвітка"):
        params = urlencode({"model_id": laptop["model_id"], "query": query})
        similar = request("GET", f"/api/diagnostics/similar?{params}")
        assert any(row["repair_order_id"] == order_id for row in similar["repairs"])
        assert similar["parts"][0]["part_id"] == part["id"] and similar["parts"][0]["matched_repairs"] == 1
    all_diagnostics = request("GET", "/api/reports/device_full_history")
    limited_diagnostics = request("GET", "/api/reports/device_full_history", employee="tech")
    all_authors = {row["master_id"] for row in all_diagnostics if row["event_type"] == "DIAGNOSIS"}
    own_authors = {row["master_id"] for row in limited_diagnostics if row["event_type"] == "DIAGNOSIS"}
    assert own_authors == {master_id} and len(all_authors) > 1

    db_query("UPDATE api_employees SET is_active = FALSE WHERE username = 'test-readonly'")
    request("GET", "/api/catalogs", expected=401, employee="readonly")
    print("Через curl перевірено ролі, обов'язкову версію, точну партію гарантії, FIFO та пошук.")


if __name__ == "__main__":
    provision_fixtures()
    test_workflow()
    test_architecture()
    if os.environ.get("SERVICE_CENTER_TEST_DESKTOP") == "1":
        subprocess.run(["java", "-cp", "desktop/build:desktop/lib/gson-2.13.2.jar", "DesktopWorkflow"],
                       input="\n".join(ACCOUNTS["reception"]) + "\n", text=True, check=True, timeout=100)
