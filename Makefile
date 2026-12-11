.PHONY: local-env up migrate reset-db test test-lock api test-api bench test-stock-mixed

up: migrate

local-env:
	python3 scripts/local_env.py

migrate: local-env
	docker compose up -d --wait db
	docker compose exec -T db psql -X -U service_center -d service_center -f /project/scripts/migrate.psql

# Видаляє том PostgreSQL лише цього compose-проєкту.
reset-db: local-env
	docker compose --profile api down --volumes
	$(MAKE) up

test: migrate
	docker compose exec -T db psql -X -U service_center -d service_center -v ON_ERROR_STOP=1 -f /tests/test_golden_path.sql -f /tests/test_phase2.sql -f /tests/test_integration_audit.sql -f /tests/test_architecture.sql -f /tests/test_employee_and_warranty.sql

test-lock: local-env
	python3 tests/test_concurrent_reservations.py

api: migrate
	docker compose --profile api up -d --build --wait api

test-api: local-env
	@set -eu; \
	export COMPOSE_PROJECT_NAME=service-center-api-test-$$$$; \
	export SERVICE_CENTER_DB_PORT=$${SERVICE_CENTER_TEST_DB_PORT:-55433}; \
	export SERVICE_CENTER_API_PORT=$${SERVICE_CENTER_TEST_API_PORT:-58001}; \
	trap 'docker compose --profile api down --volumes --rmi local' EXIT; \
	make api; \
	PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=. python3 tests/test_api.py

bench: local-env
	@set -eu; \
	export COMPOSE_PROJECT_NAME=service-center-bench-$$$$; \
	export SERVICE_CENTER_DB_PORT=$${SERVICE_CENTER_BENCH_DB_PORT:-55435}; \
	trap 'docker compose down --volumes' EXIT; \
	make up; \
	docker compose exec -T db psql -X -U service_center -d service_center -v ON_ERROR_STOP=1 -f /tests/benchmark_load.sql

test-stock-mixed: local-env
	@set -eu; \
	export COMPOSE_PROJECT_NAME=service-center-mixed-$$$$; \
	export SERVICE_CENTER_DB_PORT=$${SERVICE_CENTER_MIXED_DB_PORT:-55437}; \
	trap 'docker compose down --volumes' EXIT; \
	make up; \
	python3 tests/test_stock_mixed.py

DESKTOP_CP = desktop/build:desktop/lib/gson-2.13.2.jar

.PHONY: desktop-build desktop test-desktop
desktop-build:
	mkdir -p desktop/build
	javac --release 11 -encoding UTF-8 -cp desktop/lib/gson-2.13.2.jar -d desktop/build desktop/src/*.java

desktop: api desktop-build
	java -cp "$(DESKTOP_CP)" ServiceDesk

test-desktop: desktop-build
	javac --release 11 -encoding UTF-8 -cp "$(DESKTOP_CP)" -d desktop/build tests/DesktopWorkflow.java
	SERVICE_CENTER_TEST_DESKTOP=1 $(MAKE) test-api
