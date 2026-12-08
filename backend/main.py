import os
from collections import defaultdict
from dataclasses import dataclass
from hashlib import sha256
from hmac import compare_digest
from typing import Annotated

import psycopg
from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request
from fastapi.encoders import jsonable_encoder
from fastapi.responses import JSONResponse
from fastapi.security import HTTPBasic, HTTPBasicCredentials
from psycopg import sql
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb

from models import (
    DatabaseId,
    EstimateCreate,
    EstimateItemPatch,
    OrderCreate,
    OrderPatch,
    OrderStatus,
    ReleasePart,
    ReservePart,
    StockReceipt,
    WarrantyClaim,
)
from passwords import password_verifier


app = FastAPI(title="Сервіс Майстер · API")

ORDER_SELECT = """
    SELECT o.*, o.master_id AS assigned_master_id,
           d.serial_number, d.model_id, lm.manufacturer, lm.display_name AS model_name,
           c.full_name AS client_name, c.phone AS client_phone,
           m.full_name AS master_name
    FROM v_repair_orders o
    JOIN devices d ON d.id = o.device_id
    JOIN laptop_models lm ON lm.id = d.model_id
    JOIN clients c ON c.id = o.client_id
    LEFT JOIN masters m ON m.id = o.master_id
"""

REPORT_ORDER = {
    "v_device_full_history": ("serial_number", "event_at", "event_type", "event_id"),
    "v_warehouse_available_stock": ("sku",),
    "v_orders_waiting_parts": ("repair_id", "sku"),
    "v_parts_warranty_return_rate": ("warranty_return_pct", "sku"),
    "v_repair_stage_durations": ("repair_order_id", "started_at", "history_id"),
    "v_repair_estimates_comparison": ("repair_order_id",),
    "v_repair_profitability": ("repair_order_id",),
    "v_supplier_defect_rate": ("supplier", "batch_id"),
}

CATALOG_QUERIES = {
    "clients": "SELECT id, full_name, phone FROM clients ORDER BY full_name, id",
    "devices": """
        SELECT d.id, d.serial_number, d.model_id, m.manufacturer, m.display_name AS model_name
        FROM devices d JOIN laptop_models m ON m.id = d.model_id ORDER BY serial_number
    """,
    "masters": "SELECT id, full_name, email FROM masters ORDER BY full_name, id",
    "services": "SELECT * FROM services_catalog ORDER BY service_code",
    "parts": """
        SELECT p.id, p.sku, p.part_name, p.list_price, p.warranty_days,
               s.physical_qty, s.reserved_qty, s.available_qty
        FROM parts_catalog p JOIN v_warehouse_available_stock s ON s.part_id = p.id ORDER BY p.sku
    """,
}


IdempotencyKey = Annotated[str | None, Header(min_length=1, max_length=200, pattern=r"^\S(?:.*\S)?$")]


def connect():
    return psycopg.connect(
        host=os.environ["DB_HOST"], dbname=os.environ["DB_NAME"], user=os.environ["DB_USER"],
        password=os.environ["DB_PASSWORD"], row_factory=dict_row, connect_timeout=5,
    )


@dataclass(frozen=True)
class Employee:
    id: int
    master_id: int
    role_name: str

    @property
    def diagnostic_master_id(self):
        return self.master_id if self.role_name == "app_master" else None


basic_auth = HTTPBasic(auto_error=False)


def authenticate_employee(credentials: Annotated[HTTPBasicCredentials | None, Depends(basic_auth)]) -> Employee:
    if credentials is not None and len(credentials.username) <= 64 and 12 <= len(credentials.password) <= 128:
        with connect() as db:
            row = db.execute("SELECT * FROM lookup_api_employee(%s)", (credentials.username,)).fetchone()
        salt = row["password_salt"] if row is not None else bytes(16)
        expected = row["password_hash"] if row is not None else bytes(32)
        matches = compare_digest(password_verifier(credentials.password, salt), expected)
        if matches and row is not None:
            return Employee(row["id"], row["master_id"], row["role_name"])
    raise HTTPException(401, "Увійдіть як працівник сервісного центру", headers={"WWW-Authenticate": "Basic"})


CurrentEmployee = Annotated[Employee, Depends(authenticate_employee)]


