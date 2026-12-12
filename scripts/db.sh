#!/usr/bin/env bash
# A throwaway PostgreSQL in a container, using docker or podman, whichever works on this machine.
#   db.sh start <name>   starts it, waits until it accepts connections, prints its DATABASE_URL
#   db.sh stop <name>    removes it
# Image: FACTORY_DB_IMAGE, default docker.io/library/postgres:16 (a full name, so podman does not ask).
set -euo pipefail

rt=""
for c in docker podman; do
  if command -v "$c" > /dev/null && "$c" info > /dev/null 2>&1; then rt=$c; break; fi
done
[ -n "$rt" ] || { echo "db.sh: neither docker nor podman is installed and running" >&2; exit 1; }
name="factory-db-${2:?usage: db.sh start|stop <name>}"

case "${1:-}" in
  start)
    "$rt" rm -f "$name" > /dev/null 2>&1 || true
    # A free port picked by the OS, so parallel runs never clash.
    port=$(node -e 'const s = require("net").createServer().listen(0, () => { console.log(s.address().port); s.close(); })')
    "$rt" run -d --name "$name" -e POSTGRES_PASSWORD=postgres -p "127.0.0.1:$port:5432" \
      "${FACTORY_DB_IMAGE:-docker.io/library/postgres:16}" > /dev/null
    for _ in $(seq 60); do
      if "$rt" exec "$name" pg_isready -U postgres > /dev/null 2>&1; then
        echo "postgres://postgres:postgres@127.0.0.1:$port/postgres"; exit 0
      fi
      sleep 1
    done
    "$rt" rm -f "$name" > /dev/null 2>&1 || true
    echo "db.sh: the database did not become ready in 60 seconds ($rt, ${FACTORY_DB_IMAGE:-postgres:16})" >&2; exit 1 ;;
  stop) "$rt" rm -f "$name" > /dev/null 2>&1 || true ;;
  *) echo "usage: db.sh start|stop <name>" >&2; exit 2 ;;
esac
