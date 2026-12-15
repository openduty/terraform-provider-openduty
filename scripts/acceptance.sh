#!/usr/bin/env bash
# Runs the acceptance tests against a disposable OpenDuty server.
#
# --agent-vm creates its own Docker Postgres and tests only the real Linux VM.
# The default suite needs a throwaway Postgres where you can create a database, the three OpenDuty roles already created (see
# deploy/bootstrap.sql), terraform on the path, and Go. Nothing here touches any other database or server.
#
#   PG_ADMIN_CMD   a command that runs psql as a superuser, reading SQL on stdin
#                  (e.g. "docker exec -i my-postgres psql -U postgres -v ON_ERROR_STOP=1")
#   PG_HOST_PORT   host:port the roles reach that Postgres on (e.g. 127.0.0.1:54329)
#   OWNER_PW, APP_PW, CLAIM_PW   passwords of openduty_owner, openduty_app, openduty_claim
set -euo pipefail
mode=${1:-}
if [[ $mode != --agent-vm ]]; then
  : "${PG_ADMIN_CMD:?}" "${PG_HOST_PORT:?}" "${OWNER_PW:?}" "${APP_PW:?}" "${CLAIM_PW:?}"
fi
here=$(cd "$(dirname "$0")/.." && pwd)
root=${OPENDUTY_SOURCE:-"$here/../openduty"}
[[ -f "$root/cmd/openduty/main.go" ]] || { echo "Set OPENDUTY_SOURCE to an OpenDuty checkout" >&2; exit 1; }
root=$(cd "$root" && pwd)
work=$(mktemp -d)
db="tfacc_$(date +%s)_$$"
free_port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])'; }
port=$(free_port)
admin_pw=$(python3 -c 'import secrets;print(secrets.token_urlsafe(24))')
pid="" postgres="" grpc=0
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null && wait "$pid" 2>/dev/null || true
  rm -rf "$work"
  if [[ $mode == --agent-vm ]]; then
    if [[ -n $postgres ]]; then docker rm -f "$postgres" >/dev/null; fi
  else
    echo "DROP DATABASE IF EXISTS \"$db\" WITH (FORCE);" | $PG_ADMIN_CMD >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT
trap 'exit 1' INT TERM

if [[ $mode == --agent-vm ]]; then
  postgres=$(docker run --rm -d -p 127.0.0.1::5432 -e POSTGRES_PASSWORD=postgres postgres:17)
  for _ in {1..60}; do
    docker exec "$postgres" pg_isready -h 127.0.0.1 -U postgres >/dev/null && break
    sleep 1
  done
  export PG_ADMIN_CMD="docker exec -i $postgres psql -U postgres -v ON_ERROR_STOP=1"
  PG_HOST_PORT=$(docker port "$postgres" 5432)
  OWNER_PW=ownerpw APP_PW=apppw CLAIM_PW=claimpw
  $PG_ADMIN_CMD -v owner_pw="$OWNER_PW" -v app_pw="$APP_PW" -v claim_pw="$CLAIM_PW" < "$root/deploy/bootstrap.sql" >/dev/null
  grpc=$(free_port)
  while [[ $grpc == "$port" ]]; do grpc=$(free_port); done
  unset OPENDUTY_TOKEN OPENDUTY_ORG
fi

echo "CREATE DATABASE \"$db\" OWNER openduty_owner;" | $PG_ADMIN_CMD >/dev/null
printf 'GRANT CONNECT ON DATABASE "%s" TO openduty_app, openduty_claim;\n\\c "%s"\nALTER SCHEMA public OWNER TO openduty_owner;\nGRANT USAGE ON SCHEMA public TO openduty_app, openduty_claim;\n' "$db" "$db" | $PG_ADMIN_CMD >/dev/null

(cd "$root" && go build -o "$work/openduty" ./cmd/openduty)
url() { echo "postgres://openduty_$1:$2@$PG_HOST_PORT/$db"; }
# Terraform repeatedly configures the same account while testing resource lifecycles.
OPENDUTY_LOGIN_ACCOUNT_PER_MINUTE=120 \
OPENDUTY_OWNER_DATABASE_URL=$(url owner "$OWNER_PW") OPENDUTY_DATABASE_URL=$(url app "$APP_PW") OPENDUTY_CLAIM_DATABASE_URL=$(url claim "$CLAIM_PW") \
OPENDUTY_GRPC_LISTEN=127.0.0.1:$grpc OPENDUTY_LISTEN="127.0.0.1:$port" OPENDUTY_BASE_URL="http://127.0.0.1:$port" OPENDUTY_SIGNING_SECRET=acceptance-only-secret \
OPENDUTY_ADMIN_EMAIL=admin@acceptance.test OPENDUTY_ADMIN_PASSWORD="$admin_pw" \
  "$work/openduty" >"$work/server.log" 2>&1 &
pid=$!
for _ in $(seq 1 60); do curl -fs "http://127.0.0.1:$port/api/v1/auth/config" >/dev/null 2>&1 && break; sleep 1; done
curl -fs "http://127.0.0.1:$port/api/v1/auth/config" >/dev/null || { echo "the server did not start:"; tail -20 "$work/server.log"; exit 1; }

cd "$here"
export OPENDUTY_URL="http://127.0.0.1:$port" OPENDUTY_EMAIL=admin@acceptance.test OPENDUTY_PASSWORD="$admin_pw"
if [[ $mode == --agent-vm ]]; then
  bash scripts/test-agent-vm.sh "$work" "$db" "$grpc" "$root"
  exit
fi
TF_ACC=1 go test -count=1 -timeout 15m -v ./internal/provider -run 'TestAcc' "$@"
# The SSH fixture returns this public ID. Exercise real revocation in the disposable database.
export TEST_AGENT_ID=00000000-0000-0000-0000-000000000001
echo "INSERT INTO agent (id,org_id,name,session_hash)
  SELECT '$TEST_AGENT_ID',org_id,'terraform-probe','fixture' FROM membership
  JOIN app_user ON user_id=app_user.id WHERE email='admin@acceptance.test' LIMIT 1;" |
  $PG_ADMIN_CMD -d "$db" >/dev/null
bash scripts/test-agent-module.sh
state=$(echo "SELECT state FROM agent WHERE id='$TEST_AGENT_ID';" | $PG_ADMIN_CMD -d "$db" -At)
test "$state" = revoked
