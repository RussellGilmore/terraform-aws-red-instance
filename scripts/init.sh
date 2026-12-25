#!/usr/bin/env bash
#
# Red Instance setup script for Ubuntu (arm64 and amd64).
#
# Installs AWS CLI v2 (signature-verified) and a small set of admin utilities,
# keeps automatic security updates on, and can optionally add a swap file and
# switch time sync to the Amazon Time Sync Service.
#
# Runs unattended, so it works by hand, as EC2 user data (pass it through the
# module's user_data_script_path), or through SSM Run Command. It's safe to
# run again: each step skips what's already done.
#
# Usage:
#   sudo ./init.sh [options]
#
# Options (each has a setting below, for use as user data):
#   --skip-utilities      Only install the AWS CLI           (INSTALL_UTILITIES=false)
#   --no-security-updates Leave unattended-upgrades alone    (SECURITY_UPDATES=false)
#   --swap SIZE           Create a swap file, e.g. 2G        (SWAP_SIZE=2G)
#   --amazon-time-sync    Use chrony with Amazon Time Sync   (AMAZON_TIME_SYNC=true)
#   -h, --help            Show this help
#
# Credentials: the instance role already provides AWS credentials. Don't run
# `aws configure` on the instance: it stores long-lived access keys that take
# priority over the role's short-lived credentials.
#
# Output is also written to /var/log/red-instance-init.log.

set -euo pipefail

# ---------------------------------------------------------------------------
# Settings. Edit these when using the script as user data, where options
# can't be passed on the command line. Environment variables override them.
# ---------------------------------------------------------------------------
INSTALL_UTILITIES="${INSTALL_UTILITIES:-true}"
SECURITY_UPDATES="${SECURITY_UPDATES:-true}"
SWAP_SIZE="${SWAP_SIZE:-}"
AMAZON_TIME_SYNC="${AMAZON_TIME_SYNC:-false}"

# Admin utilities installed unless INSTALL_UTILITIES=false.
#   jq              JSON processing (AWS CLI output)
#   htop            process viewer
#   tmux            keeps work running if an SSM session drops
#   tree            directory listings
#   ncdu            find what's filling the disk
#   bind9-dnsutils  dig / nslookup for DNS troubleshooting
UTILITIES=(jq htop tmux tree ncdu bind9-dnsutils)

# AWS CLI v2 install script and the AWS CLI Team signing key, from
# https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html
AWS_CLI_INSTALLER_URL="https://awscli.amazonaws.com/v2/install.sh"
AWS_CLI_KEY_FINGERPRINT="FB5DB77FD5C118B80511ADA8A6310ACC4672475C" # gitleaks:allow
AWS_CLI_KEYSERVER="hkps://keyserver.ubuntu.com"

LOG_FILE="/var/log/red-instance-init.log"

# Never stop for apt or needrestart prompts (there's no terminal in user data
# or SSM Run Command).
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log() { echo "[red-instance-init] $*"; }
die() {
  echo "[red-instance-init] ERROR: $*" >&2
  exit 1
}

usage() {
  sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"
}

# Wait up to 10 minutes for the dpkg lock: on first boot, cloud-init or
# unattended-upgrades is often still holding it.
APT_OPTS=(-q -y -o DPkg::Lock::Timeout=600)
APT_UPDATED=false

apt_install() {
  if [ "${APT_UPDATED}" = "false" ]; then
    apt-get "${APT_OPTS[@]}" update
    APT_UPDATED=true
  fi
  apt-get "${APT_OPTS[@]}" install --no-install-recommends "$@"
}

# ---------------------------------------------------------------------------
# Arguments and checks
# ---------------------------------------------------------------------------
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-utilities) INSTALL_UTILITIES=false ;;
    --no-security-updates) SECURITY_UPDATES=false ;;
    --swap)
      [ $# -ge 2 ] || die "--swap needs a size, e.g. --swap 2G"
      SWAP_SIZE="$2"
      shift
      ;;
    --amazon-time-sync) AMAZON_TIME_SYNC=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
  shift
done

[ "$(id -u)" -eq 0 ] || die "Run as root: sudo $0"

if [ -n "${SWAP_SIZE}" ] && ! [[ "${SWAP_SIZE}" =~ ^[0-9]+[MG]$ ]]; then
  die "SWAP_SIZE must look like 512M or 2G (got '${SWAP_SIZE}')"
fi

[ -f /etc/os-release ] || die "Can't detect the Linux distribution"
# shellcheck disable=SC1091
. /etc/os-release
[ "${ID:-}" = "ubuntu" ] || die "This script supports Ubuntu only (detected '${ID:-unknown}')"

case "$(uname -m)" in
  x86_64 | aarch64 | arm64) ;;
  *) die "Unsupported architecture: $(uname -m)" ;;
