# NGINX Service — Line-by-Line Deep Dive

This document explains **every single line** of your `nginx` Dockerfile and
`nginx.conf`, covering the Linux internals, Docker internals, networking,
and security reasoning behind each choice. Use this as an oral-defense
reference — you should be able to justify every line without looking at notes.

---

## Part 1 — The Dockerfile

```dockerfile
FROM debian:bookworm
```

### What this does
Pulls (or reuses a locally cached) `debian:bookworm` image and uses it as the
**base layer** for your image. Every instruction after this builds a new
layer on top of this filesystem snapshot.

### Why `debian:bookworm` specifically
- The subject requires the **penultimate stable version** of Alpine or
  Debian. Bookworm (Debian 12) is that version at the time you built this
  (Debian 13 "trixie" being newer/testing-era at various points, so bookworm
  is the safe "penultimate stable" pick — you must verify this is still true
  at defense time by checking `https://www.debian.org/releases/`).
- Using a **named, versioned tag** (`bookworm`) instead of `latest` is
  mandatory: `latest` is a floating tag that could silently point to a
  different major version tomorrow, breaking reproducibility. Infrastructure
  as Code means "given this Dockerfile, I get the *same* result every time."
  `latest` violates that guarantee.

### What's actually inside this base image
`debian:bookworm` is **not** a full OS with a kernel. It's a minimal
userland: a filesystem tree (`/bin`, `/etc`, `/usr`, `/var`, etc.), `dpkg`/`apt`
package manager, and core utilities (`bash`, `coreutils`, `libc`). There is
**no kernel inside the image** — the container will share the host machine's
Linux kernel via kernel namespaces and cgroups (see Linux Internals below).
This is the fundamental reason containers are lightweight compared to VMs.

### Linux internals note: why no kernel is needed
A container is just an **isolated process** on the host. The Linux kernel
supports:
- **namespaces** (pid, net, mnt, uts, ipc, user) → isolation of what the
  process can *see*
- **cgroups** → limits on what the process can *use* (CPU, RAM, I/O)

`docker run` doesn't boot a new kernel; it asks the host kernel to create a
new process with a fresh set of namespaces, then `chroot`/`pivot_root`s that
process into the unpacked `debian:bookworm` filesystem. That's the entire
"magic."

---

```dockerfile
RUN apt-get update && apt-get install -y nginx openssl && mkdir -p /etc/nginx/ssl/ &&\
    openssl req -x509 -newkey rsa:2048 -keyout         \
    /etc/nginx/ssl/nginx.key -out /etc/nginx/ssl/nginx.crt -days 365 \
    -nodes -subj "/C=MA/ST=Khouribga/L=Khouribga/O=42/CN=anel-men.42.fr"
```

This is one giant `RUN` instruction, chained with `&&`. Let's break it into
its logical pieces.

### Why everything is in ONE `RUN` instruction

Each `RUN` creates a **new image layer** (a new diff on the union
filesystem — see your `docker-image-notes.md`). If you split this into:

```dockerfile
RUN apt-get update
RUN apt-get install -y nginx openssl
```

you would create a layer containing the *downloaded APT package index*
(often 20-40MB) that is **permanently baked into the image**, even though
you never need that index again after installing packages. Worse, if you
rebuild later and only the `install` line changes, Docker's build cache
might reuse an old, **stale** `apt-get update` layer, causing you to install
outdated/broken package versions. This is exactly the *"apt-get update &&
apt-get install must be one RUN"* rule from your notes — it's not a style
preference, it's avoiding a real, reproducibility-breaking bug class.

### `apt-get update`
Contacts the Debian package repositories configured in
`/etc/apt/sources.list` and downloads the **index** of available packages
(names, versions, checksums, which mirror-URL to fetch each `.deb` from).
It does **not** install anything yet — think of it as refreshing a
catalogue before you shop.

### `apt-get install -y nginx openssl`
- `install nginx` — pulls down the NGINX `.deb` package (and its
  dependencies) and unpacks it into the filesystem: binaries under
  `/usr/sbin/nginx`, default configs under `/etc/nginx/`, systemd unit files
  (irrelevant here — no systemd/PID1 init running in the container),
  and a default `www-data` user/group created for privilege dropping.
