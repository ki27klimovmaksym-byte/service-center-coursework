"""Надходження, резерви, списання і повернення через незалежні psql-сесії."""

import subprocess
import time
from concurrent.futures import ThreadPoolExecutor, as_completed


PSQL = [
    "docker", "compose", "exec", "-T", "db",
    "psql", "-XqAt", "-U", "service_center", "-d", "service_center",
    "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose", "-f", "-",
]


def run(sql, *, error_code=None):
    result = subprocess.run(PSQL, input=sql, capture_output=True, text=True, timeout=40)
    if error_code is None:
        assert result.returncode == 0, result.stderr
    else:
        assert result.returncode != 0 and f"{error_code}:" in result.stderr, result.stderr
    return result.stdout.strip()


def wait_until(sql, description):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if run(sql) == "t":
            return
        time.sleep(0.1)
    raise AssertionError(description)


def setup():
    output = run(r"""
        BEGIN;
        INSERT INTO parts_catalog (sku, part_name, list_price, warranty_days)
        VALUES ('TEST-MIXED-STOCK', 'Паралельний тест складу', 50, 365)
        RETURNING id AS part_id \gset
        SELECT min(id) AS master_id FROM masters \gset
        CALL sp_receive_stock(:part_id, 50, :master_id, 'Mixed Test', 'INIT', CURRENT_TIMESTAMP, 20.00);
        INSERT INTO repair_orders (device_id, client_id, master_id, complaint)
        SELECT (SELECT min(id) FROM devices), (SELECT min(id) FROM clients), :master_id, 'TEST-MIXED-WORKER'
        FROM generate_series(1, 20);
        COMMIT;
        SELECT :part_id, :master_id, string_agg(id::text, ',' ORDER BY id)
        FROM repair_orders WHERE complaint = 'TEST-MIXED-WORKER';
    """)
    part, master, orders = output.split("|")
    return int(part), int(master), list(map(int, orders.split(",")))


def execute_worker(worker, mode, part, master, order):
    def receive(quantity, invoice):
        return (
            f"CALL sp_receive_stock({part}, {quantity}, {master}, 'Mixed Test', "
            f"'{invoice}', CURRENT_TIMESTAMP, 25.00);"
        )

    def reserve(quantity):
        return f"CALL sp_reserve_part({order}, {part}, {quantity}, {master});"

    sql = f"SET application_name = 'mixed_stock_{worker}'; SET statement_timeout = '30s';\nBEGIN;\n"
    if mode == "receive":
        sql += receive(3, f"RECEIPT-{worker}")
    elif mode == "reject":
        sql += receive(2, f"ROLLBACK-{worker}") + "\n" + reserve(100000)
    elif mode == "return":
        sql += f"SELECT id AS reservation_id FROM part_reservations WHERE repair_id = {order} \\gset\n"
        sql += f"CALL sp_return_part(:reservation_id, {master});\n"
    else:
        quantity = 2 if mode == "install" else 1
        sql += reserve(quantity) + "\n"
        sql += f"SELECT id AS reservation_id FROM part_reservations WHERE repair_id = {order} \\gset\n"
        if mode == "install":
            sql += f"CALL sp_install_reserved_part(:reservation_id, {master});\n"
        if mode == "release":
            sql += "CALL sp_release_reservation(:reservation_id, 'Паралельний тест');\n"
    run(sql + "\nCOMMIT;\n", error_code="P1001" if mode == "reject" else None)


def check_balance(part):
    lines = run(f"""
        SELECT w.physical_qty, w.reserved_qty, w.physical_qty - w.reserved_qty,
               (SELECT sum(b.remaining_qty) FROM stock_batches b WHERE b.part_id = w.part_id),
               (SELECT sum(r.qty) FROM part_reservations r WHERE r.part_id = w.part_id AND r.state = 'ACTIVE')
        FROM warehouse_stock w WHERE w.part_id = {part};

        SELECT movement_type, count(*), sum(qty)
        FROM v_stock_movement_details WHERE part_id = {part}
        GROUP BY movement_type ORDER BY movement_type;

        SELECT count(*) FROM stock_batches WHERE part_id = {part} AND invoice_number LIKE 'ROLLBACK-%';

        SELECT count(*) FILTER (WHERE state = 'ACTIVE'), count(*) FILTER (WHERE state = 'INSTALLED'),
               count(*) FILTER (WHERE state = 'RETURNED'), count(*) FILTER (WHERE state = 'CANCELLED')
        FROM part_reservations WHERE part_id = {part};
    """).splitlines()
    # Склад дорівнює партіям (54), резерви дорівнюють активним (4).
    assert lines == [
        "54|4|50|54|4",
        "RECEIPT|5|62", "RESERVATION|13|20", "RETURN|5|8", "WRITE_OFF|7|14",
        "0", "4|4|3|2",
    ], lines


def main():
    part, master, orders = setup()
    modes = ["receive", "install", "active", "return", "release", "reject"] * 2
    modes += ["receive", "install", "active", "return", "reject", "receive", "install", "active"]
    assert len(modes) == len(orders) == 20
    for mode, order in zip(modes, orders):
        if mode == "return":
            # Повернення працюватиме з уже списаною деталлю в окремій транзакції.
            execute_worker(0, "install", part, master, order)
    blocker = subprocess.Popen(
        PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    try:
        blocker.stdin.write(
            "SET application_name = 'mixed_stock_latch';\n"
            f"BEGIN; SELECT part_id FROM warehouse_stock WHERE part_id = {part} FOR UPDATE;\n"
        )
        blocker.stdin.flush()
        wait_until("""
            SELECT EXISTS (SELECT FROM pg_stat_activity WHERE application_name = 'mixed_stock_latch'
                            AND state = 'idle in transaction' AND query LIKE '%FOR UPDATE%');
        """, "Не вдалося підтвердити блокування тестового артикула")

        # Навмисно спостерігаємо реальне очікування до відпускання рядка складу.
        with ThreadPoolExecutor(max_workers=8) as pool:
            futures = [
                pool.submit(execute_worker, worker, mode, part, master, order)
                for worker, (mode, order) in enumerate(zip(modes, orders), 1)
            ]
            try:
                wait_until("""
                    SELECT count(*) >= 3 FROM pg_stat_activity
                    WHERE application_name LIKE 'mixed_stock_%'
                      AND wait_event_type = 'Lock' AND cardinality(pg_blocking_pids(pid)) > 0;
                """, "Паралельне очікування щонайменше трьох сесій не підтверджено")
                print("pg_blocking_pids підтверджує одночасне очікування щонайменше трьох сесій.")
            finally:
                _, errors = blocker.communicate("COMMIT;\n", timeout=15)
                assert blocker.returncode == 0, errors
            for future in as_completed(futures):
                future.result()
                assert run(f"""
                    SELECT physical_qty = (SELECT sum(remaining_qty) FROM stock_batches WHERE part_id = {part})
                       AND reserved_qty = (SELECT COALESCE(sum(qty), 0) FROM part_reservations
                                           WHERE part_id = {part} AND state = 'ACTIVE')
                    FROM warehouse_stock WHERE part_id = {part};
                """) == "t", "Неузгоджені залишки у зафіксованому стані"
        check_balance(part)
        print("20 транзакцій: 17 успішних, 3 очікувані P1001. Фізично 54 = партії 54, резерв 4 = активні 4.")
    finally:
        if blocker.poll() is None:
            blocker.kill()
            blocker.communicate(timeout=10)


if __name__ == "__main__":
    main()
