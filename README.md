*This project has been created as part of the 42 curriculum by anel-men.*

# Inception

## Description

Inception deploys a small infrastructure with Docker: a WordPress site
backed by MariaDB, served exclusively over HTTPS through an NGINX reverse
proxy. Each service runs in its own container, built from a custom
Dockerfile (`FROM debian:bookworm`, no pre-built third-party images), and
the stack is orchestrated with Docker Compose and a wrapping Makefile.

## Instructions

**Prerequisites:** Docker, Docker Compose, and `anel-men.42.fr` mapped to
`127.0.0.1` in `/etc/hosts`.

```
git clone <repo-url> && cd inception
# fill in the secrets/ and .env files expected by srcs/docker-compose.yml
make
```

Then visit `https://anel-men.42.fr` (accept the self-signed cert warning).

| Target | Effect |
|---|---|
| `make` / `make up` | build images and start all containers |
| `make down` | stop and remove containers |
| `make clean` | remove containers, images, networks |
| `make fclean` | full clean, incl. volumes and persisted data |
| `make re` | `fclean` then a fresh `make` |

See `USER_DOC.md` for day-to-day usage and `DEV_DOC.md` for developer
setup and internals.

## Project Description

Sources live under `srcs/`, one directory per service (`nginx/`,
`wordpress/`, `mariadb/`), each with its own Dockerfile, config files, and
entrypoint script. `docker-compose.yml` ties them together: network,
named volumes, secrets, and build contexts.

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
services granted access, and never baked into an image layer or committed
to source control. This project uses secrets for every credential (DB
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
