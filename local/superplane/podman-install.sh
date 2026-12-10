#!/usr/bin/env bash
# Installs SuperPlane inside your Podman machine (Podman Desktop on Windows or macOS).
# Runs SuperPlane's own installer there, with Docker Compose v2 talking to Podman's
# Docker-compatible socket. Installs into /opt/superplane inside the machine.
#   bash local/superplane/podman-install.sh          then open https://localhost
set -euo pipefail

command -v podman >/dev/null || { echo "podman is not installed." >&2; exit 1; }
podman machine inspect >/dev/null 2>&1 || { echo "No Podman machine. Create and start one in Podman Desktop." >&2; exit 1; }

# From Git Bash, `podman machine ssh` writes a file named NUL into the current folder; keep it out of yours.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

podman machine ssh 'sudo bash -s' <<'INNER'
set -euo pipefail
version=v1.1.1
compose_version=v5.8.1
dir=/opt/superplane

# The installer generates secrets and RSA keys with openssl.
command -v openssl >/dev/null || dnf install -y -q openssl

if ! command -v docker-compose >/dev/null; then
  echo "Installing Docker Compose $compose_version"
  file="docker-compose-linux-$(uname -m)"
  url="https://github.com/docker/compose/releases/download/$compose_version/$file"
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/$file" "$url"
  curl -fsSL -o "$tmp/$file.sha256" "$url.sha256"
  (cd "$tmp" && sha256sum -c "$file.sha256")
  install -m 0755 "$tmp/$file" /usr/local/bin/docker-compose
  rm -rf "$tmp"
fi

# The installer calls `docker`; send `docker compose` to Compose v2 on Podman's socket, the rest to podman.
shim=$(mktemp -d)
trap 'rm -rf "$shim"' EXIT
cat > "$shim/docker" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = compose ]; then
  shift
  DOCKER_HOST=unix:///run/podman/podman.sock exec docker-compose "$@"
fi
exec podman "$@"
EOF
chmod +x "$shim/docker"

mkdir -p "$dir"
cd "$dir"
if [ ! -f install.sh ]; then
  echo "Downloading SuperPlane $version into $dir"
  curl -fsSL "https://github.com/superplanehq/superplane/releases/download/$version/superplane-single-host.tar.gz" |
    tar xz --strip-components=1
fi

# Publish the web ports on this machine only, not on every network interface.
sed -i 's/- "80:80"/- "127.0.0.1:80:80"/; s/- "443:443"/- "127.0.0.1:443:443"/' docker-compose.yml

PATH="$shim:$PATH" SUPERPLANE_DOMAIN="${SUPERPLANE_DOMAIN:-localhost}" ./install.sh
INNER