@app.get("/api/me")
def employee_profile(employee: CurrentEmployee):
    return {"role": employee.role_name}


def allow_roles(*roles):
    def allowed(employee: CurrentEmployee) -> Employee:
        if employee.role_name not in roles:
            raise HTTPException(403, "Ця роль працівника не має права виконувати операцію")
        return employee

    return allowed


Receptionist = Annotated[Employee, Depends(allow_roles("app_receptionist"))]
Master = Annotated[Employee, Depends(allow_roles("app_master"))]
WarehouseEmployee = Annotated[Employee, Depends(allow_roles("app_warehouse"))]
OrderEditor = Annotated[Employee, Depends(allow_roles("app_receptionist", "app_master"))]


def employee_request_key(employee: Employee, key: str | None) -> str | None:
    if key is not None:
        return sha256(f"{employee.id}:{key}".encode()).hexdigest()
    return None


def set_actor(db, actor_master_id):
    if actor_master_id is not None:
        db.execute(
            "SELECT set_config('service_center.actor_master_id', %s, TRUE)",
            (str(actor_master_id),),
        )


def begin_request(db, operation, key, payload):
    if key is not None:
        return db.execute(
            "SELECT begin_idempotent_request(%s, %s, %s) AS response",
            (operation, key, Jsonb(payload)),
        ).fetchone()["response"]
    return None


def finish_request(db, operation, key, result):
    if key is not None:
        db.execute(
            "CALL finish_idempotent_request(%s, %s, %s)",
            (operation, key, Jsonb(jsonable_encoder(result))),
        )
    return result



@app.exception_handler(psycopg.Error)
async def postgres_error(_request: Request, error: psycopg.Error):
    state = error.sqlstate
    if state in {"P1001", "P1002", "P1003", "P0001", "23505", "40001", "40P01"}:
        status_code = 409
    elif state and state.startswith(("22", "23")):
        status_code = 400
    elif isinstance(error, psycopg.OperationalError):
        status_code = 503
    else:
        status_code = 500
    return JSONResponse(
        status_code=status_code,
        content={"message": error.diag.message_primary or "Не вдалося виконати операцію з БД", "sqlstate": state},
    )


@app.get("/health", include_in_schema=False)
def health():
    with connect() as db:
        installed = db.execute(
            """SELECT current_user <> 'service_center' AND
                      to_regprocedure('public.lookup_api_employee(text)') IS NOT NULL AS ready"""
        ).fetchone()
        if not installed["ready"]:
            raise HTTPException(503, "Міграції API ще не застосовано")
    return {"status": "ok"}


@app.get("/api/orders", dependencies=[Depends(authenticate_employee)])
def list_orders(
    status: OrderStatus | None = None,
    serial_number: Annotated[str | None, Query(min_length=1)] = None,
):
    serial_pattern = None
    if serial_number is not None:
        escaped = serial_number.replace("!", "!!").replace("%", "!%").replace("_", "!_")
        serial_pattern = f"%{escaped}%"
    with connect() as db:
        return db.execute(
            ORDER_SELECT + """
            WHERE (%s::text IS NULL OR o.status = %s::text)
              AND (%s::text IS NULL OR d.serial_number ILIKE %s ESCAPE '!')
            ORDER BY o.opened_at DESC, o.id DESC
            """,
            (status, status, serial_pattern, serial_pattern),
        ).fetchall()


