#!/bin/bash
# Checks the running app against the CrunchCo dataset it loaded (dataset-monday/ or dataset/, the copy the setup made in
# the image): every tests/test_*.py computes the expected numbers from those CSV files itself and compares them with what the app
# answers over the same REST calls as the README checks. Needs only Docker: the checks run with the Python of the SCO image in a one-off
# container on the compose network. Exit code 0 only when every check is "ok".
# Start the app first: ./setup.sh. Run one file: ./test.sh test_task1_supplier_kpi.py
# New checks: one more tests/test_<name>.py with a function run(t) (helpers: tests/run.py).
set -e
cd "$(dirname "$0")"
command -v docker >/dev/null || { echo "Docker is required."; exit 1; }
exec docker compose run --rm --no-deps -T -e PYTHONDONTWRITEBYTECODE=1 -e SAM_PASSWORD -v "$PWD:/app:ro" --entrypoint python3 sco /app/tests/run.py "$@"