- `install openssl` — installs the OpenSSL CLI and libraries. You need the
  `openssl` **binary** at build time to generate your self-signed
  certificate (see below). NGINX itself is linked against
  `libssl`/`libcrypto` already (pulled in as a dependency of the `nginx`
  package), so `openssl` here is really "give me the `openssl req` command."
- `-y` — auto-confirms the "Do you want to continue? [Y/n]" prompt. Without
  it, `apt-get` would hang forever waiting for interactive input that can
  never arrive during a non-interactive `docker build`.

### `mkdir -p /etc/nginx/ssl/`
Creates the directory that will hold your certificate and private key.
`-p` means "create parent directories as needed, and don't error if it
already exists" — defensive/idempotent scripting habit.

### The `openssl req` command — full breakdown

```
openssl req -x509 -newkey rsa:2048 \
  -keyout /etc/nginx/ssl/nginx.key \
  -out /etc/nginx/ssl/nginx.crt \
  -days 365 \
  -nodes \
  -subj "/C=MA/ST=Khouribga/L=Khouribga/O=42/CN=anel-men.42.fr"
```

| Flag | Meaning |
|---|---|
| `req` | Invoke OpenSSL's **certificate request** subcommand — normally used to create a CSR (Certificate Signing Request) to send to a real Certificate Authority. |
| `-x509` | Instead of producing a CSR, output a **self-signed X.509 certificate** directly. X.509 is the standard format for public-key certificates (used everywhere: HTTPS, email, VPNs). This flag says "skip the CA step, sign it yourself." |
| `-newkey rsa:2048` | Generate a **brand-new RSA key pair** with a 2048-bit modulus. RSA is an asymmetric algorithm: a mathematically-linked public/private key pair, where data encrypted with one can only be decrypted with the other. 2048 bits is the current minimum safe size (1024-bit RSA is considered breakable with enough resources). |
| `-keyout /etc/nginx/ssl/nginx.key` | Where to write the generated **private key**. This file must never leave the server and must never be committed to Git — it's the secret that proves "I am the legitimate owner of this certificate." |
| `-out /etc/nginx/ssl/nginx.crt` | Where to write the resulting **public certificate**. This is what gets sent to browsers/clients during the TLS handshake. |
| `-days 365` | Certificate validity period — expires 365 days after generation. After that, browsers will reject it as expired. |
| `-nodes` | "**No DES**" — do **not** encrypt the private key with a passphrase. If you omitted this, NGINX would need a human to type a password into a terminal every time it starts (impossible for an unattended container that must boot with `docker compose up`). This is a deliberate, understood trade-off: the key file's *filesystem* permissions become the only protection, not a passphrase. |
| `-subj "/C=MA/ST=Khouribga/L=Khouribga/O=42/CN=anel-men.42.fr"` | Supplies the certificate's **Distinguished Name (DN)** fields non-interactively (without `-subj`, `openssl req` would prompt you interactively for each field — again impossible during an unattended `docker build`). |

### Breaking down the `-subj` fields
- `C=MA` — Country (Morocco)
- `ST=Khouribga` — State/Province
- `L=Khouribga` — Locality/City
- `O=42` — Organization
- `CN=anel-men.42.fr` — **Common Name**: this is the most important field.
  Modern browsers/clients validate that the domain name you're connecting to
  (`anel-men.42.fr`) matches the certificate's CN (or, more correctly per
  modern standards, a Subject Alternative Name — SANs are the modern
  replacement for relying on CN, but for this project's self-signed,
  single-domain use case, CN-only is accepted).