@app.get("/api/orders/{order_id}")
def get_order(order_id: DatabaseId, employee: CurrentEmployee):
    diagnostic_master = employee.diagnostic_master_id
    with connect() as db:
        db.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
        order = db.execute(ORDER_SELECT + " WHERE o.id = %s", (order_id,)).fetchone()
        if order is None:
            raise HTTPException(404, "Замовлення не знайдено")

        order["device"] = {
            "id": order["device_id"],
            "serial_number": order["serial_number"],
            "model_id": order["model_id"],
            "model_name": order["model_name"],
            "manufacturer": order["manufacturer"],
        }
        order["device_history"] = db.execute(
            """SELECT * FROM v_device_full_history WHERE serial_number = %s
                 AND (%s::bigint IS NULL OR event_type <> 'DIAGNOSIS' OR master_id = %s)
               ORDER BY event_at, event_type, event_id""",
            (order["serial_number"], diagnostic_master, diagnostic_master),
        ).fetchall()
        order["diagnostics"] = db.execute(
            """SELECT d.id, d.repair_id, d.master_id, d.findings, d.diagnosed_at, m.full_name AS master_name
               FROM diagnostics d
               JOIN masters m ON m.id = d.master_id WHERE d.repair_id = %s
                 AND (%s::bigint IS NULL OR d.master_id = %s)
               ORDER BY d.diagnosed_at, d.id""",
            (order_id, diagnostic_master, diagnostic_master),
        ).fetchall()
        order["estimates"] = db.execute(
            """SELECT * FROM estimate_versions WHERE repair_order_id = %s
               AND finalized_at IS NOT NULL ORDER BY version_number""",
            (order_id,),
        ).fetchall()
        items = defaultdict(list)
        for item in db.execute(
            """SELECT i.*, COALESCE(s.service_name, p.part_name) AS item_name
               FROM estimate_items i JOIN estimate_versions v ON v.id = i.estimate_version_id
               LEFT JOIN services_catalog s ON s.id = i.service_id
               LEFT JOIN parts_catalog p ON p.id = i.part_id
               WHERE v.repair_order_id = %s AND v.finalized_at IS NOT NULL ORDER BY i.id""",
            (order_id,),
        ):
            items[item["estimate_version_id"]].append(item)
        for version in order["estimates"]:
            version["items"] = items[version["id"]]

        order["active_reservations"] = db.execute(
            """SELECT r.*, p.sku, p.part_name FROM part_reservations r
               JOIN parts_catalog p ON p.id = r.part_id
               WHERE r.repair_id = %s AND r.state = 'ACTIVE' ORDER BY r.reserved_at, r.id""",
            (order_id,),
        ).fetchall()
        order["installed_parts"] = db.execute(
            """SELECT p.*, r.part_id, r.qty, c.sku, c.part_name, batches.items AS batches
               FROM repair_parts p JOIN part_reservations r ON r.id = p.reservation_id
               JOIN parts_catalog c ON c.id = r.part_id
               CROSS JOIN LATERAL (
                   SELECT COALESCE(jsonb_agg(jsonb_build_object('batch_id', b.id, 'qty', a.qty,
                       'supplier', b.supplier, 'invoice_number', b.invoice_number)
                       ORDER BY b.received_at, b.id), '[]'::jsonb) AS items
                   FROM repair_part_batch_allocations a JOIN stock_batches b ON b.id = a.batch_id
                   WHERE a.repair_part_id = p.id
               ) batches
               WHERE r.repair_id = %s AND r.state = 'INSTALLED' ORDER BY p.installed_at, p.id""",
            (order_id,),
        ).fetchall()
        order["warranty_batches"] = db.execute(
            """SELECT a.batch_id, a.qty, b.supplier, b.invoice_number
               FROM warranty_claim_batch_allocations a JOIN stock_batches b ON b.id = a.batch_id
               WHERE a.repair_id = %s ORDER BY a.batch_id""",
            (order_id,),
        ).fetchall()
        for key, relation, ordering in (
            ("status_history", "repair_status_history", ("changed_at", "id")),
            ("assignment_history", "repair_assignment_history", ("changed_at", "id")),
            ("stage_durations", "v_repair_stage_durations", ("started_at", "history_id")),
        ):
            statement = sql.SQL("SELECT * FROM {} WHERE repair_order_id = %s ORDER BY {}").format(
                sql.Identifier(relation), sql.SQL(", ").join(map(sql.Identifier, ordering))
            )
            order[key] = db.execute(statement, (order_id,)).fetchall()

    return order


@app.get("/api/catalogs", dependencies=[Depends(authenticate_employee)])
def list_catalogs():
    with connect() as db:
        return {key: db.execute(statement).fetchall() for key, statement in CATALOG_QUERIES.items()}


@app.post("/api/orders", status_code=201)
def create_order(body: OrderCreate, employee: Receptionist):
    with connect() as db:
        set_actor(db, employee.master_id)
        result = db.execute(
            "CALL sp_create_repair_order(%s, %s, %s, %s, NULL)",
            (body.device_id, body.client_id, body.assigned_master_id, body.complaint),
        ).fetchone()
        return db.execute(
            "SELECT id, status, master_id AS assigned_master_id, opened_at, row_version FROM repair_orders WHERE id = %s",
            (result["p_repair_id"],),
        ).fetchone()


