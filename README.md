*This project has been created as part of the 42 curriculum by anel-men.*

# Inception

## Description

A WordPress site that runs in three Docker containers: NGINX, WordPress and MariaDB. I wrote the Dockerfile for each one, starting from plain Debian, and one `make` starts everything.

<picture><source media="(prefers-color-scheme: dark)" srcset="assets/stack-dark.svg"><img src="assets/stack-light.svg" width="100%" alt="mariadb, wordpress and nginx start one after the other. A request from the browser goes through nginx and wordpress to mariadb, and the page comes back."></picture>

The database starts first, and WordPress waits until it is healthy. NGINX is the only door from outside. A request goes through it to WordPress, WordPress asks the database, and the page comes back.

## Instructions

You need Linux with Docker, Docker Compose, `make` and `sudo`.

**1. Get the code**

```sh
git clone https://github.com/Mr-Crazy8/Inception.git
cd Inception
```

**2. Write the settings** in a new file, `srcs/.env`:

```sh
DOMAIN_NAME=anel-men.42.fr
ADMIN_USER=anel-men
DATABASE_USER=wpuser
DATABASE_NAME=wordpress
```

Keep `wpuser` and `wordpress` as they are, because the WordPress script uses these names.

**3. Make the passwords.** This writes four random ones:

```sh
mkdir -p srcs/secrets
for name in db_root_password db_password admin_password user_password; do
  openssl rand -hex 16 > srcs/secrets/$name.txt
done
```

Never commit `srcs/.env` or `srcs/secrets`.

**4. Point the address to your computer**

```sh
echo "127.0.0.1 anel-men.42.fr" | sudo tee -a /etc/hosts
```

**5. Start it**

```sh
make
```

Open `https://anel-men.42.fr`. The browser shows a warning because the certificate is self-signed, so accept it to continue. To log in, go to `/wp-admin` with the name in `ADMIN_USER` and the password in `admin_password.txt`.

| Command | What it does |
| :-- | :-- |
| `make` | Build the images and start everything |
| `make stop` | Stop the containers |
| `make start` | Start them again |
| `make down` | Remove the containers |
| `make clean` | Remove the containers, images and volumes |

The site and the database are saved in `/home/anel-men/data`, so they are still there after all of these commands.

## Project description

| Container | What it does |
| :-- | :-- |
| `nginx` | Receives HTTPS on port 443, with TLS 1.2 or 1.3 only |
| `wordpress` | Runs the site with PHP-FPM, on port 9000 inside the network |
| `mariadb` | Keeps the posts and users, on port 3306 inside the network |

The first time, a script in the `wordpress` container downloads WordPress, connects it to the database and creates two users. The `mariadb` one creates the database. After that, both scripts see that the work is done and skip it.

```text
srcs/
├── docker-compose.yml      the three services, the network, the volumes and the secrets
└── requirements/
    ├── mariadb/            Dockerfile, config and first-start script
    ├── nginx/              Dockerfile and config
    └── wordpress/          Dockerfile, config and first-start script
```

### Why it is built this way

**VM vs Docker** — A VM virtualizes hardware: a hypervisor boots a full
guest OS (own kernel, own init) per VM. A container virtualizes the OS
instead: all containers share the host's kernel, isolated via namespaces
and cgroups. Result: containers start almost instantly and use a
fraction of the resources of a VM, at the cost of a weaker isolation
boundary (shared kernel vs. hypervisor-enforced separation). For three
services rebuilt constantly during dev, that trade-off favors Docker.

**Secrets vs Environment Variables** — Env vars are visible to any
process in the container and show up in `docker inspect`; if hardcoded
in a Dockerfile/Compose file they end up in Git in plaintext. Docker
secrets are mounted as tmpfs files under `/run/secrets/` only for
services granted access, and never baked into an image layer. This project uses secrets for every credential (DB
passwords, WP admin password) and plain env vars only for non-sensitive
config (DB name, site URL).

**Docker Network vs Host Network** — A custom bridge network gives each
container its own IP and namespace, with container-name DNS resolution
between them, and nothing reachable from outside unless explicitly
published. Host networking drops that isolation and binds the container
straight to the host's real interfaces. This project uses a bridge
network so WordPress reaches MariaDB and NGINX reaches WordPress by name,
with only NGINX's port 443 published — MariaDB and php-fpm stay
unreachable from outside.

**Docker Volumes vs Bind Mounts** — A bind mount maps an existing host
path directly into a container, fully managed by the host. A named
volume is a Docker-managed storage object. This project uses named
volumes with `driver_opts` (`type: none`, `o: bind`, `device: <path>`)
to pin their storage to `/home/anel-men/data/` — combining a
predictable, inspectable host location with Docker still owning the
volume's lifecycle, as required by the subject.

## Resources

- [Docker docs](https://docs.docker.com/) · [Compose file reference](https://docs.docker.com/compose/compose-file/)
- [NGINX docs](https://nginx.org/en/docs/) · [WP-CLI docs](https://wp-cli.org/) · [MariaDB docs](https://mariadb.com/kb/en/documentation/)
- *Docker Deep Dive*, Nigel Poulton

**How AI was used:** Claude (Anthropic) was used as a Socratic tutor, not
a code generator — checkpoint questions on Docker concepts before seeing
any implementation, guided terminal experiments (e.g. PID 1 behavior
under shell-form vs `exec` entrypoints), drafting of personal study notes
on networking/volumes/registry internals, and line-by-line review of
already-written Dockerfiles/scripts to verify understanding. All
Dockerfiles, configs, and scripts in this repo were written and debugged
manually.

Made by [Anas El Mendili](https://github.com/Mr-Crazy8).
