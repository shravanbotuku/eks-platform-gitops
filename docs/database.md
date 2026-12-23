# Databases

How `loan-review`'s services reach PostgreSQL on Amazon RDS without a password. The infra repo creates the server;
this repo connects the services to it and creates the users inside it.

## Turning it on

Two things must both be true, and until then nothing here is created:

1. The tenant file marks the services: `database: true` on `api` and `audit`.
2. The infra repo passes the server to the root chart as `databases.loan-review` (host, port, name, subnets).

The platform starts before the database exists. Until then the services keep their data in memory.

## What a marked service gets

| What | Where |
|---|---|
| `DATABASE_HOST`, `DATABASE_PORT`, `DATABASE_NAME`, `DATABASE_USER` (its own name), `DATABASE_CA_FILE`, `AWS_REGION` | `charts/app`. Setting one of these in the deploy repository fails the render. |
| The certificates that prove a server is really RDS, as a file | ConfigMap `rds-ca` from `charts/tenant` |
| A way out to the database subnets on 5432 and to the EKS Pod Identity agent (`169.254.170.23`, port 80), for these services' pods only | `charts/tenant`, NetworkPolicy `allow-database` |

The agent gives the pod its AWS identity; with it the service makes a token that works as a password for 15 minutes.

## Creating the users

The chart `platform/database` runs a Job in the namespace `database-setup`. It signs in as `platform_admin` with the
login from Secrets Manager (copied by External Secrets into that namespace, never into a tenant's) and runs
[setup.sql](../platform/database/files/setup.sql). The Job runs on every sync and adds only what is missing. It never
removes: when a service leaves, its user and data stay until someone decides otherwise.

| User | Rights |
|---|---|
| `api`, `audit` | Own one schema each, named after them. Cannot read each other's. |
| `dba` | See activity, stop a stuck query, run maintenance, read all data, create and change service users. |
| `platform_admin` | The server's administrator. For this Job and emergencies. |

**Why `dba` has these rights.** Finding a problem needs activity and data; fixing one needs maintenance and stopping
queries. It gets no direct right to change data, so that never happens by accident. It is not a hard wall: whoever
manages a user can also give themselves that user's rights, so a `dba` who wants to can change data. Who may sign in
as `dba` is decided in IAM.

**Why a helper role creates the users.** When a user who is not a superuser creates a role, PostgreSQL makes the creator a
member of it, and the creator cannot undo that. RDS refuses passwords from every member of `rds_iam`, also indirect
ones. So if `platform_admin` created `api`, its own password would stop working: no second run, no emergency login. A
temporary role creates them instead and is dropped at the end, in one transaction. If the administrator would still end
up locked out, the script stops and changes nothing. Two consequences:

- `platform_admin` cannot change or remove the service users; `dba` can.
- A service added after the first run gets its user and schema, but `dba` cannot change or remove that user.

[scripts/test-database-setup.sh](../scripts/test-database-setup.sh) proves this in CI on a real PostgreSQL 18.

## Only provable on the real cluster

- [ ] The Job succeeds against RDS: `platform_admin` may grant `rds_iam` and the four `dba` rights (a missing one shows as
      a warning in the Job's log)
- [ ] A second run works, so the administrator's password still does
- [ ] `api` and `audit` sign in with an IAM token; `dba` signs in over the VPN
- [ ] The network rule lets the pods reach the Pod Identity agent (a link-local address on their own node)
- [ ] Another service, `decision-engine`, cannot reach the database
- [ ] The services become ready by themselves once their users exist
- [ ] Data survives a pod restart

## Maintenance

The certificate files are per region and kept twice, because Helm charts cannot share files; CI checks that they match.
A region without a file fails the render. The Job's image is pinned by digest in `platform/database/values.yaml`.