### Why self-signed instead of a real CA-issued cert
A real CA (Let's Encrypt, DigiCert, etc.) cryptographically signs your
certificate with **their** private key, and browsers trust CAs because their
public keys are pre-installed in the OS/browser's trust store. `anel-men.42.fr`
is not a real, publicly-resolvable domain (it resolves to `127.0.0.1` via
`/etc/hosts` or similar), so no real CA would ever issue a certificate for
it — they require you to prove domain ownership via DNS or HTTP challenges.
Self-signing means **you** act as your own CA: you generate the key pair and
sign the certificate with your *own* private key. The browser has no reason
to trust your signature, hence the "Your connection is not private" warning
— which is expected and explicitly permitted by the subject.

### TLS handshake — where this certificate gets used (mental model)

```
Client (browser)                          NGINX Server
      |                                        |
      |------- ClientHello (TLS ver, ------->  |
      |         cipher suites, SNI)            |
      |                                        |
      |<------ ServerHello -------------------|
      |<------ Certificate (nginx.crt) --------|
      |<------ ServerKeyExchange --------------|
      |<------ ServerHelloDone ----------------|
      |                                        |
      | (browser checks cert validity,         |
      |  cert chain, CN/SAN match,              |
      |  expiration — fails here for            |
      |  self-signed unless user overrides)     |
      |                                        |
      |------- ClientKeyExchange ------------->|
      |------- ChangeCipherSpec -------------->|
      |------- Finished ---------------------->|
      |<------ ChangeCipherSpec ---------------|
      |<------ Finished ------------------------|
      |                                        |
      |======= Encrypted Application Data =====|
```

The **private key** (`nginx.key`) is what NGINX uses to prove it actually
owns the certificate it just handed over (via the key-exchange /
signature step) without ever transmitting the private key itself.

### Security implications of generating the cert at *build time*
Every image built from this Dockerfile bakes in the **same** private key
(unless you rebuild). This means:
- If someone gets a copy of your image, they get your private key.
- This is acceptable for a 42-evaluation self-signed lab certificate but
  is **not** how production systems work — production TLS certs/keys are
  typically injected at *runtime* via Docker secrets or a volume, never
  baked into a shareable image layer. Be ready to explain this trade-off
  at defense: *"In production I would mount the cert/key via a Docker
  secret rather than generate it in the image, so I could rotate it
  without rebuilding, and so it's not embedded in a distributable image
  layer."*

---

```dockerfile
COPY conf/nginx.conf /etc/nginx/nginx.conf
```

Copies your custom config file from the **build context** (the `conf/`
directory next to your Dockerfile, on your host machine) into the image at
`/etc/nginx/nginx.conf`, **overwriting** the default config that the `nginx`
Debian package installed there.

- This is a build-time, static copy — baked into the image layer. If you
  edit `conf/nginx.conf` on the host afterward, you must rebuild the image
  for the change to take effect (unless you were bind-mounting it instead,
  which is a different, more dev-friendly approach not used here).
- Why replace the *entire* file instead of dropping a file into
  `/etc/nginx/conf.d/`? Because the default `nginx.conf` normally does
  `include /etc/nginx/conf.d/*.conf;` inside its `http {}` block — replacing
  the whole file is simpler for a single-purpose container and keeps
  everything in one auditable place, at the cost of losing Debian's default
  boilerplate (logging formats, gzip settings, etc. — acceptable for this
  minimal project).

---

```dockerfile
CMD ["nginx", "-g", "daemon off;"]
```

### Exec form vs shell form
This is **exec form** (JSON array), not shell form (`CMD nginx -g "daemon off;"`).
Exec form runs the binary **directly as PID 1** inside the container, with
no intermediate `/bin/sh -c` wrapper process. This matters enormously:

### Why this matters: PID 1 and signal handling
- In a container, whatever process starts as **PID 1** has special
  responsibilities in Linux: it's the only process that does **not** get
  default signal handlers installed by the kernel — it must explicitly
  handle signals like `SIGTERM` (sent by `docker stop`) itself, or it will
  ignore them and Docker will have to wait out the grace period and send
  `SIGKILL`.
- If you had used **shell form** (`CMD nginx -g "daemon off;"`), Docker
  would run `/bin/sh -c "nginx -g 'daemon off;'"`. Now `/bin/sh` is PID 1,
  and the actual `nginx` process is a **child** of the shell. `docker stop`
  sends `SIGTERM` to PID 1 (the shell), and `/bin/sh` typically does **not**
  forward that signal to its children by default — resulting in nginx never
  receiving the shutdown signal, hanging for the full 10-second grace
  period, then getting hard-killed. Exec form avoids this whole class of
  bug by making `nginx` itself PID 1, receiving signals directly.

### `-g "daemon off;"` — why this flag is mandatory
NGINX, by default, **daemonizes**: the process forks into the background
and the foreground process that started it exits immediately. In a normal
Linux server this is fine — a background daemon plus an init system
(systemd) supervises it. But inside a container, if the foreground process
(PID 1) exits, **the entire container exits** — Docker doesn't know or care
that a background child is still running. `daemon off;` tells NGINX
"stay in the foreground; don't fork away." This keeps PID 1 alive for as
long as NGINX is meant to be running, which is exactly what Docker needs to
consider the container "up."

### Correction-sheet relevance
This directly satisfies the evaluation rule: *"If you see 'tail -f' or any
command run in background in any of them in the ENTRYPOINT section, the
evaluation ends now."* Running nginx in the foreground (not backgrounded,
not combined with `bash`/`sh` wrappers, not paired with a `sleep infinity`)
is precisely why this line is correct and defensible.

