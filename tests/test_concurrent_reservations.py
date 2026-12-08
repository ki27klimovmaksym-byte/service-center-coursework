"""Дві сесії psql перевіряють реальне блокування, відмову та залишки."""

import subprocess
import time
from uuid import uuid4


PSQL = [
    "docker", "compose", "exec", "-T", "db",
    "psql", "-XqAt", "-U", "service_center", "-d", "service_center",
    "-v", "ON_ERROR_STOP=1",
]
STOCK = """
SELECT physical_qty, reserved_qty, available_qty
FROM v_warehouse_available_stock WHERE sku = 'SSD-980PRO-1TB';
"""
DEMO_A = """
SELECT r.id
FROM part_reservations r
JOIN repair_orders o ON o.id = r.repair_id
JOIN parts_catalog p ON p.id = r.part_id
WHERE o.complaint = 'ДЕМО LOCK A: заміна SSD'
  AND p.sku = 'SSD-980PRO-1TB' AND r.state = 'ACTIVE'
"""


def query(sql):
    result = subprocess.run(
        PSQL + ["-c", sql], capture_output=True, text=True, timeout=15, check=True
    )
    return result.stdout.strip()


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def wait_until(process, sql, description):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if process.poll() is not None:
            output, errors = process.communicate()
            raise RuntimeError(f"{description}: psql завершився.\n{output}\n{errors}")
        if query(sql) == "t":
            return
        time.sleep(0.15)
    raise RuntimeError(f"Не дочекалися стану: {description}")


def start_session(name, path):
    process = subprocess.Popen(
        PSQL + ["-f", "-"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, text=True,
    )
    process.stdin.write(
        f"SET application_name = '{name}';\n"
        "SET statement_timeout = '45s';\n"
        f"\\i /tests/{path}\n"
    )
    process.stdin.flush()
    return process


def main():
    check(query(STOCK) == "1|0|1", "Потрібна одна вільна одиниця SSD.")
    tag = uuid4().hex[:12]
    name_a = f"coursework_a_{tag}"
    name_b = f"coursework_b_{tag}"
    sessions = []
    commit_sent = False

    try:
        session_a = start_session(name_a, "demo_session_1.sql")
        sessions.append(session_a)
        wait_until(session_a, f"""
            SELECT EXISTS (
                SELECT FROM pg_stat_activity
                WHERE application_name = '{name_a}'
                  AND state = 'idle in transaction'
                  AND query LIKE 'CALL sp_reserve_part(%'
            );
            """, "сесія A виконала резерв і тримає транзакцію")

        session_b = start_session(name_b, "demo_session_2.sql")
        sessions.append(session_b)
        wait_until(session_b, f"""
            SELECT EXISTS (
                SELECT
                FROM pg_stat_activity a
                JOIN pg_stat_activity b ON a.pid = ANY(pg_blocking_pids(b.pid))
                WHERE a.application_name = '{name_a}' AND b.application_name = '{name_b}'
                  AND b.wait_event_type = 'Lock' AND b.query LIKE 'CALL sp_reserve_part(%'
            );
            """, "pg_blocking_pids підтверджує, що сесія B заблокована сесією A")
        check(query(STOCK) == "1|0|1", "Незавершений резерв видно поза транзакцією.")
        print("pg_blocking_pids підтвердив блокування сесії B сесією A.", flush=True)

        commit_sent = True
        out_a, err_a = session_a.communicate("COMMIT;\n", timeout=15)
        check(session_a.returncode == 0 and not err_a, f"Помилка сесії A: {out_a}\n{err_a}")
        out_b, err_b = session_b.communicate(timeout=15)
        check(session_b.returncode == 0 and "SQLSTATE=P1001" in out_b
              and "Недостатньо доступного залишку" in err_b,
              f"Очікувалася відмова саме через нестачу SSD: {out_b}\n{err_b}")

        check(query(STOCK) == "1|1|0", "Після COMMIT має залишитися один активний резерв.")
        check(query(f"SELECT count(*) FROM ({DEMO_A}) a") == "1", "Резерв має належати A.")
        check(query("""
            SELECT count(*)
            FROM part_reservations r
            JOIN parts_catalog p ON p.id = r.part_id
            JOIN repair_orders o ON o.id = r.repair_id
            WHERE p.sku = 'SSD-980PRO-1TB' AND o.complaint = 'ДЕМО LOCK B: очікування SSD';
            """) == "0", "Сесія B залишила запис резерву.")
        check(query(f"""
            SELECT count(*) FROM stock_movements m
            WHERE m.movement_type = 'RESERVATION' AND m.reservation_id IN ({DEMO_A});
            """) == "1", "Відсутній запис в журналі або з'явився дублікат.")
        print("Сесія B отримала P1001. Фізично 1, у резерві 1, доступно 0.", flush=True)
    finally:
        for process in sessions:
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=15)
        if commit_sent:
            query(f"""
                DO $$
                DECLARE
                    v_reservation_id bigint;
                    v_master_id bigint;
                BEGIN
                    SELECT id INTO v_reservation_id FROM ({DEMO_A}) a;
                    IF FOUND THEN
                        SELECT id INTO STRICT v_master_id FROM masters WHERE email = 'ivan@example.test';
                        CALL sp_return_part(v_reservation_id, v_master_id);
                    END IF;
                END;
                $$;
                """)

    check(query(STOCK) == "1|0|1", "Після тесту має знову бути доступний один SSD.")
    print("Тестовий резерв повернуто через штатну процедуру.")


if __name__ == "__main__":
    main()
