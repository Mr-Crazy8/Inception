# Inception — MariaDB Service: Complete Reference & Defense Notes

This document covers everything built, broken, and fixed for the `mariadb` service
in the Inception project. It is meant to be read start to finish once, then used
as a lookup/refresher before the defense.

---

## 1. Why MariaDB needs its own container at all

Inception's core rule is **one service = one container**, each built from its own
`Dockerfile`, each with a single responsibility. MariaDB is WordPress's database
backend. It has nothing to do with serving HTTP, nothing to do with PHP — its only
job is to store and serve relational data on port 3306. Bundling it into the
WordPress container would violate service isolation: you couldn't restart, rebuild,
scale, or patch the database independently of the web app, and a crash in one
process could take down the other for no architectural reason.

This is the same reasoning production systems use: a managed database (RDS, Cloud
SQL, a dedicated DB VM) is *always* a separate deployable unit from the app tier
that talks to it.

---

## 2. Final files, in full

### 2.1 `requirements/mariadb/Dockerfile`

```dockerfile
FROM debian:bookworm
RUN apt-get update && apt-get install -y mariadb-server  && rm -rf /var/lib/mysql/*
COPY conf/50-server.cnf  /etc/mysql/mariadb.conf.d/50-server.cnf
COPY tools/init.sh /init.sh
RUN chmod +x /init.sh
EXPOSE 3306
ENTRYPOINT ["/init.sh"]
```

### 2.2 `requirements/mariadb/conf/50-server.cnf`

```ini
[mysqld]
bind-address = 0.0.0.0
```

### 2.3 `requirements/mariadb/tools/init.sh`

```bash
#!/bin/bash
DB_ROOT_PASSWORD=$(cat /run/secrets/db_root_password)
DB_PASSWORD=$(cat /run/secrets/db_password)
if [ ! -d "/var/lib/mysql/mysql" ] ; then
        mkdir -p /run/mysqld && chown mysql:mysql /run/mysqld
        mariadb-install-db --user=mysql
        mysqld --user=mysql &
        until mysqladmin ping --silent; do
                sleep 1
        done
        mysql -u root <<-EOSQL
        CREATE DATABASE IF NOT EXISTS wordpress;
        CREATE USER 'wpuser'@'%' IDENTIFIED BY '$DB_PASSWORD';
        GRANT ALL PRIVILEGES ON wordpress.* TO 'wpuser'@'%';
        ALTER user 'root'@'localhost' IDENTIFIED BY '$DB_ROOT_PASSWORD';
        EOSQL
        mysqladmin -u root -p"$DB_ROOT_PASSWORD" shutdown
fi
exec mysqld_safe
```

### 2.4 `docker-compose.yml` (mariadb service + top-level blocks)

```yaml
services:
        mariadb:
           build: ./requirements/mariadb
           image: ft_mariadb
           container_name: mariadb
           volumes:
              - mariadb_data:/var/lib/mysql
           secrets:
              - db_root_password
              - db_password
volumes:
        mariadb_data:
secrets:
        db_root_password:
                file: ./secrets/db_root_password.txt
        db_password:
                file: ./secrets/db_password.txt
```

---

## 3. Dockerfile — line by line

```dockerfile
FROM debian:bookworm
```
Base image. 42 Inception explicitly requires you to build from a plain OS base
(a "penultimate" stable Linux image), **not** from an existing `mariadb` image on
Docker Hub. This is the whole point of the project: you assemble the service
yourself from the ground up rather than relying on someone else's pre-baked image,
so you understand and can defend every piece of it. `bookworm` is Debian 12's
stable release codename, pinned explicitly — no `latest` tag, because `latest` is
a moving target that silently changes what you build tomorrow, breaking
reproducibility.

```dockerfile
RUN apt-get update && apt-get install -y mariadb-server  && rm -rf /var/lib/mysql/*
```
Three things chained into **one single layer** with `&&`:

1. `apt-get update` — refreshes the package index inside the image so `install`
   can find current package versions. This must be in the *same* `RUN` as the
   `install` that follows it, or you risk Docker's build cache reusing a stale
   `update` layer while grabbing whatever packages exist *now* — a classic "works
   today, breaks in six months" bug.
2. `apt-get install -y mariadb-server` — installs the MariaDB server binaries.
   Debian's package postinstall script, as a side effect, **auto-initializes**
   `/var/lib/mysql` at install time — it runs its own bootstrap and leaves a
   populated system database directory sitting in the image filesystem.
3. `rm -rf /var/lib/mysql/*` — **wipes that auto-initialized data**. This line
   was not in the original design; it was added mid-debugging session to fix a
   real bug (full story in Section 5). Without it, the image ships with a
   pre-baked `/var/lib/mysql` that later collides with your intended first-run
   logic in `init.sh`.

Why chain all three in one `RUN` instead of three separate `RUN` lines? Docker
caches each layer. If `install` and the `rm` were separate layers, and you later
changed something unrelated, Docker could still serve the *install* layer from
cache without re-running the cleanup — depending on exact ordering, this is more
about keeping the "install then immediately clean" step atomic and intentional,
and it also keeps the final image smaller (nothing paid for, deleted a layer
later still keeps the bytes in image history unless done in the same layer).

```dockerfile
COPY conf/50-server.cnf  /etc/mysql/mariadb.conf.d/50-server.cnf
```
Copies your custom config fragment into MariaDB's *conf.d* include directory.
`/etc/` is the Linux convention for configuration files (as opposed to `/var/`,
which is for variable/runtime data like the actual database contents) —
`mariadb.conf.d/` is a drop-in directory the main MariaDB config includes
automatically, so you don't have to edit the shipped main config file at all;
you just drop a numbered fragment in and it gets merged in. `50-` is a
convention for load-order priority among multiple `.cnf` fragments.

```dockerfile
COPY tools/init.sh /init.sh
RUN chmod +x /init.sh
```
Copies your bootstrap script into the image root and makes it executable.
`chmod +x` is required — without the execute bit, the kernel refuses to run it
directly even if the shebang is correct.

```dockerfile
EXPOSE 3306
```
Documentation metadata, not a firewall rule. `EXPOSE` does **not** publish the
port to the host by itself — it's purely informational, telling anyone reading
the Dockerfile (and tools like `docker network` introspection) which port the
process inside listens on. Actual host-port publishing only happens with `-p`/
`ports:` — which Inception deliberately does **not** use for MariaDB, since it
should only be reachable from other containers on the internal Docker network,
never from outside the Docker host. This is the least-privilege / minimal-attack-
surface principle: only NGINX gets a port exposed to the outside world.

```dockerfile
ENTRYPOINT ["/init.sh"]
```
Exec-form (JSON array) `ENTRYPOINT`, **not** shell form. Exec form means the
kernel `execve()`s `/init.sh` directly as PID 1, without an intermediate shell
process wrapping it. This matters for two reasons already covered earlier in
this mentorship: (1) PID 1 gets the OS's real init responsibilities — reaping
zombies, receiving signals directly — and (2) it's *why* the shebang line
(`#!/bin/bash`) at the top of `init.sh` is mandatory: since the kernel is
`execve`-ing the file itself rather than a shell interpreting it, the kernel
needs the shebang to know which interpreter to hand the script to. This was
one of the real bugs hit this session (see Section 5).

---

## 4. `50-server.cnf` — line by line

```ini
[mysqld]
bind-address = 0.0.0.0
```

`[mysqld]` is a section header — everything under it configures the `mysqld`
server process specifically (MariaDB's config format supports multiple sections
for different tools: `[client]`, `[mysqld]`, `[mysqld_safe]`, etc.).

