<h1 align="center">MaskAnyone - Production Setup</h1>

## Overview
This repository runs [MaskAnyone](https://github.com/MaskAnyone/MaskAnyone), the de-identification toolbox for video data, from the published Docker images. Nothing is built on your machine: the images are downloaded from the GitHub container registry.

What MaskAnyone does, sample outputs and how to use the app are described in the [MaskAnyone README](https://github.com/MaskAnyone/MaskAnyone/tree/samhack#readme). This README covers installing and running it.

## Getting Started

MaskAnyone runs as a set of Docker containers. The `setup.sh` script checks your system, downloads the images, configures `.env` and starts all services.

### Requirements

- [Docker](https://docs.docker.com/get-docker/) with Docker Compose v2 (included in Docker Desktop)
- Free disk space for the images, plus room for your videos and results:
  - without an NVIDIA GPU: at least **8 GB**, 20 GB recommended
  - with an NVIDIA GPU: at least **40 GB**, 60 GB recommended (the SAM2 and OpenPose images are large)
- **16 GB** of RAM
- A **bash** terminal (see your operating system below)
- Free port: `443`
- Recommended: a modern, powerful **NVIDIA GPU**. Without one, only **Basic masking** (MediaPipe) is available; **Advanced masking** with SAM2 and OpenPose needs the GPU. With less than about 10 GB of GPU memory, long videos can run out of memory; the `MASK_ANYONE_SAM2_OFFLOAD_*` settings in `.env` then move part of the work to system RAM (see the comments in `.env.dist`).
- With a GPU: a recent **NVIDIA driver**, version **570 or newer** recommended (the SAM2 image uses CUDA 12.8). `nvidia-smi` shows your driver version in the top row.

<sub>Measured for version 0.4.8: the images take 4.8 GB on disk without a GPU (1.8 GB download) and 33.6 GB with a GPU (18.1 GB download; SAM2 16.7 GB and OpenPose 12.1 GB on disk). Server mode adds about 0.5 GB for Keycloak. `docker system df -v` shows the sizes on your machine.</sub>

> **Note:** OpenPose works on NVIDIA RTX 20-, 30- and 40-series GPUs, but not on RTX 50-series (Blackwell) GPUs. On these GPUs, choose MediaPipe for pose overlays. Since version 0.4.8, the SAM2 image is built with CUDA 12.8 including support for RTX 50-series GPUs. See [TROUBLESHOOTING.md](https://github.com/MaskAnyone/MaskAnyone/blob/samhack/TROUBLESHOOTING.md).

### Prepare your system

<details>
<summary><b>Linux</b></summary>

- Install [Docker Engine](https://docs.docker.com/engine/install/) and the Compose plugin.
- Allow your user to run Docker without `sudo`: `sudo usermod -aG docker $USER`, then log out and back in.
- For GPU support, install the [NVIDIA driver](https://www.nvidia.com/drivers) (570 or newer) and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/install-guide.html).
- Any terminal works.

</details>

<details>
<summary><b>Windows</b></summary>

- Install [Docker Desktop](https://docs.docker.com/desktop/setup/install/windows-install/) with the WSL 2 backend (the default).
- Install [Git for Windows](https://git-scm.com/download/win), which includes **Git Bash**.
- Run all commands below in **Git Bash**, not in PowerShell or Command Prompt: `setup.sh` is a bash script.
- For GPU support, an up-to-date [NVIDIA driver](https://www.nvidia.com/drivers) (570 or newer) is enough; Docker Desktop passes the GPU through to the containers.

</details>

<details>
<summary><b>macOS</b></summary>

- Install [Docker Desktop](https://docs.docker.com/desktop/setup/install/mac-install/) and give it at least 8 GB of memory (Settings → Resources).
- The built-in Terminal works.

> **Note:** On macOS, MaskAnyone runs in CPU mode only, so only **Basic masking** (MediaPipe) is available. Advanced masking uses SAM2, which needs an NVIDIA GPU (CUDA); Macs do not have one. The published images are built for Intel/AMD (amd64) processors; on Apple Silicon Macs, Docker Desktop runs them under emulation, which is slower.

</details>

### Install

Choose one of the two ways. Both end with the same running app: `setup.sh` runs the steps for you and checks your system along the way, while the manual install lists the commands so you can run them yourself.

MaskAnyone runs in one of two modes:

- **Local mode** (default): no login, a single user. For running MaskAnyone on your own computer.
- **Server mode**: login with user accounts (via Keycloak), so several people can use one installation, for example on a shared server. Each user only sees their own data.

Both install options below cover both modes.

**On a server**, open a terminal on it first, for example via `ssh`, as a user with permission to run Docker (see [Prepare your system](#prepare-your-system)). All commands below run on the server.

<details>
<summary><b>Docker Compose files and COMPOSE_FILE</b></summary>

The setup is made of a base file plus add-ons:

| File | Purpose |
|---|---|
| `docker-compose.yml` | The main app. Used in every setup. Runs without a GPU (Basic masking), no login. |
| `docker-compose-gpu.yml` | Add-on for machines with an NVIDIA GPU. Adds the SAM2 and OpenPose services (Advanced masking) and GPU video encoding. |
| `docker-compose-auth.yml` | Add-on for server mode. Adds Keycloak for login and user accounts. |
| `docker-compose-cli.yml` | Command-line version, without the web app. Used on its own. See [CLI](#cli). |

Which files your setup uses is stored once in `.env` as `COMPOSE_FILE`:

| Your setup | `COMPOSE_FILE` in `.env` |
|---|---|
| NVIDIA GPU, local mode | `docker-compose.yml:docker-compose-gpu.yml` |
| NVIDIA GPU, server mode | `docker-compose.yml:docker-compose-gpu.yml:docker-compose-auth.yml` |
| No NVIDIA GPU, local mode | `docker-compose.yml` |
| No NVIDIA GPU, server mode | `docker-compose.yml:docker-compose-auth.yml` |

After that, plain `docker compose …` commands (`up -d`, `ps`, `logs`, `down`, …) use the right files; no `-f` flags are needed. `setup.sh` sets `COMPOSE_FILE` for you.

**Machines with several NVIDIA GPUs:** MaskAnyone uses one GPU, by default the first one. To choose another, set `MASK_ANYONE_GPU_ID` in `.env` to its index as listed by `nvidia-smi -L` (e.g. `MASK_ANYONE_GPU_ID=1`), then run `docker compose up -d`. SAM2, OpenPose, the worker and the backend all use that GPU.

</details>

<details>
<summary><b>Automated install with setup.sh (recommended)</b></summary>

```bash
git clone https://github.com/MaskAnyone/MaskAnyoneProdInfrastructure.git
cd MaskAnyoneProdInfrastructure
bash setup.sh                # local mode
bash setup.sh --with-auth    # server mode
```

The script:
- checks Docker, disk space and whether Docker can use your NVIDIA GPU, and uses the GPU if it can,
- creates `.env` from `.env.dist` if it doesn't exist yet,
- replaces the password placeholders (`<your-strong-password-1>`, and `<your-strong-password-2>` in server mode) with random passwords. Passwords you have already set in `.env` are kept, so you can also create `.env` yourself and choose your own passwords before running the script. You can look up the generated passwords in `.env`,
- sets `COMPOSE_FILE` for your setup,
- downloads the images, updates the database schema if needed and starts MaskAnyone.

In **local mode** you're done: open [https://localhost](https://localhost). Your browser will warn about a self-signed certificate: choose "Advanced" and continue.

In **server mode**, the script starts everything except the workers and asks you to complete the one-time Keycloak setup: follow [Server mode: Keycloak setup](#install) below, then run `bash setup.sh start`.

| Command / option | What it does |
|---|---|
| `--with-auth` | **Server mode**: login with user accounts via Keycloak |
| `--cpu` | Don't use the GPU even if one is found (Basic masking only) |
| `--version=X.Y.Z` | Install this version instead of the one in `.env.dist` |
| `start` | Start MaskAnyone |
| `stop` | Stop MaskAnyone; keeps your videos and results |
| `status` | Show the state of all containers |
| `logs [service]` | Follow the logs, e.g. `bash setup.sh logs backend` |
| `update X.Y.Z` | Switch to another version (see [Upgrading](#install)) |

Re-running `bash setup.sh` is safe: it keeps your `.env`, passwords and data. An install in server mode stays in server mode.

</details>

<details>
<summary><b>Manual install (without setup.sh)</b></summary>

```bash
git clone https://github.com/MaskAnyone/MaskAnyoneProdInfrastructure.git
cd MaskAnyoneProdInfrastructure
cp .env.dist .env
```

Open `.env` (e.g. `nano .env`) and:
- Replace `<your-strong-password-1>` with a strong password of your choice, e.g. generated with ``pwgen -cnys -r \`\" 32``. This is the database password.
- Set `COMPOSE_FILE` for your setup (see [Docker Compose files and COMPOSE_FILE](#install)).
- **Server mode only:** replace `<your-strong-password-2>` with a different strong password. This is the Keycloak admin password (user management).
- (Optional) Adjust the worker resources (`MASK_ANYONE_BASIC_*`) to your hardware (you can change them later at any time) and, with several GPUs, `MASK_ANYONE_GPU_ID`.

> **Server mode, other port or address:** to use a port other than 443, change `- "443:443"` in the `proxy` section of `docker-compose.yml` to e.g. `- "1234:443"`. If you change the port, or users access MaskAnyone via the network (e.g. `https://100.100.100.100:1234`), also set `MASK_ANYONE_AUTH_ISSUER=https://100.100.100.100:1234/auth/realms/maskanyone` in `.env`.

Download the images and start the database:

```bash
docker compose pull
docker compose up -d postgres
```

Wait a few seconds for the database to initialise.

**Local mode:** start everything:

```bash
docker compose up -d
```

**Server mode:** start everything except the workers, then complete [Server mode: Keycloak setup](#install) below before starting the rest:

```bash
docker compose up -d proxy frontend backend keycloak
```

Open [https://localhost](https://localhost). Your browser will warn about a self-signed certificate: choose "Advanced" and continue.

> If you get an error like `driver failed programming external connectivity on endpoint ..._proxy_1`, another application is using port 443. Stop it and try again.

**Starting and stopping later:**

```bash
docker compose up -d   # start
docker compose down    # stop
```

</details>

<details>
<summary><b>Server mode: Keycloak setup (one time)</b></summary>

Wait about 30 seconds after starting Keycloak for its first start to finish, then open the Keycloak admin UI at [https://localhost/auth/](https://localhost/auth/). `localhost` only works in a browser on the server itself; from another computer use `https://<your-server-ip>/auth/`.

**Step 1: Set up the Keycloak realm.**
A realm is an organisation within Keycloak that holds your users and configuration.
- Open the Keycloak admin UI and click on "Administration Console"
- Log in with the admin user and password from `.env` (`MASK_ANYONE_KC_ADMIN_USER`, `MASK_ANYONE_KC_ADMIN_PASSWORD`)
- Click on the select in the top left corner, then on "Create realm"
- Paste the contents of [realm.json](realm.json) into the "Resource file" field
- Click on "Create"

**Step 2: Create a user.**
- In the admin UI, select the "maskanyone" realm in the top left corner
- Click on "Users" in the left sidebar, then "Add user"
- Enter "Username", "Email", "First name" and "Last name", and set "Email verified" to on
- Click on "Create"
- Open the "Credentials" tab, click on "Set password", enter the password twice and save. If "Temporary" stays on, the user has to change the password at the first login.

**Step 3: Give the backend Keycloak's public key.**
Keycloak signs each user's login token; the backend needs Keycloak's public key to check it.
- In the "maskanyone" realm, click on "Realm settings", then the "Keys" tab
- In the row with algorithm "RS256", click on "Public key" and copy the whole key
- In `.env`, replace `<keycloak-rs256-public-key>` with this key

> If MaskAnyone is accessed on any address other than `https://localhost` (another port, hostname or both), also update the Keycloak client: in the "maskanyone" realm, open "Clients" → "maskanyone-fe", set "Root URL" to e.g. `https://100.100.100.100:1234` and the first "Valid redirect URIs" entry to `https://100.100.100.100:1234/*`.

**Step 4: Start the remaining containers.**

```bash
bash setup.sh start    # or: docker compose up -d
```

Then open `https://<your-server-ip>` in your browser (or [https://localhost](https://localhost) on the server itself).

</details>

<details>
<summary><b>Upgrading an existing install</b></summary>

Your videos, results and database live in `./data` and are kept.

Automated:

```bash
git pull
bash setup.sh update 0.4.8
```

This sets the version in `.env`, adds any new settings from `.env.dist` to your `.env`, downloads the new images, updates the database schema and restarts MaskAnyone. If the version can't be downloaded, nothing is changed.

Manual: change `MASK_ANYONE_VERSION` in `.env`, compare your `.env` with `.env.dist` for new settings, then:

```bash
git pull
docker compose pull
docker compose down
docker compose up -d
```

**Upgrading from 0.4.7 or earlier (manual only, `setup.sh` does this for you):** also run this once (replace `maskanyone` if you changed `MASK_ANYONE_DB_USER`). It adds a database column that this version needs. The database schema is only created on the very first install, so existing databases have to be updated by hand. The command is safe to run more than once.

```bash
docker compose exec postgres psql -U maskanyone -d prototype -c "ALTER TABLE jobs ADD COLUMN IF NOT EXISTS phase varchar;"
```

Check the release notes of the new version for any additional steps.

</details>

<details>
<summary><b>Migrating from the old setup (four separate compose files)</b></summary>

Earlier versions used four separate files (`docker-compose-local.yml`, `docker-compose-local-gpu.yml`, `docker-compose-server.yml`, `docker-compose-server-gpu.yml`) and the `-f` flag. These were replaced by the base file plus add-ons (see [Docker Compose files and COMPOSE_FILE](#install)). Your data in `./data` and your `.env` stay as they are.

1. Stop MaskAnyone with your old command **before** pulling this repository, e.g.
   ```bash
   docker compose -f docker-compose-server-gpu.yml down
   ```
2. Update this repository: `git pull`
3. Run the setup once. It keeps your passwords and data, adds the new settings to `.env` and sets `COMPOSE_FILE`:
   ```bash
   bash setup.sh --version=0.4.8               # was local / local-gpu
   bash setup.sh --with-auth --version=0.4.8   # was server / server-gpu
   ```
   The GPU is used automatically if Docker can access it, and the database schema is updated.

To migrate by hand instead, add the new settings from `.env.dist` to your `.env` (at least `COMPOSE_FILE`, `COMPOSE_PATH_SEPARATOR`, `MASK_ANYONE_GPU_ID` and `MASK_ANYONE_MAX_VIDEO_UPLOAD_BYTES`), set `COMPOSE_FILE` to match your old file, and use `docker compose` without `-f`:

| Old file | `COMPOSE_FILE` |
|---|---|
| `docker-compose-local.yml` | `docker-compose.yml` |
| `docker-compose-local-gpu.yml` | `docker-compose.yml:docker-compose-gpu.yml` |
| `docker-compose-server.yml` | `docker-compose.yml:docker-compose-auth.yml` |
| `docker-compose-server-gpu.yml` | `docker-compose.yml:docker-compose-gpu.yml:docker-compose-auth.yml` |

> If you previously set `BACKEND_AUTH_ISSUER` in a compose file, set `MASK_ANYONE_AUTH_ISSUER` in `.env` instead.

</details>

**If something goes wrong:** check the containers with `bash setup.sh status` (or `docker compose ps`) and the logs of a failing one with `bash setup.sh logs <container-name>`. If the app shows "Not Found" errors or no data after a single container was restarted, run `docker compose restart proxy`. Common issues (502 Bad Gateway, port 443 in use, GPU errors, this proxy issue) are covered in [TROUBLESHOOTING.md](https://github.com/MaskAnyone/MaskAnyone/blob/samhack/TROUBLESHOOTING.md). For anything else, please [open an issue on GitHub](https://github.com/MaskAnyone/MaskAnyone/issues).

## How to use

Uploading, masking, following progress and downloading results are described in [How to use](https://github.com/MaskAnyone/MaskAnyone/tree/samhack#how-to-use) in the MaskAnyone README.

<details>
<summary><b>Changing the upload limit</b></summary>

Videos can be up to 500 MB each by default. To change the limit, set `MASK_ANYONE_MAX_VIDEO_UPLOAD_BYTES` (in bytes) in `.env`, for example `MASK_ANYONE_MAX_VIDEO_UPLOAD_BYTES=1000000000` for 1 GB, and apply it:

```bash
docker compose up -d
```

A plain `docker compose restart` does not pick up the new value; `up -d` recreates the backend container with it. The proxy accepts uploads up to 2 GB.

</details>

<details>
<summary><b>Day-to-day commands</b></summary>

| Task | Command |
|---|---|
| Start | `bash setup.sh start` or `docker compose up -d` |
| Stop | `bash setup.sh stop` or `docker compose down` |
| Status of all containers | `bash setup.sh status` or `docker compose ps` |
| Logs of one container | `bash setup.sh logs <container-name>` or `docker compose logs -f <container-name>` |

</details>

## CLI

<details>
<summary><b>Processing a folder of videos without the web app</b></summary>

`docker-compose-cli.yml` runs MaskAnyone without the web interface and needs an NVIDIA GPU. It is used on its own, not together with the other files:

```bash
docker compose -f docker-compose-cli.yml run --rm cli --help
```

</details>

## Worker servers

Adding additional worker servers (server mode) is not yet available.