---

## Part 2 — nginx.conf

```nginx
events {}
```

### What `events` is
NGINX's configuration is split into **contexts** (blocks), each governing a
different layer of behavior. `events {}` is a **mandatory top-level
context** that configures how NGINX's worker processes handle
connections at the OS level — e.g., `worker_connections` (max simultaneous
connections per worker), which event-notification mechanism to use
(`epoll` on Linux — the kernel API for efficiently watching thousands of
file descriptors for readiness, vastly more scalable than old-style
`select()`/`poll()`).

### Why it's empty here
You're accepting NGINX's compiled-in defaults (typically
`worker_connections 512;` or `1024;`). For a 42-evaluation-scale
deployment (a handful of concurrent evaluators hitting the site), the
defaults are more than sufficient — you don't need to tune this. The block
still must be **present and syntactically valid** (even empty) because
NGINX's config parser requires the `events {}` context to exist; omitting
it entirely is a hard config error.

---

```nginx
http {
    server {
        ...
    }
}
```

### The `http` context
Everything related to serving HTTP/HTTPS traffic lives inside this block:
MIME type handling, logging, and — critically for you — one or more
`server` blocks. You could have multiple `server {}` blocks inside one
`http {}` to host multiple virtual hosts/domains from a single NGINX
instance (not needed here — you have exactly one).

### The `server` context — the mental model
Think of a `server {}` block as **one virtual web server** bound to a
specific `listen` address/port combination, that responds to requests
matching a specific `server_name` (like Apache's `VirtualHost`). NGINX can
run many virtual servers on the same physical process, routing incoming
requests to the right block based on the `Host:` header (or SNI, for TLS)
and the port the connection arrived on.

---

```nginx
listen 443 ssl;
```

- `listen 443` — bind this virtual server to TCP port 443, the IANA-assigned
  standard port for HTTPS.
- `ssl` — tells NGINX that connections on this socket are expected to begin
  with a **TLS handshake** before any HTTP data is exchanged; NGINX will
  terminate TLS here (decrypt incoming traffic, encrypt outgoing traffic)
  using the certificate/key configured below.

### Why **only** 443, and never port 80
The subject explicitly mandates: *"Ensure that NGINX can be accessed by
port 443 only"* and the correction sheet explicitly tests: *"Try to access
the service via http (port 80) and verify that you cannot connect."* You
deliberately have **no** `listen 80;` server block anywhere in this
config — there is nothing listening on port 80 at all, so a connection
attempt to port 80 doesn't get an HTTP redirect (which would still count as
"accessible"), it gets a flat-out **connection refused**. This is
correct and intentional: no fallback plaintext listener exists.

### Docker Compose relevance (context you should already have configured)
This `listen 443` only matters inside the container's own network
namespace unless the `docker-compose.yml` also **publishes** port 443 to
the host (`ports: - "443:443"`) — otherwise nothing outside the `inception`
Docker network could reach it at all, satisfying "NGINX as the sole
entrypoint."

---

```nginx
server_name anel-men.42.fr;
```

