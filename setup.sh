#!/usr/bin/env bash
# MaskAnyone production setup script (uses the published images, nothing is built locally).
#
# Usage:
#   bash setup.sh [install] [--with-auth] [--cpu] [--version=X.Y.Z]
#                                      first-time setup (also safe to re-run)
#   bash setup.sh start                start MaskAnyone
#   bash setup.sh stop                 stop MaskAnyone (keeps your data)
#   bash setup.sh status               show the state of all containers
#   bash setup.sh logs [service]       follow the logs (all or one service)
#   bash setup.sh update X.Y.Z         switch to another MaskAnyone version
#
# Options for install:
#   --with-auth       server mode: Keycloak login and user accounts (default: local mode, no login)
#   --cpu             do not use the GPU even if one is found (Basic masking only)
#   --version=X.Y.Z   install this version instead of the one in .env.dist
set -euo pipefail

cd "$(dirname "$0")"

# ── arguments ──────────────────────────────────────────────────────────────────
COMMAND="install"
WITH_AUTH=false
FORCE_CPU=false
VERSION=""
EXTRA_ARGS=()
for arg in "$@"; do
    case "$arg" in
        install|start|stop|status|logs|update) COMMAND="$arg" ;;
        --with-auth)  WITH_AUTH=true ;;
        --cpu)        FORCE_CPU=true ;;
        --version=*)  VERSION="${arg#--version=}" ;;
        -h|--help)    sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)           echo "Unknown option: $arg (see bash setup.sh --help)"; exit 1 ;;
        *)            EXTRA_ARGS+=("$arg") ;;
    esac
done

# ── output helpers ─────────────────────────────────────────────────────────────
RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

ok()      { echo -e "  ${GREEN}✓${RESET}  $*"; }
warn()    { echo -e "  ${YELLOW}⚠${RESET}  $*"; }
fail()    { echo -e "  ${RED}✗${RESET}  $*"; }
info()    { echo -e "  ${CYAN}→${RESET}  $*"; }
section() { echo -e "\n${BOLD}$*${RESET}"; }
die()     { fail "$*"; exit 1; }

# ── cross-platform helpers ─────────────────────────────────────────────────────
if [[ "$(uname)" == "Darwin" ]]; then
    sedi() { sed -i '' "$@"; }
    disk_free_gb() { df -g . | awk 'NR==2{print $4}'; }
else
    sedi() { sed -i "$@"; }
    disk_free_gb() { df -BG . | awk 'NR==2{gsub("G","",$4); print $4}'; }
fi

# ── .env helpers ───────────────────────────────────────────────────────────────
# Read KEY from .env (empty if missing).
env_get() {
    grep -E "^$1=" .env 2>/dev/null | tail -1 | cut -d= -f2- || true
}

# Set KEY=VALUE in .env, replacing an existing line or appending a new one.
# Values must not contain '|' (used as sed delimiter).
env_set() {
    if grep -qE "^$1=" .env; then
        sedi "s|^$1=.*|$1=$2|" .env
    else
        env_ensure_newline
        printf '%s=%s\n' "$1" "$2" >> .env
    fi
}

# Make sure .env ends with a newline so appended lines don't join the last line.
env_ensure_newline() {
    if [[ -s .env && -n "$(tail -c1 .env)" ]]; then
        echo >> .env
    fi
}

# Copy every KEY from .env.dist that is missing in .env (with its default value),
# so .env files from older versions pick up newly added settings.
env_add_missing() {
    local key line
    while IFS= read -r line; do
        [[ "$line" =~ ^([A-Z_][A-Z0-9_]*)= ]] || continue
        key="${BASH_REMATCH[1]}"
        if ! grep -qE "^$key=" .env; then
            env_ensure_newline
            printf '%s\n' "$line" >> .env
            info "Added new setting to .env: $key"
        fi
    done < .env.dist
}

