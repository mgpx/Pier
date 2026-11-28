# Pier — Installation on a Clean Ubuntu Server

## Quick install (one-liner)

If you need Pier right here and now, without building from source manually:

```bash
curl -fsSL https://pier.team/install | sudo bash
```

The script installs Docker, downloads the pre-built binary from [GitHub Releases](https://github.com/joveptesg/pier/releases/tag/latest) (with sha256 verification), and runs [`install.sh`](scripts/install.sh). Works on a fresh Ubuntu/Debian. For the next steps (creating an admin account at `https://SERVER_IP:8443/setup`) — see §7.

> For alternative installation options (Docker, building from source) — see [README.md](README.md#quick-start).

If you want full control over every step (security hardening, firewall, SSH hardening, building from source) — follow sections §0–§9 below.

---

## 0. Server security

### 0.1 Create a sudo user (on the server, as root)

```bash
adduser deploy
usermod -aG sudo deploy
```

### 0.2 Copy your SSH key (from your local machine)

If you don't have an SSH key yet, generate one first:

```bash
ssh-keygen -t ed25519
```

Copy it to the server:

```bash
ssh-copy-id deploy@SERVER_IP
```

### 0.3 Verify key-based login

**Without closing your current session**, in a new terminal:

```bash
ssh deploy@SERVER_IP
```

It should log you in **without a password**. If it doesn't — do not proceed to the next step.

### 0.4 SSH hardening (only after a successful check in 0.3)

```bash
sudo sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
sudo sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
sudo sed -i 's/^#\?PubkeyAuthentication.*/PubkeyAuthentication yes/' /etc/ssh/sshd_config
sudo systemctl restart sshd
```

### Firewall

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 8443/tcp
sudo ufw --force enable
```

### fail2ban

```bash
sudo apt install -y fail2ban
sudo systemctl enable --now fail2ban
```

### Automatic security updates

```bash
sudo apt install -y unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades
```

---

## 1. Update the system

```bash
sudo apt update && sudo apt upgrade -y
```

## 2. Build dependencies

```bash
sudo apt install -y curl git build-essential pkg-config libssl-dev
```

## 3. Docker

```bash
# Remove old versions
sudo apt remove -y docker docker-engine docker.io containerd runc 2>/dev/null

# Add the Docker repository
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg

echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

# Install
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

# Add the user to the docker group
sudo usermod -aG docker $USER
newgrp docker

# Verify
docker --version
docker compose version
```

## 4. Rust

Minimum version — **Rust 1.93+** (see `rust-version` in [Cargo.toml](Cargo.toml)). `rustup` installs the latest stable, which is enough. If you use `rustup` from apt — run `rustup update stable` first.

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source ~/.cargo/env
rustc --version   # should be >= 1.93
```

## 5. Build and install Pier

```bash
git clone https://github.com/joveptesg/pier.git /tmp/pier
cd /tmp/pier
sudo bash scripts/build-from-source.sh
```

The script detects your RAM, creates swap if needed (persistent, via `/etc/fstab`), and picks the build profile and `--jobs` accordingly. On a server with ≥ 6 GB it runs in full mode (`profile = release`); on 1–2 GB it uses `release-lowmem` with `jobs = 1` and up to 4 GB of swap total. When finished, it automatically runs `install.sh`.

Flags: `--no-swap`, `--profile NAME`, `--jobs N`, `--no-install`, `--port PORT`, `-y` (skip swap confirmation).

> The build takes ~5–15 minutes depending on the server's power.
>
> If you don't need the source — you can skip steps 4–5 and grab the pre-built binary:
> ```bash
> mkdir -p /tmp/pier && cd /tmp/pier
> curl -fsSL -o pier https://github.com/joveptesg/pier/releases/download/latest/pier-linux-amd64
> curl -fsSL -o pier.sha256 https://github.com/joveptesg/pier/releases/download/latest/pier-linux-amd64.sha256
> sha256sum -c <(awk -v f=pier '{print $1"  "f}' pier.sha256)
> chmod +x pier
> curl -fsSL -o install.sh https://raw.githubusercontent.com/joveptesg/pier/main/scripts/install.sh
> sudo bash install.sh --binary /tmp/pier/pier
> ```

## 6. Verify

```bash
systemctl status pier
curl -k https://localhost:8443/health
journalctl -u pier -f
```

## 7. First login

Open in your browser:

```
https://SERVER_IP:8443/setup
```

The panel starts with a self-signed certificate — accept the browser warning. Create an admin account. After that, Pier is ready to use.

---

## 8. Docker Hub / private registries

To let Pier pull images from Docker Hub without rate limits (or from private registries), there are two ways:

### Option A — `docker login` as root

```bash
sudo docker login -u YOUR_USERNAME
# (use a PAT, not your password: https://app.docker.com/settings)
```

`install.sh` configures the systemd unit so that `/root/.docker/config.json` is visible to the pier service via a bind-mount (read-only, at `/opt/pier/host-docker`). When you rotate the PAT, just re-run `docker login` — Pier picks it up immediately, no restart needed.

> **The `acl` package is required** — `install.sh` installs it automatically (apt/dnf/yum/apk). If that fails, you'll see a warning:
>
> ```
> [WARN] setfacl not found — the 'acl' package is not installed and could not be installed automatically...
> ```
>
> In that case, run:
> ```bash
> apt install -y acl
> sudo bash /tmp/pier/scripts/install.sh --binary /tmp/pier/target/release/pier
> ```
>
> Without `acl`, a `chmod 644` fallback is applied to `config.json`, but **the next `docker login` will reset the permissions** and Pier will stop seeing it again. Installing `acl` fixes this permanently — the default ACL is inherited by any future `config.json`.

### Option B — via the Pier UI

Settings → Registries → **"+ Add Docker Hub"** → username + PAT → Save.

Credentials are stored in Pier's database (encrypted), per-project or global. This is a good fit when you don't want to give the pier service access to `/root/.docker`, or when you need different credentials for different projects.

---

## Ports

| Port | Purpose |
|------|-----------|
| 22 | SSH |
| 80 | Traefik (HTTP → HTTPS redirect, ACME) |
| 443 | Traefik (reverse proxy for services) |
| 8443 | Pier dashboard |
| 10000+ | Auto-allocated container ports |

---

## Updating Pier

**Installed with the one-liner (1.4.3+):** update from the panel — *Settings → Updates → Check for Updates → Update & Restart*. A root service (`pier-updater`) re-runs the official installer, which refreshes the binaries (`pier`, `pier-net-helper`, `pier-agent`) and their systemd units, then restarts Pier. `.env` and `/opt/pier/data` are preserved.

Servers installed before 1.4.3 need one manual run of the installer to get the updater (until then the panel shows a banner):

```bash
curl -fsSL https://pier.team/install | sudo bash
systemctl is-enabled pier-net-helper pier-updater.path   # both: enabled
ls -l /usr/local/sbin/pier-update                         # must exist
```

Updater status and log: `/var/lib/pier-updater/status.json`, `/var/lib/pier-updater/last.log`, `journalctl -u pier-updater`.

**Built from source (§5):** keep updating the same way:

```bash
cd /tmp/pier
git pull
sudo bash scripts/build-from-source.sh
```

> A panel update installs the pre-built release binary over a source build. If you run a modified build, update from source only — and turn panel updates off as described in [Manually managed installations](#manually-managed-installations-source-builds-forks).

**Rollback** — install a specific release instead of `latest` (database migrations are not undone, so back up `/opt/pier/data` first if you may need this):

```bash
curl -fsSL https://pier.team/install | sudo bash -s -- --release-tag v1.4.2
```

### Manually managed installations (source builds, forks)

A node running a custom or source-built binary should not let the panel install the official release over it. Two optional environment variables cover that; both default to **off**, so leaving them unset keeps the behaviour above.

| Variable | Level | Default | Effect |
|---|---|---|---|
| `PIER_SKIP_UPDATER=1` | installer | off | `install.sh` does not install `pier-updater.path` / `pier-updater.service` / `/usr/local/sbin/pier-update`. On an existing node it stops, disables and removes them and discards a pending update request (logs in `/var/lib/pier-updater/` are kept). Refuses to run while an update is in progress. Not persisted — it applies to that installer run. |
| `PIER_DISABLE_SELF_UPDATE=1` | runtime (`/opt/pier/.env`) | off | Pier refuses application-initiated self-updates: `POST /api/v1/system/update` returns 403, the root updater ignores queued requests, and `pier-net-helper` refuses to swap the core binary. *Check for Updates* keeps working, and the panel shows *"Self-updates are disabled. This installation is managed manually by the administrator."* instead of the install button. |

Accepted "on" values are `1`, `true`, `yes`, `on`; anything else (or unset) is off. When `PIER_DISABLE_SELF_UPDATE` is passed to `install.sh` it is written to `/opt/pier/.env`; an upgrade that does not pass it keeps the value already there.

| `PIER_SKIP_UPDATER` | `PIER_DISABLE_SELF_UPDATE` | Result |
|---|---|---|
| 0 | 0 | Default: one-click updates from the panel |
| 1 | 0 | No root updater; the panel can still swap the core binary through `pier-net-helper` |
| 0 | 1 | Updater installed, but every in-panel update is rejected |
| 1 | 1 | Fully manually managed |

Re-running `install.sh` with a new binary works in every combination.

**Fresh install from a source build:**

```bash
cargo build --locked --profile release-lowmem \
  --bin pier --bin pier-agent --bin pier-net-helper -j 1

sudo env \
  PIER_SKIP_FIREWALL=1 \
  PIER_SKIP_SWAP=1 \
  PIER_SKIP_UPDATER=1 \
  PIER_DISABLE_SELF_UPDATE=1 \
  bash scripts/install.sh \
  --binary ./target/release-lowmem/pier
```

`build-from-source.sh` passes the environment through to `install.sh`, so `sudo env PIER_SKIP_UPDATER=1 PIER_DISABLE_SELF_UPDATE=1 bash scripts/build-from-source.sh` works too.

**Disable self-updates on an existing node** — re-run the installer with both flags as above, or, without reinstalling:

```bash
echo 'PIER_DISABLE_SELF_UPDATE=1' | sudo tee -a /opt/pier/.env
sudo systemctl restart pier
```

**Re-enable self-updates** — run the installer without `PIER_SKIP_UPDATER` and with `PIER_DISABLE_SELF_UPDATE=0` (or remove the line from `/opt/pier/.env` and restart `pier`):

```bash
sudo env PIER_DISABLE_SELF_UPDATE=0 bash scripts/install.sh --binary ./target/release-lowmem/pier
```

**Upgrade a manually managed node** — rebuild and re-run the installer; the flags already in `.env` are kept:

```bash
git pull
cargo build --locked --profile release-lowmem \
  --bin pier --bin pier-agent --bin pier-net-helper -j 1
sudo env PIER_SKIP_UPDATER=1 bash scripts/install.sh --binary ./target/release-lowmem/pier
```

Pass `PIER_SKIP_UPDATER=1` on every manual run: without it the installer reinstalls the root updater (with `PIER_DISABLE_SELF_UPDATE=1` in `.env` it will still refuse to update).

---

## Management

```bash
# Logs
journalctl -u pier -f
journalctl -u pier --since "1h ago"
journalctl -u pier -p err

# Service management
sudo systemctl restart pier
sudo systemctl stop pier
sudo systemctl start pier

# Configuration
sudo nano /opt/pier/.env

# Data
ls /opt/pier/data/
```