Tells this `server {}` block to handle requests whose `Host:` header (or,
for TLS, the **SNI** — Server Name Indication, sent unencrypted during the
`ClientHello` before the handshake completes) matches
`anel-men.42.fr`. Since you only have one `server {}` block, this is mostly
documentation/correctness rather than functioning as a router between
multiple virtual hosts — but it's still required for the TLS handshake's
SNI-based certificate selection to be meaningful and for HTTP/1.1's
mandatory `Host:` header semantics to resolve correctly.

---

```nginx
ssl_certificate      /etc/nginx/ssl/nginx.crt;
ssl_certificate_key  /etc/nginx/ssl/nginx.key;
```

Points NGINX at the certificate/private-key pair generated during the
Docker build (Part 1 above). During the TLS handshake, NGINX sends the
`.crt` file's contents to the connecting client as the `Certificate`
handshake message, and uses the `.key` file internally (never transmitted)
to complete the key exchange / prove ownership of the certificate's public
key.

### Security note
File permissions on `nginx.key` matter — in production you'd typically
`chmod 400` (or ideally never bake it into the image at all — inject as a
Docker secret at runtime, mounted read-only). For this project, since the
whole image is self-contained and only you control the build, it's an
accepted simplification, but you should be ready to name this trade-off
explicitly in your defense.

---

```nginx
ssl_protocols        TLSv1.2 TLSv1.3;
```

Restricts NGINX to **only** negotiate TLS 1.2 or TLS 1.3 during the
handshake — it will refuse to negotiate SSLv3, TLS 1.0, or TLS 1.1.

### Why this exact line is mandatory for the subject
The correction sheet states: *"The use of a TLS v1.2/v1.3 certificate is
mandatory and must be demonstrated."* Older protocol versions (SSLv2,
SSLv3, TLS 1.0, TLS 1.1) have known cryptographic weaknesses (e.g., POODLE
for SSLv3, BEAST for TLS 1.0) and are considered deprecated/insecure by
modern standards (PCI-DSS and browser vendors have all dropped support).
By explicitly whitelisting only 1.2/1.3, you guarantee NGINX will reject a
handshake attempt that tries to downgrade to a weaker protocol — this is
literally how you'd demonstrate compliance to the evaluator: they might
run something like `openssl s_client -connect anel-men.42.fr:443 -tls1`
and expect it to **fail**, then `-tls1_2` and expect it to **succeed**.

---

```nginx
root /var/www/html;
index index.php;
```

- `root /var/www/html;` — sets the **filesystem base directory** NGINX uses
  to resolve any request URI into a file path. A request for `/wp-login.php`
  becomes, on disk, `/var/www/html/wp-login.php`.
- `index index.php;` — when a request maps to a **directory** (e.g., `/` or
  `/blog/`) rather than a specific file, NGINX appends this filename and
  tries to serve/pass `index.php` from that directory instead of returning
  a directory listing or a 403.

### Why this path specifically
`/var/www/html` is where your WordPress `init.sh` places the WordPress
install (`wp core install --path=/var/www/html`). Critically, this
directory is a **shared Docker volume** between the `nginx` and
`wordpress` containers — NGINX doesn't execute PHP itself, but it *does*
need to see the same file tree WordPress writes to, so `try_files` below
can check for file existence before deciding to hand the request to PHP.

---

```nginx
location / {
    try_files $uri $uri/ /index.php$is_args$args;
}
```

### `location /` context
Matches **every** request that doesn't match a more specific `location`
block first (NGINX picks the most specific matching `location` — the
regex `location ~ \.php$` below takes priority for `.php` requests due to
regex locations generally being evaluated with higher precedence than
prefix locations for matching URIs, and NGINX's matching algorithm
specifically prioritizes exact/regex matches for `.php$` over the generic
prefix `/`).

### `try_files` — the WordPress "pretty permalinks" mechanism
`try_files` checks a list of candidates **in order** and serves/internally
redirects to the **first one that exists** on disk:

1. `$uri` — try the literal requested path as a **file**
   (e.g., `/wp-content/uploads/photo.jpg` → serve that static file
   directly, no PHP involved).
2. `$uri/` — try it as a **directory** (append the `index` directive's
   value — `index.php` — internally).
3. `/index.php$is_args$args` — the **fallback**: if nothing above
   existed on disk (this is the case for WordPress's "pretty URL" routes
   like `/2024/07/my-post/`, which are not real files/directories), pass
   the request to `index.php`, forwarding any query string.