# 32 random letters/digits (safe in .env, JDBC URLs and sed).
random_password() {
    if command -v openssl &>/dev/null; then
        openssl rand -hex 16
    else
        head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-32
    fi
}

uses_auth() { [[ "$(env_get COMPOSE_FILE)" == *docker-compose-auth.yml* ]]; }
kc_key_missing() { [[ "$(env_get MASK_ANYONE_KC_PUBLIC_KEY)" == "<keycloak-rs256-public-key>" || -z "$(env_get MASK_ANYONE_KC_PUBLIC_KEY)" ]]; }

require_env() {
    [[ -f .env ]] || die "No .env file found. Run 'bash setup.sh' first to set up MaskAnyone."
}

# Start postgres first and wait until it accepts connections (instead of a fixed sleep).
start_postgres() {
    local user tries=0
    user="$(env_get MASK_ANYONE_DB_USER)"
    docker compose up -d postgres
    info "Waiting for the database..."
    until docker compose exec -T postgres pg_isready -U "${user:-maskanyone}" &>/dev/null; do
        tries=$((tries+1))
        [[ $tries -ge 60 ]] && die "Database did not become ready within 2 minutes. Check: docker compose logs postgres"
        sleep 2
    done
    ok "Database ready"
    migrate_db
}

# Bring an existing database up to date with the current version. The schema is only
# created on the very first start, so columns added later must be added here.
# Every statement must be safe to run repeatedly (IF NOT EXISTS).
# Retries because on the very first start postgres may accept connections while its
# init scripts are still creating the tables.
migrate_db() {
    local user tries=0
    user="$(env_get MASK_ANYONE_DB_USER)"
    until docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -q -U "${user:-maskanyone}" -d prototype \
            -c "ALTER TABLE jobs ADD COLUMN IF NOT EXISTS phase varchar;" &>/dev/null; do
        tries=$((tries+1))
        [[ $tries -ge 30 ]] && die "Could not update the database schema. Check: docker compose logs postgres"
        sleep 2
    done
    ok "Database schema up to date"
}

# Start everything. In server mode without the Keycloak public key, hold back the workers.
start_all() {
    start_postgres
    if uses_auth && kc_key_missing; then
        docker compose up -d proxy frontend backend keycloak
        echo
        warn "Server mode: Keycloak still needs its one-time setup (realm, first user, public key)."
        info "Follow 'Server mode: Keycloak setup (one time)' in README.md. Keycloak admin UI: https://localhost/auth/"
        info "Keycloak admin user: $(env_get MASK_ANYONE_KC_ADMIN_USER) — password: see MASK_ANYONE_KC_ADMIN_PASSWORD in .env"
        info "Then put the public key into .env and run: bash setup.sh start"
        return 0
    fi
    docker compose up -d --remove-orphans
    echo
    ok "MaskAnyone is running: https://localhost (or https://<server-ip> from another computer)"
    info "Your browser will warn about the self-signed certificate; this is expected."
}

# ── simple commands ────────────────────────────────────────────────────────────
case "$COMMAND" in
    start)
        require_env
        start_all
        exit 0
        ;;
    stop)
        require_env
        docker compose down --remove-orphans
        ok "MaskAnyone stopped. Your videos and results in ./data are kept."
        exit 0
        ;;
    status)
        require_env
        info "Compose files: $(env_get COMPOSE_FILE)"
        info "Version:       $(env_get MASK_ANYONE_VERSION)"
        docker compose ps
        exit 0
        ;;
    logs)
        require_env
        docker compose logs -f --tail=200 ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
        exit 0
        ;;
    update)
        require_env
        NEW_VERSION="${EXTRA_ARGS[0]:-$VERSION}"
        [[ -n "$NEW_VERSION" ]] || die "Usage: bash setup.sh update X.Y.Z (e.g. 0.4.8)"
        NEW_VERSION="${NEW_VERSION#v}"
        if ! grep -qE "^COMPOSE_FILE=" .env; then
            die "This .env is from an older setup (no COMPOSE_FILE). Run the install once instead, it keeps your data and passwords: bash setup.sh --version=$NEW_VERSION (add --with-auth for server mode)"
        fi
        OLD_VERSION="$(env_get MASK_ANYONE_VERSION)"
        section "Updating MaskAnyone $OLD_VERSION → $NEW_VERSION"
        env_add_missing
        env_set MASK_ANYONE_VERSION "$NEW_VERSION"
        if ! docker compose pull; then
            env_set MASK_ANYONE_VERSION "$OLD_VERSION"
            die "Could not download version $NEW_VERSION (does it exist?). Nothing was changed, still on $OLD_VERSION."
        fi
        docker compose down --remove-orphans
        start_all
        exit 0
        ;;
