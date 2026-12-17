#!/bin/bash
# One-step setup: builds SCO Community Edition with the Holiday Rush app and the CrunchCo data, starts it
# and waits until the API answers. Ports: WEB_PORT (default 52773), SUPERSERVER_PORT (default 1972).
# SAM_PASSWORD: another password for Sam (default holidayrush), set on the running instance.
# DATASET=snapshot: the contest snapshot of Friday 11 Dec instead of Monday 14 Dec (dataset-monday/, the default).
# FORECAST=saved: the Open-Meteo forecast saved for the warehouse on Monday 14 Dec instead of the sample storm.
# DEMO_SLOTS=12: seats for an open demo, each visitor decides on a seat of his own (0, the default: one shared page).
# Then, as a second step, IRIS BI in Streamlit (the service streamlit, port STREAMLIT_PORT, default 8501): built with
# packages from PyPI; if it does not start, the app above is ready all the same (exit code 0).
set -e
cd "$(dirname "$0")"
command -v docker >/dev/null || { echo "Docker is required."; exit 1; }
WEB_PORT=${WEB_PORT:-52773}
STREAMLIT_PORT=${STREAMLIT_PORT:-8501}
docker compose up -d --build sco weather webgateway
echo "Waiting for SCO..."
for i in $(seq 1 120); do
  # asked from inside the web gateway container: the host needs only Docker
  code=$(docker compose exec -T webgateway curl -s -o /dev/null -w '%{http_code}' -u superuser:SYS "http://localhost/api/holidayrush/lots/next?item=PART003" 2>/dev/null || true)
  if [ "$code" = "200" ]; then
    if [ -n "$SAM_PASSWORD" ]; then
      docker compose exec -T -e SAM_PASSWORD -e DEMO_LOGIN sco iris session IRIS -U SC "##class(HolidayRush.Setup).SamPassword()"
    fi
    if [ "${DEMO_SLOTS:-0}" != "0" ]; then
      # the demo seats are built one by one after the start: ready when none is building or waiting
      echo "Building $DEMO_SLOTS demo seats..."
      for j in $(seq 1 150); do
        seats=$(docker compose exec -T webgateway curl -s -u superuser:SYS "http://localhost/api/holidayrush/morning/seats" 2>/dev/null || true)
        if echo "$seats" | grep -q '"state":"ready"' && ! echo "$seats" | grep -q '"state":"building"\|"state":"resetting"\|"queued":true'; then break; fi
        sleep 2
      done
    fi
    echo "Ready."
    # WEB_PORT with an address (127.0.0.1:52773) is the address itself
    case "$WEB_PORT" in *:*) web=$WEB_PORT ;; *) web=localhost:$WEB_PORT ;; esac
    if [ "${DEMO_LOGIN:-1}" = "0" ]; then login="sign in as sam"; else login="no login"; fi
    echo "Sam's page:        http://$web/holidayrush/ ($login)"
    echo "Management Portal: http://$web/csp/sys/%25CSP.Portal.Home.zen?\$NAMESPACE=SC"
    # the second step: IRIS BI in Streamlit; the app above does not wait for it and does not depend on it
    case "$STREAMLIT_PORT" in *:*) st=$STREAMLIT_PORT ;; *) st=localhost:$STREAMLIT_PORT ;; esac
    echo "Starting IRIS BI in Streamlit..."
    if log=$(docker compose up -d --build --no-deps streamlit 2>&1); then
      health=""
      for j in $(seq 1 60); do
        health=$(docker compose exec -T webgateway curl -s "http://streamlit:8501/_stcore/health" 2>/dev/null || true)
        [ "$health" = "ok" ] && break
        sleep 2
      done
      if [ "$health" = "ok" ]; then
        echo "IRIS BI in Streamlit: http://$st/ (sign in as sam)"
      else
        echo "Streamlit page not started: no answer in 2 minutes (docker compose logs streamlit); the app is ready"
      fi
    else
      # the last error line of the build, without the step number and the seconds the build prints before it
      reason=$(echo "$log" | grep -i "error" | tail -1 | sed -E 's/^(#[0-9]+ )?[0-9]+\.[0-9]+ //')
      echo "Streamlit page not started: ${reason:-$(echo "$log" | tail -1)}; the app is ready"
    fi
    exit 0
  fi
  sleep 2
done
echo "SCO did not answer in 4 minutes: docker compose logs sco"
exit 1
