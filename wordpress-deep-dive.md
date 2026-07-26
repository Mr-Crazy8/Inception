# Inception — WordPress Service Deep Dive

This document breaks down every file in the `wordpress` service — the `Dockerfile`,
`conf/www.conf`, and `tools/init.sh` — line by line, plus the architectural
decisions and open issues surrounding them.

---

## 1. Big Picture — What is this container's job?

The subject requires:

> "A Docker container that contains WordPress + php-fpm (it must be installed and
> configured) only, **without nginx**."

So this container's entire responsibility is: **execute PHP code**. It does not
serve HTTPS, it does not terminate TLS, it does not even listen on a "web" port
in the traditional sense (port 80/443). It listens on port **9000** using a
protocol called **FastCGI**, waiting for NGINX to hand it PHP execution requests.

Mental model: think of NGINX as the receptionist (handles all incoming HTTP/HTTPS
traffic, decides what to do with each request), and this WordPress/php-fpm
container as the back-office accountant who only does one specific job (run PHP)
when handed a specific file to execute — the accountant never talks to the
outside world directly.

---

## 2. The Dockerfile, Line by Line

```dockerfile
FROM debian:bookworm
```

- `bookworm` is Debian 12, the current stable release at time of writing — and per
  the subject, must be the **penultimate stable** version, not `latest`, which is
  exactly what this satisfies (no floating tag).
- Every `RUN`, `COPY`, etc. below builds a new filesystem layer on top of this base
  image. Debian's package manager (`apt`) is available from this point forward.

```dockerfile
RUN apt-get update && apt-get install -y php php-fpm \
    php-gd php-imagick php-mbstring php-xml php-curl \
    php-zip php-mysqli curl &&                       \
    curl -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar \
    && chmod +x wp-cli.phar && mv wp-cli.phar /usr/local/bin/wp
```

This is deliberately **one single `RUN` instruction**, not several. Why that
matters: each `RUN` creates one new image layer. If you split `apt-get update`
into its own `RUN` and `apt-get install` into a separate one, Docker's build
cache can serve you a **stale** `apt-get update` layer from days/weeks ago on a
rebuild, while `install` pulls package lists that no longer match — a classic
"works today, breaks on rebuild" bug. Chaining with `&&` in one instruction
guarantees update and install always run together, fresh, as one atomic unit.

Breaking down each piece:

- `apt-get update` — refreshes the local package index (list of available
  packages + versions from Debian's repos). Does **not** install anything by
  itself.
- `apt-get install -y php php-fpm ...` — `-y` auto-confirms prompts (required in
  a non-interactive build context — there's no human sitting there to type `y`).
  The package list:
  - `php` — the CLI interpreter and core PHP runtime.
  - `php-fpm` — **FastCGI Process Manager**. This is the actual daemon that will
    run persistently in this container. It's a separate package from plain `php`
    because `php-fpm` is specifically the server-mode component that listens on
    a socket/port and manages a pool of PHP worker processes — as opposed to the
    plain `php` CLI binary, which just runs one script and exits.
  - `php-gd`, `php-imagick` — image processing libraries WordPress uses for
    thumbnail generation, media editing.
  - `php-mbstring` — multibyte string handling (required for correct UTF-8/i18n
    text handling — WordPress core actually requires this).
  - `php-xml` — XML parsing, used by WordPress's XML-RPC and various import/export
    features.
  - `php-curl` — lets PHP make outbound HTTP requests (WordPress uses this for
    update checks, plugin installs, etc.).
  - `php-zip` — handles `.zip` extraction (theme/plugin installs).
  - `php-mysqli` — **the actual database driver.** This is the extension that
    lets PHP talk to MariaDB/MySQL at all. Without this, WordPress cannot connect
    to the database no matter how correct your `wp-config.php` is.
  - `curl` — the command-line HTTP client, needed for the next step (downloading
    `wp-cli`), not a PHP extension.
- `curl -O https://raw.githubusercontent.com/.../wp-cli.phar` — downloads the
  **WP-CLI** tool itself. `-O` saves it under its remote filename (`wp-cli.phar`)
  into the current working directory (which, absent a `WORKDIR` instruction, is
  `/` — worth being deliberate about, but harmless here since we immediately move
  it).
- `.phar` = "PHP Archive" — a single executable file bundling an entire PHP
  application (WP-CLI itself is written in PHP) into one portable file, similar
  conceptually to a Java `.jar`.
- `chmod +x wp-cli.phar` — marks it executable at the Linux permission-bit level;
  without this, the kernel refuses to run it as a program even if you invoke it
  directly.
- `mv wp-cli.phar /usr/local/bin/wp` — moves it into a directory that's already
  on the default `$PATH`, **and renames it to `wp`** in the same step. This is
  why every subsequent `wp core download`, `wp config create`, etc. command in
  `init.sh` works as a bare `wp` command — the shell finds it via `$PATH`
  resolution, no full path needed.

> **Important nuance for defense:** `wp-cli` is a *management/automation tool*
> that talks to WordPress's PHP codebase and the database directly — it's not a
> WordPress package itself, it's not `php-fpm`, and it plays no role once the
> site is running. It only matters at **first-run initialization**.

```dockerfile
COPY tools/init.sh /init.sh
COPY conf/www.conf /etc/php/8.2/fpm/pool.d/www.conf
```

- `COPY` reads from the **build context** (the directory you pointed `docker
  build`/Compose's `build:` key at) on the host, and writes into the image
  filesystem, creating a new layer each time.
- `init.sh` lands at `/init.sh` — root of the container's filesystem, a
  deliberate, simple, memorable location.
- `www.conf` overwrites the **default** php-fpm pool config that the
  `php-fpm` package itself ships with at that exact path
  (`/etc/php/8.2/fpm/pool.d/www.conf`). This is critical: if you named your file
  differently or put it in the wrong directory, php-fpm would still boot up fine
  — using its **stock defaults** — while your custom config sits unused,
  ignored, doing nothing. Silent failure mode, not a crash. Always double check
  path correctness for config-overwrite `COPY`s like this.

```dockerfile
RUN chmod +x /init.sh
```

- Same reasoning as `wp-cli.phar` above — Linux requires the executable bit set
  before the kernel will run a file as a program, regardless of what shebang line
  (`#!/bin/bash`) sits at the top.

```dockerfile
ENTRYPOINT ["/init.sh"]
```

- **Exec-form** `ENTRYPOINT` — square-bracket JSON-array syntax. This is
  non-negotiable per your own project notes (`exec mysqld_safe`/`exec php-fpm`
  as PID 1 is mandatory). Exec form means Docker runs `/init.sh` **directly** as
  the container's PID 1 process — no intermediate shell wrapping it.
- Compare to **shell form**: `ENTRYPOINT /init.sh` (no brackets) — this would
  actually launch `/bin/sh -c "/init.sh"`, meaning `/bin/sh` becomes PID 1, and
  your script becomes a *child* process of that shell. That breaks proper
  signal forwarding: when Docker sends `SIGTERM` to stop the container, it goes
  to PID 1 (the shell), and depending on the shell's signal handling, your
  actual script may never receive it cleanly, leading to the container hanging
  until Docker force-kills it with `SIGKILL` after the grace period. Exec form
  avoids this entire class of problem.

> Note: there's no `CMD` in this Dockerfile at all — everything the container
> does is fully determined by `ENTRYPOINT` alone. That's intentional and fine;
> `CMD` would only matter if you wanted a default set of *arguments* that could
> be overridden at `docker run` time, which isn't a requirement here.

---

## 3. `conf/www.conf`, Directive by Directive

This file configures a php-fpm **pool** — a pool is a named group of worker
processes, all running as a specific user, listening on a specific
socket/address, with specific scaling rules. `www` (from the `[www]` header) is
just the pool's name — could be anything, `www` is the conventional default.

```ini
[www]
```
- Defines the start of a pool configuration block named `www`. Everything below,
  until the next `[section]` header or end of file, belongs to this pool.

```ini
user = www-data
group = www-data
```
- These set the **Unix user/group that the actual PHP worker processes run
  as**, once php-fpm (started as root, or whoever launched it) forks off its
  worker pool. `www-data` is the conventional low-privilege system account that
  Debian's web-stack packages (nginx, apache, php-fpm) create by default
  specifically for this purpose — it owns no meaningful system resources, can't
  log in interactively, exists purely to run web-serving processes with minimal
  privilege.
- **This is directly relevant to the file-ownership/permission chain you were
  debugging on the Makefile side.** Whatever UID `www-data` resolves to inside
  *this* container is the UID that will actually attempt to read/write
  `/var/www/html` (the WordPress files, sitting on your named volume). If the
  host-side bind-mount directory backing that volume has permissions that don't
  allow this UID to write, WordPress will fail to install/update files with a
  permission error — exactly the same class of problem you diagnosed for
  MariaDB's `mysql` user, just with a different service and a different UID.

  **Defense-relevant follow-up you should verify yourself:** run `id www-data`
  inside a running WordPress container and note the UID/GID. Then check
  `ls -ln /home/anel-men/data/wordpress` on the host and confirm those numeric
  IDs actually line up, or that permissions are permissive enough regardless.

```ini
listen = 0.0.0.0:9000
```
- This is the single most important line for the whole NGINX↔WordPress
  relationship. `listen` tells php-fpm **how** to accept incoming FastCGI
  requests — here, as a **TCP socket** on port 9000, bound to `0.0.0.0` (all
  network interfaces inside the container).
- The alternative (and actually the Debian package's **default**) is a **Unix
  domain socket** — a special file on disk, e.g.
  `listen = /run/php/php8.2-fpm.sock`. A Unix socket only works when the client
  (NGINX) and server (php-fpm) share the same filesystem — i.e., same container.
  Since your architecture has NGINX and WordPress as **two separate
  containers**, they do not share a filesystem, so a Unix socket is physically
  impossible to use here. TCP over the Docker network (`0.0.0.0:9000`, reachable
  from NGINX as `wordpress:9000` — Docker's embedded DNS resolving the service
  name) is the only option that works across the container boundary.

```ini
listen.owner = www-data
listen.group = www-data
```
- These specifically govern **Unix socket file permissions** (who owns the
  socket file, if you were using one). Since you're using a TCP listener above,
  not a Unix socket, these two lines are **effectively inert/unused** in your
  current configuration — they only matter for the `listen = /path.sock` case.
  Worth knowing this so you don't misrepresent what they do if asked at defense.

```ini
pm = dynamic
```
- `pm` = **process manager** mode — controls how php-fpm scales its worker pool.
  `dynamic` means: start with a base number of workers, and grow/shrink that
  count within configured bounds based on real-time load. The alternatives are
  `static` (always exactly N workers, never more/fewer — simplest, but wastes
  resources under low load) and `ondemand` (spawns zero workers until the first
  request arrives, killing idle ones after a timeout — best for memory-starved
  environments, worst for cold-start latency). `dynamic` is a reasonable
  middle-ground default, appropriate for a project-scale deployment like this.

```ini
pm.max_children = 5
```
- The **hard ceiling** — php-fpm will never run more than 5 worker processes
  simultaneously under this pool, no matter how much traffic arrives. The 6th
  concurrent request queues and waits for a worker to free up, rather than
  spawning unbounded processes and potentially exhausting container memory.

```ini
pm.start_servers = 2
```
- How many workers are spawned immediately when php-fpm itself starts up
  (before any request has even arrived) — avoids the *ondemand* cold-start
  penalty for your first couple of requests.

```ini
pm.min_spare_servers = 1
pm.max_spare_servers = 3
```
- These two, together with `dynamic` mode, define the scaling band: php-fpm
  continuously monitors how many workers are sitting **idle** (not currently
  handling a request). If idle count drops below `min_spare_servers` (1), it
  spawns more workers (up to the `max_children` ceiling of 5). If idle count
  rises above `max_spare_servers` (3), it kills off the excess idle workers to
  free memory. This is the actual autoscaling logic — `max_children` is just
  the absolute cap that bounds it.

**Mental model for the whole pool config:** think of it like a small
restaurant's staffing policy — always have at least 2 cooks ready when the
kitchen opens (`start_servers`), never let idle cooks drop below 1
(`min_spare_servers`, or you'll be caught flat-footed by a sudden order), never
let more than 3 stand around idle (`max_spare_servers`, wasting payroll), and
never hire more than 5 total no matter how busy it gets (`max_children`, the
kitchen physically can't fit more).

---

## 4. `tools/init.sh`, Line by Line

```bash
#!/bin/bash
```
- The **shebang** line. Tells the kernel which interpreter to hand this script's
  contents to when executed directly (as opposed to running `bash init.sh`
  explicitly). Since `ENTRYPOINT ["/init.sh"]` is exec-form and invokes the file
  directly, this line is what makes that even work — the kernel reads these
  first two bytes (`#!`), sees `/bin/bash`, and re-execs the script through
  that interpreter automatically.

```bash
DB_PASSWORD=$(cat /run/secrets/db_password)
ADMIN_PASSWORD=$(cat /run/secrets/admin_password)
USER_PASS=$(cat /run/secrets/user_password)
```
- `/run/secrets/<name>` is **Docker/Compose secrets mechanism** — each secret
  declared under the service's `secrets:` key in `docker-compose.yml` gets
  mounted as a plain-text file at exactly this path inside the container, held
  in an in-memory (`tmpfs`-backed) filesystem, never written to the container's
  actual disk layer, never visible via `docker inspect` or a plaintext
  environment variable dump.
- `$(cat ...)` is shell **command substitution** — run `cat`, capture its
  stdout, assign that captured text to the variable. This is exactly how you
  pull a secret's file contents into a shell variable for use in later
  commands.
- **Why secrets and not plain `ENV` variables for passwords?** Environment
  variables set via `environment:` in Compose are visible in plaintext to
  anyone who runs `docker inspect <container>` or `docker exec <container> env`
  — a real, well-known attack surface. Secrets are specifically designed to
  avoid that exposure. This is exactly why your `DOMAIN_NAME` and `ADMIN_USER`
  (non-sensitive, just configuration values) legitimately use `environment:`
  further down in `wp core install`, while passwords route through `secrets:`
  instead.

```bash
if [ ! -f /var/www/html/wp-config.php ]; then
```
- The **first-run guard** — the exact same architectural pattern as MariaDB's
  `if [ ! -d "/var/lib/mysql/mysql" ]` check from your earlier work.
  `wp-config.php` is the file WordPress generates during setup, containing DB
  connection details. Its *presence* is used as the signal "has this volume
  already been initialized before?"
- `[ ! -f <path> ]` — test: **not** (`!`), file exists as a regular file (`-f`).
  True (branch taken) only when the file does **not** exist.
- **Why this guard matters, concretely:** this container's volume
  (`wordpress_data`) persists across container restarts and rebuilds — that's
  the entire point of using a named volume. Without this guard, every time the
  container restarts (crash, `docker compose restart`, VM reboot + `make`),
  `init.sh` would blindly re-run `wp core install` against an **already
  installed** WordPress site, likely erroring out or, worse, silently
  corrupting existing content/settings. The guard ensures install logic only
  executes exactly once, on a genuinely fresh, empty volume — every subsequent
  boot skips straight to just starting `php-fpm` against already-initialized
  data.

```bash
    wp core download --path=/var/www/html --allow-root
```
- Downloads WordPress core PHP source files themselves into the volume path.
- `--allow-root` — WP-CLI, by design, **refuses to run as the root user** by
  default (a safety measure against accidentally running WordPress-modifying
  commands with full system privilege on a shared host). Since your container's
  init script executes as root (no `USER` directive drops privilege before this
  point in the Dockerfile), you must explicitly override that safety check on
  every single `wp` invocation — hence its presence on all four commands below.

```bash
    wp config create --dbname=wordpress --dbuser=wpuser --dbpass="$DB_PASSWORD" --dbhost=mariadb --path=/var/www/html --allow-root
```
- Generates `wp-config.php` — the actual DB connection file WordPress reads on
  every request.
- `--dbhost=mariadb` — this is **Docker's embedded DNS** in action. `mariadb` is
  not an IP address; it's the **service name** as declared in
  `docker-compose.yml`. Because both containers share the same user-defined
  bridge network (your `inception` network), Docker's internal DNS resolver
  automatically resolves the hostname `mariadb` to that container's actual
  internal IP — no hardcoded IPs, no manual `/etc/hosts` entries, fully dynamic
  even if the container gets recreated with a new IP.
- `--dbuser=wpuser` — **this must exactly match** the username MariaDB actually
  granted access to (`'wpuser'@'%'`, per your own locked-in project notes about
  the earlier underscore bug). A mismatch here produces an authentication
  failure at connection time that can be maddening to trace if you don't
  immediately think to cross-check both sides.
- `$DB_PASSWORD` is double-quoted — correct practice, protects against
  word-splitting/glob-expansion if the password ever contained spaces or shell
  metacharacters.

```bash
    wp core install --path=/var/www/html --url=https://"$DOMAIN_NAME" --title="Inception" --admin_user="$ADMIN_USER" --admin_password="$ADMIN_PASSWORD" --admin_email="$ADMIN_USER"@student.42.fr --allow-root
```
- The actual site installation/setup step — creates the WordPress database
  schema (tables) inside the already-connected database, and creates the first
  (admin) user account.
- `--url=https://"$DOMAIN_NAME"` — per your own project notes, this **must**
  include the explicit `https://` scheme, or WordPress will generate broken
  internal links (defaulting to `http://` and causing mixed-content/redirect
  issues once you're actually serving over TLS via NGINX).
- `--admin_user="$ADMIN_USER"` — this is where the subject's constraint ("admin
  username must not contain the substring `admin`") is actually enforced — not
  by WordPress itself, but by whatever value you set for the `ADMIN_USER`
  environment variable in your `.env`/Compose config. WordPress doesn't
  validate this rule for you; **you** are responsible for choosing a compliant
  value (`anel-men`, per your notes) and passing it through correctly.
- `--admin_email` builds an email address by string-concatenating
  `"$ADMIN_USER"` with a literal `@student.42.fr` — notice there's no space or
  operator between the closing quote and `@student.42.fr`; that's normal shell
  string concatenation (adjacent quoted/unquoted strings just glue together).

```bash
    wp user create anas anaselmendili13@gmail.com --role=subscriber --user_pass="$USER_PASS"  --path=/var/www/html --allow-root
```
- Creates the **second required user** — subject mandates one admin +
  one non-admin (subscriber) account, specifically so the evaluator can log
  in as a low-privilege user and demonstrate commenting without admin rights.
  `--role=subscriber` is WordPress's lowest-privilege built-in role — can read
  and comment, cannot publish/edit content or access the admin dashboard's
  management screens.

```bash
fi
```
- Closes the `if` block. Execution continues here **regardless** of whether the
  guard branch ran or not — meaning the next line always executes on every
  container start.

```bash
exec php-fpm8.2 -F
```
- **This line is the entire reason PID 1 correctness matters**, and it's worth
  slowing down on.
- `exec` here is a **bash builtin**, not the Dockerfile `ENTRYPOINT` exec-form
  concept (same word, related idea, different mechanism) — it tells the
  currently running shell (`bash`, since this whole script is being interpreted
  by bash) to **replace itself entirely** with the `php-fpm8.2` process, rather
  than spawning `php-fpm8.2` as a *child* process and continuing to exist
  itself. After this line executes, there is no longer a bash process running
  at all inside this container — `php-fpm8.2` has taken over bash's exact PID.
- Since bash *was* PID 1 (because `ENTRYPOINT` invoked `/init.sh` directly in
  exec-form, and the shebang made bash interpret it), `exec` effectively hands
  the PID 1 slot over to `php-fpm8.2` itself. This is **exactly** the pattern
  your project notes flag as mandatory: *"Backgrounding a process in an
  ENTRYPOINT script and then exiting causes all children to die when PID 1
  exits."* If you'd written plain `php-fpm8.2 -F` **without** `exec`, bash
  would remain PID 1, php-fpm would be a child process, and when Docker sends
  `SIGTERM` to stop the container, bash (PID 1) receives it — but bash has no
  script logic to forward that signal to its child, so php-fpm never gets told
  to shut down cleanly, and Docker eventually has to `SIGKILL` the whole thing
  after the grace period times out. Using `exec` avoids this entirely by making
  php-fpm *be* PID 1, directly receiving and handling signals itself.
- `-F` = **foreground** mode — tells php-fpm not to daemonize/background
  itself (its default Unix-daemon behavior is to fork, detach from the
  controlling terminal, and exit the parent immediately). In a container, you
  never want that: if php-fpm daemonizes and its foreground launcher process
  exits, PID 1 exits, and Docker considers the entire container's job "done"
  and stops it — even though the actual daemon is technically still alive in
  the background for a brief moment before everything gets torn down. `-F`
  keeps it attached and running as the persistent foreground process that PID 1
  needs to be.

---

## 5. Cross-Cutting Issues Still Open (from earlier discussion)

These aren't bugs in the files above per se, but architectural loose ends
directly tied to this service that came up while reviewing the Compose file,
and should not be forgotten:

### 5.1 — `depends_on` timing gap

`nginx` currently depends on `wordpress` with `condition: service_started`,
which only confirms the container's PID 1 (`/init.sh`) has begun executing —
**not** that `wp core install` has finished, or that `php-fpm` is actually
listening on port 9000 yet. A `healthcheck` on the `wordpress` service
(checking that port 9000 accepts connections, or that `php-fpm`'s process is
alive) paired with `condition: service_healthy` on NGINX's side would close
this gap, mirroring exactly what you already correctly did for
`wordpress → mariadb`.

### 5.2 — File ownership across the volume boundary

`www-data`'s UID inside the container must be reconcilable with whatever
ownership/permissions exist on the host directory
(`/home/anel-men/data/wordpress`) backing the named volume — same class of
problem diagnosed for MariaDB's `mysql` user, not yet independently verified
for WordPress. Verify with `id www-data` inside the container and `ls -ln` on
the host path.

### 5.3 — `wordpress_data` mounted into **both** WordPress and NGINX

This is intentional and correct: NGINX needs read access to the same files
(WordPress's static assets — CSS, images, uploaded media) to serve them
**directly**, without proxying to php-fpm at all, while `.php` file requests
still get forwarded to `wordpress:9000` via `fastcgi_pass` for actual
execution. NGINX doesn't need the files to *execute* PHP (php-fpm does that,
reading from its own copy of the same volume) — it needs them to serve
**static content** efficiently, which is a job PHP execution should never be
involved in.

---

## 6. Oral Defense Questions — WordPress Section

Test yourself on these before moving on:

1. Why does this container run **php-fpm**, not the plain `php` CLI, and not
   Apache?
2. Trace a request for `https://anel-men.42.fr/index.php` from NGINX all the
   way to a response — which container touches it, in what order, over what
   protocol at each hop?
3. Trace a request for `https://anel-men.42.fr/wp-content/uploads/photo.jpg` —
   does WordPress/php-fpm get involved at all? Why or why not?
4. Why is `--dbhost=mariadb` a hostname and not an IP address — what resolves
   it, and what would break if you hardcoded an IP instead?
5. What happens on the *second* container start if the `if [ ! -f
   wp-config.php ]` guard were accidentally deleted from `init.sh`?
6. Why does every `wp` command need `--allow-root`, specifically — what
   safety mechanism is being overridden, and is that a security concern in
   this context?
7. Explain, precisely, the difference in outcome between `exec php-fpm8.2 -F`
   and plain `php-fpm8.2 -F` (no `exec`) at container shutdown time.
8. Why does `listen = 0.0.0.0:9000` have to be a TCP socket here, when the
   Debian package's own default is a Unix socket — what physical constraint
   forces this choice?
9. What's the actual difference between `pm.max_children` and
   `pm.max_spare_servers` — could a config with `max_spare_servers` higher
   than `max_children` even make logical sense?
10. Where does the "admin username must not contain `admin`" rule actually
    get enforced — inside WordPress's own validation, or is it entirely on
    you to guarantee via configuration?