esac

# ── install ────────────────────────────────────────────────────────────────────
section "Checking prerequisites"
ERRORS=0

if ! command -v docker &>/dev/null; then
    die "Docker not found. Install it first: https://docs.docker.com/get-docker/"
fi
# `docker info` fails for several reasons; tell them apart so the message says what to do.
IS_WSL=false
grep -qi microsoft /proc/version 2>/dev/null && IS_WSL=true
if ! DOCKER_ERR=$(docker info 2>&1 >/dev/null); then
    if echo "$DOCKER_ERR" | grep -qi "permission denied"; then
        die "Docker is running, but your user may not use it (permission denied). Run: sudo usermod -aG docker \$USER, then log out and back in."
    elif [[ "$IS_WSL" == "true" ]]; then
        die "Docker is not reachable from WSL. In Docker Desktop open Settings → Resources → WSL integration, enable this distro and restart the terminal (or run setup.sh in Git Bash instead). If Docker is installed inside WSL itself: sudo service docker start"
    else
        die "Docker is installed but not running. Start Docker Desktop, or on Linux: sudo systemctl start docker"
    fi
fi
ok "Docker $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '')"

if docker compose version &>/dev/null; then
    ok "Docker Compose $(docker compose version --short 2>/dev/null)"
else
    die "Docker Compose v2 not found. Update Docker or install the compose plugin."
fi

USE_GPU=false
if [[ "$FORCE_CPU" == "true" ]]; then
    info "--cpu given: not using the GPU (Basic masking only)"
elif command -v nvidia-smi &>/dev/null && nvidia-smi -L &>/dev/null; then
    ok "GPU: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader | head -1)"
    info "Checking that Docker can use the GPU (NVIDIA Container Toolkit)..."
    if docker run --rm --gpus all nvidia/cuda:12.0.0-base-ubuntu22.04 nvidia-smi &>/dev/null; then
        ok "NVIDIA Container Toolkit working — GPU mode (SAM2 + OpenPose)"
        USE_GPU=true
    else
        warn "Docker cannot use the GPU, continuing in CPU mode (Basic masking only)."
        info "Install the NVIDIA Container Toolkit and re-run this script to enable GPU mode:"
        info "https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/install-guide.html"
    fi
else
    warn "No NVIDIA GPU found — CPU mode (Basic masking only; Advanced masking needs an NVIDIA GPU)"
fi

# Disk space depends on the mode: the SAM2 and OpenPose images make up most of the GPU setup.
# Measured for 0.4.8 (amd64): on disk from `docker system df -v` after a pull, download sizes
# from the ghcr.io registry manifests:
#   CPU setup   4.8 GB on disk (1.8 GB download); Keycloak adds ~0.5 GB (0.26 GB download)
#   GPU setup  33.6 GB on disk (18.1 GB download): sam2 16.7 GB, openpose 12.1 GB on disk
#   plus 0.24 GB for the nvidia/cuda image used by the GPU check above.
# Required = images + a few GB headroom; recommended = room for videos and results as well.
# Re-measure after big image changes: pull, then `docker system df -v`.
if [[ "$USE_GPU" == "true" ]]; then
    DISK_REQUIRED_GB=40; DISK_RECOMMENDED_GB=60