esac

exec > >(tee -a "${LOG_FILE}") 2>&1
trap 'echo "[red-instance-init] ERROR: failed at line ${LINENO}" >&2' ERR

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

log "Starting on Ubuntu ${VERSION_ID:-unknown} ($(uname -m))"

# ---------------------------------------------------------------------------
# AWS CLI v2
# ---------------------------------------------------------------------------
install_aws_cli() {
  if command -v aws >/dev/null 2>&1; then
    log "AWS CLI already installed ($(aws --version 2>&1)); skipping."
    log "To update it, run: sudo aws update"
    return 0
  fi

  log "Installing AWS CLI v2..."
  apt_install ca-certificates curl unzip gnupg

  curl -fsSL --retry 3 -o "${WORK_DIR}/install.sh" "${AWS_CLI_INSTALLER_URL}"
  curl -fsSL --retry 3 -o "${WORK_DIR}/install.sh.sig" "${AWS_CLI_INSTALLER_URL}.sig"

  # Verify the installer against the pinned AWS CLI Team key, in a throwaway
  # keyring. VALIDSIG is only reported for a cryptographically good signature,
  # and must name the pinned fingerprint. It's also reported when the key has
  # passed its expiry date, so an AWS key renewal doesn't break installs.
  local gnupg_home="${WORK_DIR}/gnupg" status
  mkdir -m 700 "${gnupg_home}"
  gpg --homedir "${gnupg_home}" --batch --quiet \
    --keyserver "${AWS_CLI_KEYSERVER}" --recv-keys "${AWS_CLI_KEY_FINGERPRINT}" ||
    die "Couldn't fetch the AWS CLI signing key from ${AWS_CLI_KEYSERVER}"
  status="$(gpg --homedir "${gnupg_home}" --batch --status-fd 1 \
    --verify "${WORK_DIR}/install.sh.sig" "${WORK_DIR}/install.sh" 2>/dev/null || true)"
  if ! grep -q "^\[GNUPG:\] VALIDSIG .*${AWS_CLI_KEY_FINGERPRINT}" <<<"${status}"; then
    die "AWS CLI installer signature check failed; not installing"
  fi
  log "Installer signature verified (key ${AWS_CLI_KEY_FINGERPRINT})"

  # --system installs for all users: /usr/local/aws-cli, linked into
  # /usr/local/bin. The installer verifies the CLI package it downloads.
  bash "${WORK_DIR}/install.sh" --system
  log "Installed $(/usr/local/bin/aws --version 2>&1)"
}

# ---------------------------------------------------------------------------
# Admin utilities
# ---------------------------------------------------------------------------
install_utilities() {
  if [ "${INSTALL_UTILITIES}" != "true" ]; then
    log "Skipping utilities"
    return 0
  fi
  log "Installing utilities: ${UTILITIES[*]}"
  apt_install "${UTILITIES[@]}"

  # yq from the snap is mikefarah's Go yq (Ubuntu's apt "yq" is a different,
  # Python tool with its own syntax).
  if command -v snap >/dev/null 2>&1; then
    if snap list yq >/dev/null 2>&1; then
      log "yq already installed; skipping"
    else
      # On first boot snapd may still be seeding; wait so the install works.
      snap wait system seed.loaded || true
      snap install yq || log "Couldn't install yq from snap; continuing without it"
    fi
  fi
}

# ---------------------------------------------------------------------------
# Automatic security updates
# ---------------------------------------------------------------------------
enable_security_updates() {
  if [ "${SECURITY_UPDATES}" != "true" ]; then
    log "Leaving unattended-upgrades as it is"
    return 0
  fi
  log "Making sure automatic security updates are on"
  apt_install unattended-upgrades
  cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
}

# ---------------------------------------------------------------------------
# Swap file (optional)
# ---------------------------------------------------------------------------
setup_swap() {
  if [ -z "${SWAP_SIZE}" ]; then
    return 0
  fi
  if [ -n "$(swapon --show=NAME --noheadings)" ]; then
    log "Swap is already active; skipping"
    return 0
  fi
  log "Creating a ${SWAP_SIZE} swap file at /swapfile"
  fallocate -l "${SWAP_SIZE}" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
}

# ---------------------------------------------------------------------------
# Amazon Time Sync (optional)
# ---------------------------------------------------------------------------
setup_time_sync() {
  if [ "${AMAZON_TIME_SYNC}" != "true" ]; then
    return 0
  fi
  log "Switching time sync to chrony with the Amazon Time Sync Service"
  apt_install chrony
  mkdir -p /etc/chrony/sources.d
  echo "server 169.254.169.123 prefer iburst minpoll 4 maxpoll 4" \
    >/etc/chrony/sources.d/amazon-time-sync.sources
  chronyc reload