`bind-address = 0.0.0.0` tells `mysqld` to listen on **all** network interfaces
inside the container, not just `127.0.0.1` (localhost). This is required because
Debian's MariaDB package ships with a default of binding only to `127.0.0.1` —
which would make it reachable only from *inside the same container's network
namespace*, i.e., unreachable from the `wordpress` container entirely, since
containers reach each other over the bridge network as separate hosts. Binding
to `0.0.0.0` lets MariaDB accept the connection arriving on its container's
network interface from the Docker bridge — from `wordpress` addressing it by
container name (Docker's embedded DNS resolves `mariadb` → the container's
internal IP).

This is **not** a security hole the way it would be on a bare host exposed to
the internet — because there is no `ports:`/`-p` mapping publishing 3306 to the
Docker host or outside world (see `EXPOSE` explanation above). `0.0.0.0` here
only means "reachable from the Docker network," and the Docker network itself is
the isolation boundary.

---

## 5. `init.sh` — full debugging story, in the order it actually happened

This is the part most worth being able to narrate cleanly in the defense,
because it demonstrates *why* each line exists, not just that it's there.

### 5.1 The idempotency problem — why the `if` guard exists at all

A container can be stopped and restarted, or the image rebuilt while the volume
persists. If the full setup — creating the database, creating the user, setting
root's password — reran on every single start, the second run would try:

```sql
ALTER USER 'root'@'localhost' IDENTIFIED BY '...';
```

on a root account that **already has a password set from the first run**, while
the script is connecting as `mysql -u root` with **no password argument at all**.
On the second run this authentication fails outright, and the whole `EOSQL` block
aborts. Worse, without a guard, you'd also be trying to `CREATE USER` on a user
that already exists, which errors depending on flags. The guard exists so the
expensive, state-mutating first-run bootstrap **only ever runs exactly once**,
and every subsequent container start just re-attaches to already-initialized
data and starts the server normally.

```bash
if [ ! -d "/var/lib/mysql/mysql" ] ; then
    ...
fi
```

`/var/lib/mysql/mysql` (the `mysql` *system database*, containing `mysql.user`,
`mysql.db`, privilege tables, etc.) only exists once MariaDB has actually been
initialized. Its absence is used as the signal for "this is a genuinely fresh
data directory, run first-time setup." Its presence means "already initialized,
skip straight past this whole block."

### 5.2 Bug #1 — stale volume masking the guard during testing

Named volumes (`mariadb_data`) persist independently of container lifecycle.
`docker compose down` removes the container and network, but **not** volumes.
Early in debugging, repeated `docker compose up --build` cycles were silently
reusing an old, already-populated `mariadb_data` volume from a previous test —
so the `if` guard correctly saw `/var/lib/mysql/mysql` already present and
skipped the block, even though the *script itself* had changed and needed to be
re-tested from a true first run. Fix: `docker compose down -v` to remove the
named volume too, forcing a genuinely empty volume on the next `up`, so the
first-run path could actually be exercised again during testing. (This isn't a
bug in the shipped script — it's a testing-methodology lesson: know what state
your volumes are in before trusting what a debug run tells you.)

### 5.3 Bug #2 — image-bake-time data silently defeating the guard for real

Even with a genuinely fresh, empty named volume, the `if` guard was *still*
evaluating false on what should have been a true first run. Root cause: as
covered in Section 3, `apt-get install mariadb-server` auto-initializes
`/var/lib/mysql` **at image build time** (this is Debian's packaging behavior,
not anything we asked for). Docker has a specific, easy-to-forget volume rule:

> When a named volume is mounted onto a directory that already has content
> baked into the image, and the volume is empty at first use, Docker copies the
> image's existing content into the volume before the container's process runs.

So the "empty" volume wasn't actually empty by the time `init.sh` ran — Docker
had already copied the image's pre-baked `/var/lib/mysql` (including its
already-existing `mysql/` system directory) into it. The guard correctly saw
`mysql/` was present — but for the wrong reason, and pointing at data that
wasn't set up the way our script expects (no `wordpress` DB, no `wpuser`, no
custom root password).