### `$is_args$args` explained
- `$args` — the raw query string of the original request (everything after
  `?`), e.g., `page=2`.
- `$is_args` — an NGINX built-in variable that evaluates to `?` if `$args`
  is non-empty, or empty string if there's no query string at all. This
  avoids constructing a malformed URL like `/index.php?` (trailing `?`
  with nothing after it) when there was no query string to begin with.

### Why this is necessary — mental model
WordPress implements its own internal router *inside PHP* (its "rewrite"
system). It needs **every** non-existent-file URL funneled into
`index.php`, which then inspects `$_SERVER['REQUEST_URI']` and decides
what post/page/category to render. Without `try_files` doing this fallback,
NGINX would just return a flat `404 Not Found` for any pretty-permalink URL,
because literally no file named `/var/www/html/2024/07/my-post/` exists on
disk.

---

```nginx
location ~ \.php$ {
    fastcgi_pass wordpress:9000;
    fastcgi_index index.php;
    fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
    include fastcgi_params;
}
```

### `location ~ \.php$`
`~` starts a **case-sensitive regular expression** location match.
`\.php$` matches any URI ending literally in `.php` (the `\.` escapes the
dot so it means a literal period, not "any character"; `$` anchors to end
of string). This block is what actually hands PHP execution off to the
WordPress container.