@app.post("/api/stock/receipts", status_code=201)
def receive_stock(body: StockReceipt, employee: WarehouseEmployee):
    with connect() as db:
        db.execute(
            "CALL sp_receive_stock(%s, %s, %s, %s, %s, %s, %s)",
            (body.part_id, body.quantity, employee.master_id, body.supplier, body.invoice_number,
             body.received_at, body.purchase_cost),
        )
    return {"part_id": body.part_id, "quantity": body.quantity, "invoice_number": body.invoice_number}


@app.post("/api/orders/{order_id}/reserve-part", status_code=201)
def reserve_part(order_id: DatabaseId, body: ReservePart, employee: WarehouseEmployee,
                 idempotency_key: IdempotencyKey = None):
    key = employee_request_key(employee, idempotency_key)
    with connect() as db:
        cached = begin_request(db, "reserve-part", key, {"order_id": order_id, **body.model_dump()})
        if cached is not None:
            return cached
        db.execute("CALL sp_reserve_part(%s, %s, %s, %s)", (order_id, body.part_id, body.quantity, employee.master_id))
        result = db.execute(
            """SELECT * FROM part_reservations WHERE repair_id = %s AND part_id = %s
               ORDER BY id DESC LIMIT 1""",
            (order_id, body.part_id),
        ).fetchone()
        return finish_request(db, "reserve-part", key, result)


@app.post("/api/reservations/{reservation_id}/install")
def install_part(reservation_id: DatabaseId, employee: Master):
    with connect() as db:
        db.execute("CALL sp_install_reserved_part(%s, %s)", (reservation_id, employee.master_id))
        return db.execute(
            "SELECT * FROM repair_parts WHERE reservation_id = %s", (reservation_id,)
        ).fetchone()


@app.post("/api/reservations/{reservation_id}/release")
def release_part(reservation_id: DatabaseId, body: ReleasePart, employee: WarehouseEmployee):
    with connect() as db:
        set_actor(db, employee.master_id)
        db.execute("CALL sp_release_reservation(%s, %s)", (reservation_id, body.reason))
        return db.execute(
            """SELECT r.*, m.reason FROM part_reservations r
               JOIN stock_movements m ON m.reservation_id = r.id AND m.movement_type = 'RETURN'
               WHERE r.id = %s""",
            (reservation_id,),
        ).fetchone()


@app.post("/api/orders/{order_id}/estimates", status_code=201)
def create_estimate(order_id: DatabaseId, body: EstimateCreate, employee: Master):
    items = Jsonb([item.model_dump(mode="json") for item in body.items])
    with connect() as db:
        result = db.execute(
            "CALL sp_create_estimate_version(%s, %s, %s, %s, NULL)",
            (order_id, employee.master_id, body.comment, items),
        ).fetchone()
        return db.execute(
            "SELECT * FROM estimate_versions WHERE id = %s", (result["p_estimate_version_id"],)
        ).fetchone()


@app.patch("/api/estimates/{estimate_id}/items/{item_id}")
def patch_estimate_item(estimate_id: DatabaseId, item_id: DatabaseId, body: EstimateItemPatch, _employee: Master):
    with connect() as db:
        db.execute(
            "CALL sp_update_estimate_item(%s, %s, %s, %s)",
            (estimate_id, item_id, body.quantity, body.unit_price),
        )
        return db.execute(
            "SELECT * FROM estimate_items WHERE id = %s AND estimate_version_id = %s",
            (item_id, estimate_id),
        ).fetchone()


@app.post("/api/estimates/{estimate_id}/approve")
def approve_estimate(estimate_id: DatabaseId, employee: Receptionist):
    with connect() as db:
        set_actor(db, employee.master_id)
        db.execute("CALL sp_approve_estimate(%s)", (estimate_id,))
        return db.execute(
            "SELECT * FROM estimate_versions WHERE id = %s", (estimate_id,)
        ).fetchone()