**Fix:** add `rm -rf /var/lib/mysql/*` to the Dockerfile right after
`apt-get install`, wiping the auto-initialized content so the image itself
ships with a truly empty `/var/lib/mysql`. Now there is nothing for Docker to
copy into a fresh volume, and the `if` guard's first real run is a genuine
first run.

### 5.4 Bug #3 — exec format error (missing shebang)

`ENTRYPOINT ["/init.sh"]` (exec form) causes the kernel to `execve()` the file
directly, with no shell wrapping it. Without a `#!/bin/bash` line as the
**literal first line** of the file, the kernel has no way to know which
interpreter should run the script's contents, and refuses to execute it at all
(`exec format error`). Fix: add `#!/bin/bash` as line 1. This is a Linux kernel
behavior, not a Docker-specific one — it applies to any executable script run
directly, container or not.

### 5.5 Bug #4 — unix socket bind failure

```
Can't start server: Bind on unix socket, /run/mysqld/mysqld.sock
```

`/run` is `tmpfs` — an in-memory filesystem that is **wiped clean on every
container start**, unlike `/var/lib/mysql` which is the actual persistent
volume. On a normal Debian host, `systemd` or `mysqld_safe` normally creates
`/run/mysqld/` (with correct ownership) before the server process ever starts.
But `init.sh` calls `mysqld --user=mysql &` **directly**, bypassing
`mysqld_safe`'s usual setup work entirely — so nothing had created that
directory, and `mysqld` couldn't create its socket file in a directory that
didn't exist. Fix:

```bash
mkdir -p /run/mysqld && chown mysql:mysql /run/mysqld
```

placed before the `mysqld --user=mysql &` call, so the directory exists with
the correct owner (the server refuses to write its socket into a directory it
doesn't own) before the server tries to bind to it.

### 5.6 Bug #5 — missing system tables (`mysql.plugin`, `mysql.db`)

```
[ERROR] Could not open mysql.plugin table
[ERROR] Fatal error: Can't open and lock privilege tables: Table 'mysql.db' doesn't exist
```

Direct consequence of fixing Bug #2 (5.3): once the Dockerfile started wiping
`/var/lib/mysql/*` at build time, the image genuinely had *nothing* in
`/var/lib/mysql` — which is correct for persistence, but meant nothing had ever
actually created MariaDB's own system tables (`mysql.user`, `mysql.db`,
`mysql.plugin`, etc.) either. On a stock Debian install, the package
postinstall script normally runs an install-db step for you; that's exactly
what got deliberately removed. `mysqld --user=mysql &` expects those system
tables to already exist — it doesn't create them itself.

Fix: explicitly call the initialization tool before starting the server:

```bash
mariadb-install-db --user=mysql
```

placed **before** `mysqld --user=mysql &` (it must run first — it creates the
base `mysql` system database on disk; only after that exists does starting the
server and connecting to it make sense at all).

### 5.7 Final correct sequence inside the `if` block, and why this exact order

```bash
mkdir -p /run/mysqld && chown mysql:mysql /run/mysqld   # (1)
mariadb-install-db --user=mysql                          # (2)
mysqld --user=mysql &                                     # (3)
until mysqladmin ping --silent; do sleep 1; done          # (4)
mysql -u root <<-EOSQL ... EOSQL                           # (5)
mysqladmin -u root -p"$DB_ROOT_PASSWORD" shutdown          # (6)
```

1. Prepare the runtime socket directory (tmpfs, must be redone every start,
   but only matters/is called here since we're inside the "first run" block —
   note: this is actually a latent detail worth being aware of, see Section 7).
2. Create the base `mysql` system database on disk — must exist before the
   server can start against this data directory at all.
3. Start the server **in the background** (`&`) so the script can continue
   running commands against it instead of blocking forever.
4. Because starting a server is not instantaneous, poll with `mysqladmin ping`
   in a loop until it actually answers — without this, the next step would
   race against a server that isn't ready yet and fail intermittently.