### Why NGINX doesn't run PHP itself
NGINX is a general-purpose **web/reverse-proxy server** — it deliberately
has no built-in scripting-language interpreter (unlike, historically,
Apache with `mod_php` embedding the PHP interpreter directly inside the
web server's own process). This separation-of-concerns is exactly why the
subject *requires two separate containers*: NGINX only handles
HTTP(S)/TLS/static-file-serving, and a **separate PHP process manager**
(`php-fpm`, running inside the `wordpress` container) actually executes
`.php` files.

### FastCGI — the protocol connecting them (theory)
**CGI** (Common Gateway Interface) was the original standard (1990s) for a
web server to hand off a request to an external program and get back a
response, but it was slow — it **forked a brand-new process per request**.
**FastCGI** improves this: a **long-running pool of worker processes**
(`php-fpm`, the "FastCGI Process Manager") sits waiting for requests over a
persistent connection (a Unix socket or, as here, a **TCP socket**), and
the web server (NGINX) speaks the FastCGI binary protocol to hand off
requests without the overhead of spawning a new process every time.

### `fastcgi_pass wordpress:9000;`
- `wordpress` is **not** an IP address — it's the **Docker Compose service
  name**. Because both containers are attached to the same user-defined
  bridge network (`inception`), Docker's embedded DNS server resolves the
  hostname `wordpress` to that container's internal IP address
  automatically — this is exactly the "cross-container networking" /
  "embedded DNS name resolution" mechanism from your networking notes.
  User-defined bridge networks are required for this — the *default*
  bridge network does **not** support automatic name-based DNS resolution.
- `:9000` — the TCP port your `wordpress` container's `php-fpm` pool is
  configured to `listen = 0.0.0.0:9000` on (per your own memory/notes).
  This must be `0.0.0.0` (all interfaces), **not** `127.0.0.1`, because
  `127.0.0.1` inside the `wordpress` container only accepts connections
  *from that same container* — but the connection is arriving from a
  **different container** (`nginx`), which is, from `wordpress`'s
  perspective, a remote host on the Docker bridge network.
- Why **TCP**, not a **Unix socket**: a Unix socket is a special file on
  the filesystem — but NGINX and php-fpm run in **separate containers**,
  each with its own **isolated mount namespace** (recall: containers don't
  share a filesystem by default). NGINX literally cannot reach a socket
  file that only exists inside `wordpress`'s private filesystem unless you
  went out of your way to share it via a volume — using a TCP socket over
  the shared Docker network sidesteps this entirely and is the standard
  approach for cross-container FastCGI.

### `fastcgi_index index.php;`
The FastCGI-context equivalent of the earlier `index` directive: if the
request URI ends in `/` and reaches this PHP location block, use
`index.php` as the default script name.

### `fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;`
This is arguably the single most important — and most commonly
misconfigured — line in the entire file.

- `fastcgi_param` sets a **FastCGI environment variable** that gets sent
  along with the request to php-fpm (analogous to how CGI/FastCGI passes
  things like `REQUEST_METHOD`, `QUERY_STRING`, etc. as environment-style
  key/value parameters instead of HTTP headers).
- `SCRIPT_FILENAME` is the parameter **php-fpm specifically requires** to
  know the **absolute filesystem path** of the `.php` file it should
  execute. php-fpm doesn't parse URLs — it just receives "run this exact
  file path" and executes it.
- `$document_root` — resolves to the `root` directive's value in this
  context: `/var/www/html`.
- `$fastcgi_script_name` — resolves to the URI path (e.g.,
  `/wp-login.php`).
- Concatenated: `/var/www/html` + `/wp-login.php` =
  `/var/www/html/wp-login.php` — the exact absolute path php-fpm will
  `stat()` and execute.

### Critical shared-filesystem requirement
For `SCRIPT_FILENAME` to resolve to a **valid, readable file**, the
`wordpress` container's php-fpm process must see the **exact same path**
(`/var/www/html/wp-login.php`) on **its own filesystem**. This is why the
`wordpress` named volume is mounted at the **same mount point**
(`/var/www/html`) in **both** the `nginx` and `wordpress` containers —
without that shared volume, NGINX would tell php-fpm "run
`/var/www/html/wp-login.php`" and php-fpm would find nothing there,
returning a `File not found.` FastCGI error even though the request
*looks* completely correct in NGINX's own logs.

### `include fastcgi_params;`
Pulls in a stock configuration file (`/etc/nginx/fastcgi_params`,
installed by the `nginx` Debian package) that sets a whole batch of other
standard FastCGI parameters you didn't want to hand-write one by one, e.g.:

```
fastcgi_param  QUERY_STRING       $query_string;
fastcgi_param  REQUEST_METHOD     $request_method;
fastcgi_param  CONTENT_TYPE       $content_type;
fastcgi_param  CONTENT_LENGTH     $content_length;
fastcgi_param  REQUEST_URI        $request_uri;
fastcgi_param  DOCUMENT_URI       $document_uri;
fastcgi_param  DOCUMENT_ROOT      $document_root;
fastcgi_param  SERVER_PROTOCOL    $server_protocol;
fastcgi_param  REMOTE_ADDR        $remote_addr;
fastcgi_param  REMOTE_PORT        $remote_port;
fastcgi_param  SERVER_ADDR        $server_addr;
fastcgi_param  SERVER_PORT        $server_port;
fastcgi_param  SERVER_NAME        $server_name;
...
```

PHP/WordPress relies on many of these (`$_SERVER['REQUEST_URI']`,
`$_SERVER['QUERY_STRING']`, etc.) internally for its own routing and
permalink logic — omitting this `include` would make WordPress function
very strangely or break entirely, even though `SCRIPT_FILENAME` alone
"looks like enough."

---

## Part 3 — Full Request Flow (End to End)

```
Browser                     Host OS (port 443            nginx container         wordpress container       mariadb container
                             published from compose)

GET https://anel-men.42.fr/
     |
     |--TCP SYN + TLS ClientHello------------------------>|
     |                                                     |
     |         (TLS handshake using nginx.crt/nginx.key,
     |          restricted to TLSv1.2/TLSv1.3) 
     |                                                     |
     |<--Encrypted HTTP response channel established------|
     |
     |--GET / (over TLS)---------------------------------->|
     |                                                     | location / block
     |                                                     | try_files: no file
     |                                                     | "/" or "/index.html" exists
     |                                                     | -> falls to /index.php
     |                                                     |
     |                                                     | matches location ~ \.php$
     |                                                     | builds SCRIPT_FILENAME =
     |                                                     | /var/www/html/index.php
     |                                                     |
     |                                                     |--FastCGI request over
     |                                                     |  TCP:9000-------------------->|
     |                                                     |                                | php-fpm worker executes
     |                                                     |                                | /var/www/html/index.php
     |                                                     |                                | WordPress boots, needs DB
     |                                                     |                                |
     |                                                     |                                |--MySQL protocol,
     |                                                     |                                |  TCP:3306------------->|
     |                                                     |                                |                        | MariaDB queries
     |                                                     |                                |<--rows------------------|
     |                                                     |                                |
     |                                                     |                                | PHP renders final HTML
     |                                                     |<--FastCGI response (HTML)-----|
     |                                                     |
     |<--HTTP 200 + rendered HTML (encrypted over TLS)-----|
```

Every hop above (`nginx` → `wordpress`, `wordpress` → `mariadb`) happens
over the **user-defined `inception` bridge network**, resolved by
**Docker's embedded DNS** using the service names as hostnames — no IP
addresses hardcoded anywhere.

---

## Part 4 — Common Mistakes (and why they happen)

| Mistake | Symptom | Root Cause |
|---|---|---|
| `fastcgi_pass 127.0.0.1:9000;` | `502 Bad Gateway` | php-fpm isn't running inside the `nginx` container (it's in a different container) — `127.0.0.1` inside `nginx` never reaches `wordpress`. |
| `listen 80;` block added "just to test" | Evaluation fails instantly | Subject requires 443-only; correction sheet explicitly tests port 80 is unreachable. |
| Forgetting the shared volume mount for `/var/www/html` on the nginx side | `File not found.` in php-fpm logs despite NGINX logging 200 in access... actually usually a 404/502 | `SCRIPT_FILENAME` points to a path that doesn't exist in the `wordpress` container's filesystem because the volume isn't mounted there too. |
| `CMD nginx -g "daemon off;"` (shell form) | `docker stop` hangs the full grace period every time | Shell wraps nginx as a child process; SIGTERM isn't forwarded, PID 1 is `/bin/sh`. |
| Omitting `-nodes` on `openssl req` | Container never finishes starting; hangs at boot waiting for a passphrase prompt that will never come | Encrypted private key requires interactive password entry nginx can't provide unattended. |
| Using `FROM nginx:latest` (official image) instead of building your own | Evaluation fails instantly | Subject forbids ready-made service images from Docker Hub — you must write your own Dockerfile from a base OS image. |
| `ssl_protocols TLSv1 TLSv1.1 TLSv1.2 TLSv1.3;` | Technically works but fails "TLS 1.2/1.3 mandatory" compliance check if evaluator probes for old protocol support | Leaving deprecated protocols enabled defeats the purpose of specifying a minimum. |

