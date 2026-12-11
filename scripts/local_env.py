"""Generate disposable Docker passwords on the first local startup."""
import os
import secrets
from pathlib import Path

path = Path(__file__).resolve().parents[1] / ".env"
try:
    with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as env:
        for name in ("SERVICE_CENTER_DB_PASSWORD", "SERVICE_CENTER_API_DB_PASSWORD"):
            env.write(f"{name}={secrets.token_urlsafe(32)}\n")
except FileExistsError:
    pass
