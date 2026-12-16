#!/bin/bash
# One-step setup: builds SCO Community Edition with the Holiday Rush app and the CrunchCo data, starts it
# and waits until the API answers. Ports: WEB_PORT (default 52773), SUPERSERVER_PORT (default 1972).
# SAM_PASSWORD: another password for Sam (default holidayrush), set on the running instance.
# DATASET=snapshot: the contest snapshot of Friday 11 Dec instead of Monday 14 Dec (dataset-monday/, the default).
# FORECAST=saved: the Open-Meteo forecast saved for the warehouse on Monday 14 Dec instead of the sample storm.
# DEMO_SLOTS=12: seats for an open demo, each visitor decides on a seat of his own (0, the default: one shared page).
set -e
cd "$(dirname "$0")"
command -v docker >/dev/null || { echo "Docker is required."; exit 1; }
WEB_PORT=${WEB_PORT:-52773}
docker compose up -d --build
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
    exit 0
  fi
  sleep 2
done
echo "SCO did not answer in 4 minutes: docker compose logs sco"
exit 1