---

## Part 5 — Oral Defense Questions (Self-Test)

Try answering these **out loud, without looking at this document**, then
check yourself:

1. Why is there no kernel inside the `debian:bookworm` base image, and how
   does the container still run Linux processes?
2. Walk through exactly what happens, byte by byte, from the moment a
   browser sends `GET / HTTP/1.1` over your TLS connection to the moment
   HTML appears on screen.
3. Why must `apt-get update` and `apt-get install` be in the same `RUN`
   layer?
4. What is the difference between a CSR and what `-x509` produces?
5. Why is `-nodes` required for an unattended container boot?
6. What specifically would happen (in terms of Linux signals and process
   trees) if you used shell-form `CMD` instead of exec-form?
7. Why does `listen 443 ssl;` alone not make the site reachable from your
   laptop's browser — what else has to be true in `docker-compose.yml`?
8. Explain the difference between `location /` and `location ~ \.php$`
   matching precedence, and why `try_files` is necessary for WordPress
   specifically.
9. Why is `SCRIPT_FILENAME` built from `$document_root` + `$fastcgi_script_name`
   rather than hardcoded, and what breaks if the `wordpress` container
   doesn't mount the same volume at the same path?
10. Why can't NGINX use a Unix socket to talk to php-fpm in this
    architecture, and what change would make a Unix socket possible?
11. What's the security trade-off of generating the TLS key at Docker build
    time versus injecting it via a Docker secret at runtime?
12. Precisely how would you, live in front of an evaluator, prove that
    TLSv1.2/1.3 is enforced and older protocols are rejected?

---

*This document was generated as a companion reference to your Inception
`nginx` service. Keep it alongside `wordpress-deep-dive.md`,
`docker-networking-master-notes.md`, and `docker-volumes-master-notes.md`.*