@app.patch("/api/orders/{order_id}/status")
def patch_status(order_id: DatabaseId, body: OrderPatch, employee: OrderEditor):
    assigns_master = "assigned_master_id" in body.model_fields_set
    if body.status is None and not assigns_master:
        raise HTTPException(400, "Укажіть статус або призначення майстра")
    if assigns_master and employee.role_name != "app_receptionist":
        raise HTTPException(403, "Призначення майстра доступне працівнику приймання")

    with connect() as db:
        set_actor(db, employee.master_id)
        result = db.execute(
            "CALL sp_patch_repair_order(%s, %s, %s, %s, %s, FALSE)",
            (order_id, body.status, assigns_master, body.assigned_master_id, body.expected_version),
        ).fetchone()
        if not result["p_updated"]:
            raise HTTPException(404, "Замовлення не знайдено")
        return db.execute(
            "SELECT id, status, master_id AS assigned_master_id, closed_at, row_version FROM repair_orders WHERE id = %s",
            (order_id,),
        ).fetchone()


@app.post("/api/warranty-claims", status_code=201)
def create_warranty_claim(body: WarrantyClaim, employee: Receptionist, idempotency_key: IdempotencyKey = None):
    key = employee_request_key(employee, idempotency_key)
    batches = None
    if body.batches is not None:
        batches = sorted((batch.model_dump() for batch in body.batches), key=lambda row: row["batch_id"])
    with connect() as db:
        cached = begin_request(db, "warranty-claim", key, {**body.model_dump(), "batches": batches})
        if cached is not None:
            return cached
        set_actor(db, employee.master_id)
        result = db.execute(
            "CALL sp_create_warranty_repair_attributed(%s, %s, %s, %s, %s, %s, %s, %s, NULL)",
            (body.device_id, body.client_id, body.assigned_master_id, body.complaint,
             body.repair_part_id, body.repair_service_id, body.claimed_qty, Jsonb(batches) if batches is not None else None),
        ).fetchone()
        order = db.execute(
            "SELECT * FROM v_repair_orders WHERE id = %s", (result["p_new_repair_id"],)
        ).fetchone()
        order["warranty_batches"] = batches or []
        return finish_request(db, "warranty-claim", key, order)


@app.get("/api/diagnostics/similar")
def similar_diagnostics(
    model_id: DatabaseId,
    query: Annotated[str, Query(min_length=1, max_length=300)],
    employee: CurrentEmployee,
    limit: Annotated[int, Query(ge=1, le=50)] = 10,
):
    with connect() as db:
        matches = db.execute(
            "SELECT * FROM find_similar_repairs(%s, %s, %s, %s)",
            (model_id, query, limit, employee.diagnostic_master_id),
        ).fetchall()
        parts = db.execute(
            """SELECT p.id AS part_id, p.sku, p.part_name,
                      COUNT(DISTINCT r.repair_id) AS matched_repairs, SUM(r.qty) AS installed_qty
               FROM part_reservations r
               JOIN repair_parts i ON i.reservation_id = r.id
               JOIN parts_catalog p ON p.id = r.part_id
               WHERE r.state = 'INSTALLED' AND r.repair_id = ANY(%s::bigint[])
               GROUP BY p.id ORDER BY matched_repairs DESC, installed_qty DESC, p.id""",
            ([row["repair_order_id"] for row in matches],),
        ).fetchall()
    return {"repairs": matches, "parts": parts}


@app.get("/api/reports/{report_name}")
def get_report(report_name: str, employee: CurrentEmployee):
    view_name = report_name if report_name.startswith("v_") else f"v_{report_name}"
    if view_name not in REPORT_ORDER:
        raise HTTPException(404, "Звіт не знайдено")

    ordering = sql.SQL(", ").join(map(sql.Identifier, REPORT_ORDER[view_name]))
    if view_name == "v_parts_warranty_return_rate":
        ordering = sql.SQL("warranty_return_pct DESC NULLS LAST, sku")
    if view_name == "v_device_full_history" and employee.diagnostic_master_id is not None:
        statement = sql.SQL("SELECT * FROM {} WHERE event_type <> 'DIAGNOSIS' OR master_id = %s ORDER BY {}").format(
            sql.Identifier(view_name), ordering
        )
        params = (employee.diagnostic_master_id,)
    else:
        statement = sql.SQL("SELECT * FROM {} ORDER BY {}").format(sql.Identifier(view_name), ordering)
        params = ()
    with connect() as db:
        return db.execute(statement, params).fetchall()
