# Developer Documentation

## 1. Setting up the environment from scratch

**Prerequisites:**
- Docker + Docker Compose (v2, `docker compose`)
- `make`
- `anel-men.42.fr` mapped to `127.0.0.1` in `/etc/hosts`
- Host data directories under `/home/anel-men/data/` (created by the
  Makefile on first run if they don't already exist)

**Repository layout:**
```
srcs/
├── docker-compose.yml
├── .env                    # non-secret configuration
├── requirements/
│   ├── nginx/       (Dockerfile, conf, entrypoint)
│   ├── wordpress/   (Dockerfile, conf, entrypoint)
│   └── mariadb/     (Dockerfile, conf, entrypoint)
secrets/                    # credential files, not committed to Git
Makefile
```

**Configuration files to fill in before first build:**
- `srcs/.env` — non-sensitive settings (domain, DB name, WordPress site
  URL, non-admin username, etc.). See the `.env.example` at the same path
  for the expected keys.
- `secrets/` — one file per credential (MariaDB root password, MariaDB
  application-user password, WordPress admin password). Check
  `srcs/docker-compose.yml`'s `secrets:` section for the exact filenames
  each service expects, and create those files with the actual values.
  These files must **never** be committed to Git.

## 2. Build and launch

Everything goes through the Makefile, which wraps `docker compose`:

```
make          # build images (if needed) and start the stack
```

| Target | Underlying action |
|---|---|
| `make` / `make up` | `docker compose -f srcs/docker-compose.yml up -d --build` |
| `make down` | `docker compose -f srcs/docker-compose.yml down` |
| `make clean` | stop + remove containers, images, and networks |
| `make fclean` | `clean` + remove volumes and wipe host data dirs |
| `make re` | `fclean` then `make` |

To rebuild a single service after editing its Dockerfile:
```
docker compose -f srcs/docker-compose.yml build wordpress
docker compose -f srcs/docker-compose.yml up -d wordpress
```

## 3. Managing containers and volumes

**Containers:**
```
docker compose -f srcs/docker-compose.yml ps            # status
docker compose -f srcs/docker-compose.yml logs -f <svc> # live logs
docker compose -f srcs/docker-compose.yml exec <svc> sh # shell inside
docker compose -f srcs/docker-compose.yml restart <svc> # restart one
```

**Volumes:**
```
docker volume ls                        # list all volumes
docker volume inspect srcs_wordpress    # see Mountpoint, driver_opts
docker volume inspect srcs_mariadb
```

**Networks:**
```
docker network ls
docker network inspect srcs_inception   # confirm containers + subnet
```

**Full inspection of a running container** (useful for debugging
entrypoint/env/secret issues):
```
docker inspect <container_name>
```

## 4. Data storage and persistence

Two named volumes back the two stateful services:

| Volume | Mounted in container at | Host path (via `driver_opts`) |
|---|---|---|
| `wordpress` (or `wp_data`) | `/var/www/html` | `/home/anel-men/data/wordpress` |
| `mariadb` (or `db_data`) | `/var/lib/mysql` | `/home/anel-men/data/mariadb` |

These are Docker-managed named volumes configured with the `local`
driver and `driver_opts: {type: none, o: bind, device: <host path>}` —
so they're pinned to a known, inspectable host location (as required by
the subject) while still being tracked by Docker as first-class volume
objects (`docker volume ls`/`inspect` work normally, unlike a raw bind
mount).

**Why this matters for development:**
- Data written by WordPress (uploads, `wp-config.php`) and by MariaDB
  (the actual database files) survive `make down` / `make up` and
  container rebuilds, because the volume — not the container's writable
  layer — is where that data actually lives.
- Only `make fclean` removes it, since that target explicitly deletes the
  volumes and the host directories backing them.
- To manually inspect persisted data, look directly under
  `/home/anel-men/data/wordpress` and `/home/anel-men/data/mariadb` on
  the host — the files are visible there, not hidden inside a container.

**First-run vs subsequent-run behavior:** each service's entrypoint
script checks for a marker indicating it has already been initialized
(WordPress checks for `wp-config.php`; MariaDB checks whether its data
directory is already populated). On first run it performs setup (install
WordPress, create the database/users) using the values from `secrets/`
and `.env`; on every later run it skips setup and starts the service
directly against the existing persisted data.
