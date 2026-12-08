"""Створення або оновлення облікового запису API адміністратором локальної БД."""

import argparse
import getpass
import re
import secrets
import subprocess

from backend.passwords import password_verifier


ROLES = ("app_receptionist", "app_master", "app_warehouse", "app_readonly")


def provision(username: str, master_id: int, role: str, password: str) -> None:
    if re.fullmatch(r"[a-z0-9][a-z0-9_.-]{2,63}", username) is None:
        raise ValueError("Логін має містити 3–64 малі латинські літери, цифри або ._-")
    if not 0 < master_id <= 9223372036854775807 or role not in ROLES:
        raise ValueError("Укажіть наявний ID майстра і робочу роль")
    if not 12 <= len(password) <= 128 or not all(32 <= ord(ch) < 127 for ch in password):
        raise ValueError("Пароль має містити 12–128 друкованих символів ASCII")

    salt = secrets.token_bytes(16)
    verifier = password_verifier(password, salt)
    # Значення в SQL обмежено перевіреними логінами, ролями, числами та hex.
    statement = f"""
        INSERT INTO api_employees (username, master_id, role_name, password_salt, password_hash)
        VALUES ('{username}', {master_id}, '{role}', decode('{salt.hex()}', 'hex'), decode('{verifier.hex()}', 'hex'))
        ON CONFLICT (username) DO UPDATE SET master_id = EXCLUDED.master_id,
            role_name = EXCLUDED.role_name, password_salt = EXCLUDED.password_salt,
            password_hash = EXCLUDED.password_hash, is_active = TRUE;
    """
    result = subprocess.run(
        ["docker", "compose", "exec", "-T", "db", "psql", "-Xq",
         "-U", "service_center", "-d", "service_center", "-v", "ON_ERROR_STOP=1", "-f", "-"],
        input=statement, capture_output=True, text=True, timeout=30,
    )
    if result.returncode:
        raise RuntimeError("Обліковий запис не збережено. Перевірте доступність БД та ID майстра.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--username", required=True)
    parser.add_argument("--master-id", required=True, type=int)
    parser.add_argument("--role", required=True, choices=ROLES)
    options = parser.parse_args()
    password = getpass.getpass("Пароль API: ")
    if password != getpass.getpass("Повторіть пароль: "):
        parser.error("Паролі мають збігатися")
    try:
        provision(options.username, options.master_id, options.role, password)
    except (ValueError, RuntimeError) as error:
        parser.exit(1, f"{error}\n")
    print(f"Обліковий запис {options.username} збережено.")


if __name__ == "__main__":
    main()
