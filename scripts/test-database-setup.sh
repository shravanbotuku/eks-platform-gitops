#!/usr/bin/env bash
# Runs platform/database/files/setup.sql against a real PostgreSQL in Docker, with the Job's image.
# The server copies the RDS behaviour that matters here: the administrator is no superuser, and no
# member of a user that signs in with IAM may use a password (on RDS: every member of rds_iam).
# What only a real RDS can show is listed in docs/database.md.
# Needs docker and openssl. Runs in CI; also works locally.
set -euo pipefail

cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: do not rewrite paths meant for the container

image="$(sed -n 's/^image: *//p' platform/database/values.yaml)"
name="database-setup-test-$$"
trap 'docker rm --force --volumes "${name}" > /dev/null 2>&1 || true' EXIT

docker run --detach --name "${name}" --env POSTGRES_USER=rdsadmin --env POSTGRES_PASSWORD=server-test \
  "${image}" > /dev/null

# Runs a shell script inside the container, as the server's user. Input is passed on.
inside() { docker exec --interactive --user postgres "${name}" sh -euc "$1"; }
# Runs SQL over the local socket as any user, without a password. $1 database, $2 user
as() { inside "psql -X -d $1 -U $2 -v ON_ERROR_STOP=1 -qAt"; }

fail() {
  echo "FAILED: $1"
  exit 1
}
# $1 description, $2 expected output, $3 user, $4 SQL
expect() {
  local got
  got="$(as loan_review "$3" <<< "$4" 2>&1)" || true
  [[ "${got}" == *"$2"* ]] || fail "$1 (expected \"$2\", got \"${got}\")"
  echo "ok: $1"
}

# The first start restarts the server once; only the final one listens on TCP.
ready=false
for _ in $(seq 60); do
  if inside 'pg_isready -q -h 127.0.0.1' 2> /dev/null; then ready=true && break; fi
  sleep 0.5
done
[ "${ready}" = true ] || fail "PostgreSQL did not start"

# A certificate for the server, so the Job's certificate check is tested too.
inside 'umask 077 && mkdir /tmp/tls && cat > /tmp/tls/both.pem' < <(
  MSYS_NO_PATHCONV=1 openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=localhost" \
    -addext "subjectAltName=DNS:localhost" -keyout - -out - 2> /dev/null
)
inside 'cat > /tmp/setup.sql' < platform/database/files/setup.sql
inside 'cat > "$PGDATA/pg_hba.conf"' <<'HBA'
local     all all                 trust
hostnossl all all             all reject
hostssl   all +api,+audit,+dba all reject
hostssl   all all             all scram-sha-256
HBA
as postgres rdsadmin <<'SQL'
CREATE ROLE rds_iam;
CREATE ROLE platform_admin LOGIN CREATEROLE PASSWORD 'admin-test';
GRANT rds_iam, pg_monitor, pg_signal_backend, pg_maintain, pg_read_all_data TO platform_admin WITH ADMIN TRUE;
CREATE DATABASE loan_review OWNER platform_admin;
CREATE DATABASE obvious_way OWNER platform_admin;
ALTER SYSTEM SET ssl_cert_file = '/tmp/tls/both.pem';
ALTER SYSTEM SET ssl_key_file = '/tmp/tls/both.pem';
ALTER SYSTEM SET ssl = on;
SQL
as postgres rdsadmin <<< 'SELECT pg_reload_conf()' > /dev/null
sleep 1

# Signs in the way the Job does: administrator password, over TLS with the certificate checked.
# $1 certificate file, $2 host, $3... psql arguments
admin() {
  local ca="$1" host="$2"
  shift 2
  inside "PGPASSWORD=admin-test PGSSLMODE=verify-full PGSSLROOTCERT=${ca} \
    psql -X -h ${host} -U platform_admin -d loan_review $*"
}
setup() { admin /tmp/tls/both.pem localhost "-q --set services=$1 --file /tmp/setup.sql"; }

admin /tmp/tls/both.pem localhost '-qAtc "SELECT 1"' > /dev/null || fail "the administrator cannot sign in at the start"
if admin /tmp/tls/both.pem 127.0.0.1 '-qAtc "SELECT 1"' > /dev/null 2>&1; then fail "a wrong host name was accepted"; fi
echo "ok: the certificate check refuses a wrong host name"

setup api,audit
echo "ok: first run"
setup api,audit
echo "ok: second run, still with the administrator's password"

expect "api, audit and dba sign in with IAM only" "3" platform_admin \
  "SELECT count(*) FROM pg_roles r JOIN pg_auth_members m ON m.member = r.oid
   WHERE m.roleid = 'rds_iam'::regrole AND r.rolname IN ('api', 'audit', 'dba') AND r.rolcanlogin"
expect "the helper role is gone" "0" platform_admin "SELECT count(*) FROM pg_roles WHERE rolname = 'user_creator'"
expect "api makes its tables in its own schema" "api.t" api \
  "CREATE TABLE t (id int); INSERT INTO t VALUES (1); SELECT schemaname || '.' || tablename FROM pg_tables WHERE tablename = 't'"
expect "audit cannot read them" "permission denied" audit "SELECT * FROM api.t"
expect "audit cannot create in api's schema" "permission denied" audit "CREATE TABLE api.x (id int)"
expect "api cannot use the shared schema" "permission denied" api "CREATE TABLE public.x (id int)"
expect "dba reads data" "1" dba "SELECT id FROM api.t"
expect "dba does not change data" "permission denied" dba "DELETE FROM api.t"
expect "dba manages a service user" "f" dba \
  "ALTER ROLE audit NOLOGIN; SELECT rolcanlogin FROM pg_roles WHERE rolname = 'audit'; ALTER ROLE audit LOGIN"

setup api,audit,late-service
expect "a service added later gets its user and schema" "late-service" platform_admin \
  "SELECT nspowner::regrole::text FROM pg_namespace WHERE nspname = 'late-service'"
expect "the data is still there" "1" api "SELECT count(*) FROM t"

# Someone creates a user by hand, the obvious way: the setup must refuse, and change nothing.
as loan_review platform_admin <<< 'CREATE ROLE byhand LOGIN'
if out="$(setup api,audit,byhand,another 2>&1)"; then fail "a user that locks the administrator out was accepted"; fi
[[ "${out}" == *"nothing was changed"* ]] || fail "refused for another reason: ${out}"
expect "a user that would lock the administrator out is refused, and nothing changes" "0" platform_admin \
  "SELECT count(*) FROM pg_roles WHERE rolname IN ('another', 'user_creator')"
setup api,audit
echo "ok: the administrator can still sign in"

# The control: without the helper role the administrator really is locked out.
as postgres rdsadmin <<< 'DROP OWNED BY dba; ALTER ROLE dba RENAME TO dba_old'
as loan_review platform_admin <<< 'CREATE ROLE dba LOGIN'
if out="$(admin /tmp/tls/both.pem localhost '-qAtc "SELECT 1"' 2>&1)"; then fail "the control did not lock the administrator out"; fi
[[ "${out}" == *"pg_hba.conf rejects"* ]] || fail "the control failed for another reason: ${out}"
echo "Control caught: creating a user the obvious way locks the administrator out"

echo "Database setup tests passed"