5. Run the actual one-time setup: create the `wordpress` database, create
   `wpuser` with the password read from the Docker secret, grant it privileges,
   and set root's password (also from a secret, never hardcoded).
6. Cleanly shut down this background server instance — because...

```bash
exec mysqld_safe
```

...the *real*, long-lived foreground server process for the container's
lifetime is started here, via `mysqld_safe` (MariaDB's supervisor wrapper that
restarts `mysqld` if it crashes, and is the officially recommended way to run
it long-term — as opposed to the raw `mysqld --user=mysql &` used only
transiently for the setup step above). `exec` replaces the shell process
running `init.sh` with `mysqld_safe` directly, rather than spawning it as a
child — so `mysqld_safe` becomes PID 1 of the container, correctly receiving
signals (e.g. `SIGTERM` on `docker stop`) directly instead of them being sent to
a shell that might not forward them.

---

## 6. `docker-compose.yml` — line by line

```yaml
services:
        mariadb:
```
Declares one service named `mariadb`. The service name becomes the container's
DNS hostname on the Compose-created network — this is how `wordpress` will
later reach it, simply by connecting to host `mariadb`, no IP addresses
hardcoded anywhere.

```yaml
           build: ./requirements/mariadb
```
Tells Compose to build an image from the Dockerfile found in that directory,
rather than pulling a pre-built image from a registry. Path is relative to
`docker-compose.yml`'s own location, not your current shell directory.

```yaml
           image: ft_mariadb
```
Names the resulting built image `ft_mariadb` (instead of an auto-generated
name like `srcs_mariadb`). Purely for clarity when running `docker images`.

```yaml
           container_name: mariadb
```
Pins the container's actual name to exactly `mariadb` instead of Compose's
default auto-generated name (`srcs-mariadb-1` or similar). Also reconfirms the
DNS name other containers will use.

```yaml
           volumes:
              - mariadb_data:/var/lib/mysql
```
Mounts the named volume `mariadb_data` onto `/var/lib/mysql` inside the
container — this is what makes the database's actual data survive container
recreation. Named volume (not a bind mount) because Inception's requirements
specify data must persist under a defined host path managed by Docker itself,
and because a named volume is portable/independent of any particular host
directory structure inside the project repo.

```yaml
           secrets:
              - db_root_password
              - db_password
```
Mounts these two declared secrets into the container at `/run/secrets/<name>`
— `/run/secrets/db_root_password` and `/run/secrets/db_password`, matching
exactly what `init.sh` reads with `cat`. This is the **service-level** half of
Compose secrets: it says "give *this* container access to these secrets."

```yaml
volumes:
        mariadb_data:
```
Top-level declaration that `mariadb_data` is a named volume Compose should
manage (create if it doesn't exist, keep across `down`, remove only on
`down -v`). Empty body here means "use Docker's defaults" (a local-driver
volume) rather than specifying a custom driver or external volume.

```yaml
secrets:
        db_root_password:
                file: ./secrets/db_root_password.txt
        db_password:
                file: ./secrets/db_password.txt
```
Top-level declaration of where each secret's **actual plaintext content**
comes from on the host — a local file, relative to `docker-compose.yml`'s
location. This is the source; the per-service `secrets:` list above is what
grants a specific container access to it. This two-level pattern (declare at
top level, then opt individual services in) mirrors the `volumes:` pattern
exactly, and exists so the same secret can be shared across multiple services
(e.g. `db_password` will also be needed by `wordpress` later) without
duplicating the file reference.

**Why secrets instead of `environment:`?** Environment variables set in a
compose file are visible in plaintext to anyone running `docker inspect` or
`docker exec ... env` against the container — including anyone who gets shell
access, and anyone who can read your compose file if it ever leaks. Docker
secrets are mounted as files with restricted permissions and are the
Compose-native mechanism to avoid ever putting credentials in an inspectable
environment variable or, worse, hardcoded in a Dockerfile/committed to git.
The secret **file paths** (`./secrets/*.txt`) are listed in `.gitignore`
precisely because their content is the actual plaintext credential.

