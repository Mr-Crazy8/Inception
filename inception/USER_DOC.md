# User Documentation

## 1. What the stack provides

Three services, each in its own container:

- **NGINX** — the only entrypoint into the stack, reachable from outside
  on port 443 (HTTPS only).
- **WordPress (php-fpm)** — the actual website, not reachable directly
  from outside the stack.
- **MariaDB** — the database behind WordPress, not reachable from
  outside the stack either.

## 2. Start / stop the project

Run everything from the repository root:

| Command | Effect |
|---|---|
| `make` / `make up` | build images (if needed) and start all containers |
| `make down` | stop and remove containers, keep the data |
| `make clean` | remove containers, images, and networks |
| `make fclean` | full reset, **including persisted data** — use with care |
| `make re` | `fclean` then a fresh `make` |

Check what's running:
```
docker compose -f srcs/docker-compose.yml ps
```

## 3. Access the site and the admin panel

- **Website:** `https://anel-men.42.fr`
- **Admin dashboard:** `https://anel-men.42.fr/wp-admin`

Notes:
- Only HTTPS works — `http://anel-men.42.fr` will not connect, by design.
- The browser will warn about the certificate (it's self-signed for this
  project); accept it to continue.
- If the domain doesn't resolve, check `/etc/hosts` contains
  `127.0.0.1 anel-men.42.fr`.
- The admin login is **not** `admin`/`Admin`/anything containing
  "admin" — see the credentials section below for where to find it.

## 4. Credentials

All passwords (MariaDB root/user, WordPress admin) are provided as
**Docker secrets**, not plaintext — stored in files under `secrets/` at
the project root, never in `docker-compose.yml` or Git.

To find or change a credential:
1. Look in `secrets/` for the relevant file (see `docker-compose.yml`
   for which file maps to which service).
2. To change one, edit the file, then `make down && make up`.

**Important:** WordPress and MariaDB only apply credentials from
`secrets/` the *first* time they start (first-run initialization). If you
change a password after the stack has already been initialized once, the
running services keep using the old value until you either update it
manually inside the container, or wipe the data with `make fclean` and
rebuild.

## 5. Checking that everything is running correctly

- **Containers up?**
  ```
  docker compose -f srcs/docker-compose.yml ps
  ```
  All three should show `Up` (or `healthy`).

- **Logs for a specific service:**
  ```
  docker compose -f srcs/docker-compose.yml logs -f nginx
  docker compose -f srcs/docker-compose.yml logs -f wordpress
  docker compose -f srcs/docker-compose.yml logs -f mariadb
  ```

- **Site loads but shows a DB error:** MariaDB may still be starting —
  wait a few seconds and refresh; if it persists, check its logs.

- **Site unreachable:** confirm NGINX is running and nothing else on the
  host is already using port 443.

- **Data persists across restarts?** `make down`, then `make up`, then
  confirm previous posts/pages are still there. If not, the volumes
  aren't correctly mounted to `/home/anel-men/data/`.
