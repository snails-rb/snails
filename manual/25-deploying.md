# Deploying

A Snails app is one native binary. The project builds it into a small container image, so the same image runs on a laptop, a single server, or a container platform. The machine that runs it doesn't need the compiler.

## Build the image

```sh
bin/build-image
```

The first build is the slowest. Later builds reuse the cache. The last lines name the image and a run command:

```text
[snails] image ready: myapp:local
[snails] next: docker run --rm -p 3000:3000 -v app_storage:/snails/storage myapp:local
```

## Run it

```sh
docker run --rm -p 3000:3000 -v app_storage:/snails/storage myapp:local
```

Open http://localhost:3000/up and you get `{"status":"ok"}`. The named volume keeps the SQLite database between runs. For PostgreSQL, pass the connection string instead of the volume:

```sh
docker run --rm -p 3000:3000 -e PG_URL=postgres://... myapp:local
```

The framework needs the database client library, `tzdata`, and the binary's dynamic libraries. The generated `Dockerfile` installs them. A host binary needs the same packages on the host.

## Deploy to a single server

The project includes a `compose.yml` for one host. The standard release is three commands, run on the server. Build the image, apply database changes, then start the app (and PostgreSQL when selected) on `127.0.0.1:3000`.

1. (PostgreSQL only) Set `POSTGRES_PASSWORD` in `.env` before the first start. PostgreSQL keeps the first volume's password, so changing it after `up` disconnects the app — use a new volume, or run `ALTER USER` and update `.env` too. The value goes into `PG_URL` as-is, so use a URL-safe password (letters, digits, `-._~`). For other characters, set `PG_URL` separately with a percent-encoded password.

2. Release it:

   ```sh
   bin/compose build
   bin/compose run --rm app snails migrate apply
   bin/compose up -d --wait
   ```

   Keep the order. The build puts the migration runner and the `db/migrate` files into the image. `apply` applies them to the deployed database, and `up -d --wait` starts the app and waits for its health check. If `apply` fails, don't run `up`.

3. On the server, check that `curl http://127.0.0.1:3000/up` returns `{"status":"ok"}`.

4. For a public TLS host, replace `:80` in `deploy/Caddyfile` with your domain and start the proxy profile:

   ```sh
   bin/compose --profile proxy up -d
   ```

5. Open `https://<your-domain>/up`.

The app port stays on `127.0.0.1:3000`. Caddy is the only public entry point. The SQLite database lives in `./storage` on the host. While the app runs, back it up with `sqlite3 ./storage/production.sqlite3 ".backup backup.sqlite3"` (or `VACUUM INTO`). A plain directory copy is safe only after `bin/compose stop app`. For PostgreSQL, use `pg_dump`.

## Split jobs into a worker container

A long-running job can stall serving in the same process (see [Concurrency](23-concurrency.md)). The app can build a second binary for jobs and run it as its own container on the same database and image. Stamp the target and add the worker binary to the image — `snails generate worker` prints the exact copy line:

```dockerfile
COPY --from=app-build "/app/build/bin/<app>-worker" /usr/local/bin/app-worker
```

Then run two services from the one image. The server enqueues only (`WORKER_CONCURRENCY=0`); the worker drains:

```yaml
services:
  app:
    # ... the usual app service, plus:
    environment:
      WORKER_CONCURRENCY: "0"
  worker:
    image: ${APP_IMAGE:-<app>:local}
    command: ["/usr/local/bin/app-worker"]
    restart: unless-stopped
    healthcheck:
      disable: true
    environment:
      SNAILS_ENV: production
      DATABASE_PATH: /snails/storage/production.sqlite3   # or PG_URL, as the app service has it
    volumes:
      - ./storage:/snails/storage   # sqlite only, same mount as the app service
    depends_on:
      db:
        condition: service_healthy   # postgresql only
```

The worker service has no ports and disables the image's `/up` healthcheck: it never listens. Its liveness is the process itself — a stopped job loop exits the process non-zero and the restart policy brings it back. On a stop signal it lets the claimed job finish before exiting, so give long jobs a stop grace longer than the longest job (`stop_grace_period` in compose, `TimeoutStopSec` under systemd). When observability is configured, the worker also sends loop health metrics over OTLP `/v1/metrics` (see [Observability](33-observability.md)). A missing series is the signal that the worker stopped reporting.

The release order does not change: build, apply migrations with the app service, then start both services. Producer-only mode needs the DB-backed queue — with `ActiveJob::ProcessQueue` the server refuses to boot rather than strand jobs. On SQLite both containers share one file on one host; do not put that file on shared storage across hosts. [Background Jobs](15-background-jobs.md) covers the settings.

## Update a deployment

If the app has database changes, run the same three commands on the server. Build first — the migration runner and the `db/migrate` files are inside the image, so running a migration before the build applies the previous image's files. Then apply, then start the new version. `app` is the service name in `compose.yml`. `snails` is the runner on the image's `PATH`.

```sh
bin/compose build
bin/compose run --rm app snails migrate apply
bin/compose up -d --wait
```

If another system owns the database schema, set `DB_OWNER="external"` in `pins.toml` and skip the migration command. Apply the change in the owning system. The migration commands refuse to write DDL when `DB_OWNER` is `"external"`, and `check` reports the expected state instead.

The server never changes the schema on boot. A bare `snails migrate apply` on the host targets the development database, not the deployed one, so run it through compose.

## Environment

The container needs these settings. The generated `compose.yml` and `Dockerfile` fill in the mode, the port, and the database target:

| Variable | Value |
|---|---|
| `SNAILS_ENV` | `production` |
| `PORT` | `3000` |
| `DATABASE_PATH` | SQLite file inside the container, or leave unset with `PG_URL` |
| `PG_URL` | PostgreSQL connection string, when that adapter is selected |
| `SECRET_KEY_BASE` | Required when the app signs tokens; generate with `openssl rand -hex 64` |
| `REVISION` | Optional deployment identifier; a `REVISION` file works too |

A deployment secret belongs in the platform's secret store or the untracked `.env`, never in `compose.yml` or the image. `POSTGRES_PASSWORD`, `PUID`, and `PGID` are the compose-specific values. See [Configuration](16-configuration.md) for the complete list.

## Other platforms

The image is a standard container image. On Fly.io, Cloud Run, Kubernetes, or a host with systemd, point the platform at the same `Dockerfile` and pass the same environment variables. Use `GET /up` as the health check. Run `snails migrate apply` from the image in the platform's release or deploy step, before the new version receives traffic.

`bin/build-binary` writes `build/<app>` for a host that runs the binary directly. Install the runtime libraries and time zone data, and run it under a supervisor such as systemd. The binary starts one process. Run multiple copies or containers when you need more capacity. [Concurrency](23-concurrency.md) covers the process model.

A one-shot app ships a binary without an image; [Running Programs](26-running-programs.md) covers the timer and cron setup.

[Updating Snails](27-updating-snails.md) covers a framework bump and its rebuild.