---

## 7. Open/worth-revisiting details

- `mkdir -p /run/mysqld && chown mysql:mysql /run/mysqld` currently only runs
  inside the `if` first-run block. Since `/run` is tmpfs and wiped on **every**
  container start (not just the first), this technically means on a normal
  restart (second+ run, guard is false), the script skips straight to
  `exec mysqld_safe` — which itself is responsible for recreating
  `/run/mysqld` before starting `mysqld` for real. This has worked in testing
  because `mysqld_safe` does its own equivalent setup — but it's worth being
  able to explain in the defense *why* it isn't a problem on restart, rather
  than just noting it works.
- Healthcheck / `depends_on` between `mariadb` and `wordpress` has not been
  added yet — queued for when the `wordpress` service is wired up, so
  WordPress's own init doesn't race against a MariaDB that isn't ready yet.

---

## 8. Defense Q&A — rapid fire

**Q: Why build MariaDB from `debian:bookworm` instead of the official `mariadb`
image on Docker Hub?**
A: The project requires building the image yourself from a base OS, so you
understand and can explain every component installed, rather than trusting an
opaque pre-built image. It also avoids `latest`-tag-style version drift and
ties reproducibility to a pinned, understood base.

**Q: Why is there no `ports:` mapping for MariaDB?**
A: Least privilege / minimal attack surface — only NGINX needs to be reachable
from outside the Docker host. MariaDB only needs to be reachable from
`wordpress`, and containers on the same Compose network can already reach each
other by service name without any port being published to the host.

**Q: Why `bind-address = 0.0.0.0` if you just said minimal exposure matters?**
A: Those are two different boundaries. `0.0.0.0` controls which *network
interfaces inside the container* mysqld listens on — needed so it accepts
connections arriving via the Docker bridge from other containers, not just
`127.0.0.1` inside its own container. It has nothing to do with the *outside
world*, because there's no host port published at all; the Docker network
itself is the actual isolation boundary.

**Q: Walk me through what happens the very first time this container starts,
from `docker compose up` to a ready database.**
A: Compose builds the image (or reuses cache), creates the `mariadb_data`
volume if it doesn't exist, starts the container, kernel `execve`s `/init.sh`
as PID 1. Secrets are read from `/run/secrets/*`. The `if` guard sees no
`mysql` system directory in the (fresh) volume, so: creates the tmpfs socket
dir, runs `mariadb-install-db` to lay down system tables, starts `mysqld` in
the background, polls until it responds to `mysqladmin ping`, runs the SQL to
create the `wordpress` database, `wpuser`, and set root's password, cleanly
shuts that instance down, then `exec`s into `mysqld_safe` as the real,
long-lived server process.

**Q: What happens on the second start (container recreated, volume kept)?**
A: The guard now sees `/var/lib/mysql/mysql` already exists in the volume, so
the entire first-run block is skipped — no re-install, no re-creating the
already-existing database/user, no attempting `ALTER USER` again (which would
fail auth since root now already has the password from run one). Script goes
straight to `exec mysqld_safe`.

**Q: Why `exec mysqld_safe` at the end instead of just calling `mysqld_safe`
normally?**
A: `exec` replaces the current shell process image with `mysqld_safe` instead
of spawning it as a child. This makes `mysqld_safe` PID 1 of the container, so
it receives signals like `SIGTERM` (from `docker stop`) directly, rather than
those signals going to a shell wrapper that may not forward them properly.

**Q: Why use Docker secrets instead of environment variables for the
passwords?**
A: Environment variables set via Compose are visible in plaintext to anyone
running `docker inspect` or `docker exec ... env` on the container. Secrets are
mounted as files under `/run/secrets/`, keeping credentials out of inspectable
container metadata, and the plaintext source files are gitignored so they're
never committed.