else
    DISK_REQUIRED_GB=8; DISK_RECOMMENDED_GB=20
fi
DISK_FREE_GB="$(disk_free_gb 2>/dev/null || echo 0)"
if [[ "${DISK_FREE_GB:-0}" -ge $DISK_RECOMMENDED_GB ]]; then
    ok "Disk: ${DISK_FREE_GB} GB free"
elif [[ "${DISK_FREE_GB:-0}" -ge $DISK_REQUIRED_GB ]]; then
    warn "Disk: ${DISK_FREE_GB} GB free (${DISK_RECOMMENDED_GB} GB recommended to leave room for videos and results)"
else
    fail "Disk: ${DISK_FREE_GB} GB free, at least ${DISK_REQUIRED_GB} GB needed for the images in this mode (${DISK_RECOMMENDED_GB} GB recommended)"
    [[ "$USE_GPU" == "true" ]] && info "Or run with --cpu for the much smaller CPU-only setup (Basic masking only)"
    ERRORS=$((ERRORS+1))
fi

[[ $ERRORS -eq 0 ]] || die "Fix the problems above and run the script again."

# ── .env ───────────────────────────────────────────────────────────────────────
section "Configuring .env"

if [[ ! -f .env ]]; then
    # A new .env would get a new database password that doesn't match an existing database.
    if [[ -d data/postgres ]] && [[ -n "$(ls -A data/postgres 2>/dev/null)" ]]; then
        die "data/postgres already contains a database, but .env is missing. Restore your old .env (it holds the database password), then run this script again."
    fi
    cp .env.dist .env
    ok "Created .env from .env.dist"
else
    ok "Using existing .env"
    # Re-running without --with-auth must not silently drop server mode (and the login).
    if [[ "$WITH_AUTH" == "false" ]] && uses_auth; then
        WITH_AUTH=true
        info "Keeping server mode from .env (remove docker-compose-auth.yml from COMPOSE_FILE to switch to local mode)"
    fi
    env_add_missing
fi

if [[ "$(env_get MASK_ANYONE_DB_PASSWORD)" == "<your-strong-password-1>" ]]; then
    env_set MASK_ANYONE_DB_PASSWORD "$(random_password)"
    ok "Generated database password (stored in .env)"
fi

if [[ "$WITH_AUTH" == "true" && "$(env_get MASK_ANYONE_KC_ADMIN_PASSWORD)" == "<your-strong-password-2>" ]]; then
    env_set MASK_ANYONE_KC_ADMIN_PASSWORD "$(random_password)"
    ok "Generated Keycloak admin password (stored in .env as MASK_ANYONE_KC_ADMIN_PASSWORD)"
fi

if [[ -n "$VERSION" ]]; then
    env_set MASK_ANYONE_VERSION "${VERSION#v}"
fi

COMPOSE_FILES="docker-compose.yml"
[[ "$USE_GPU" == "true" ]]   && COMPOSE_FILES="$COMPOSE_FILES:docker-compose-gpu.yml"
[[ "$WITH_AUTH" == "true" ]] && COMPOSE_FILES="$COMPOSE_FILES:docker-compose-auth.yml"
env_set COMPOSE_FILE "$COMPOSE_FILES"
env_set COMPOSE_PATH_SEPARATOR ":"
ok "Compose files: $COMPOSE_FILES"
ok "Version: $(env_get MASK_ANYONE_VERSION)"
if [[ "$WITH_AUTH" == "true" ]]; then
    ok "Mode: server (with login)"
else
    ok "Mode: local (no login)"
fi

# ── pull and start ─────────────────────────────────────────────────────────────
section "Downloading images (this can take a while the first time)"
docker compose pull || die "Could not download the images. Check your internet connection and that version $(env_get MASK_ANYONE_VERSION) exists."

section "Starting MaskAnyone"
start_all

echo
info "Useful commands: bash setup.sh status | logs | stop | start | update X.Y.Z"
