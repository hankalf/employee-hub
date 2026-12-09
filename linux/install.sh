#!/usr/bin/env bash
# Employee Hub installer for a Linux desktop (Ubuntu, Linux Mint, Debian, Fedora, and others with systemd).
#
#   sudo bash install.sh                 asks what you want and sets it up
#   sudo bash install.sh --help          every option
#
# Safe to run again: it updates the program and keeps your tiles, settings and passwords.

set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=linux/lib.sh
. "$SRC_DIR/linux/lib.sh"

NODE_MAJOR=24          # the Node.js release line to download (supported until 2028)
MIN_NODE_MAJOR=20

# A ready-made installer file (made by linux/build-usb.sh, for a USB stick) carries Node.js and the hub's
# components inside it, so nothing has to be downloaded. bundle.conf is written when that file is built.
VENDOR_DIR="$SRC_DIR/linux/vendor"
BUNDLE_VERSION=""; BUNDLE_BUILT=""; BUNDLE_DEFAULT_URL=""
# shellcheck disable=SC1091
if [ -r "$VENDOR_DIR/bundle.conf" ]; then . "$VENDOR_DIR/bundle.conf"; fi

usage() {
  local me=install.sh
  [ -n "${EMPLOYEE_HUB_BUNDLE_FILE:-}" ] && me=$(basename "$EMPLOYEE_HUB_BUNDLE_FILE")
  cat <<USAGE
Employee Hub installer

  sudo bash $me [options]

What to set up (asked if you don't say):
  --mode full       run the hub on this computer AND show the kiosk full screen on its monitor  (default)
  --mode server     run the hub on this computer only; other devices open it over the network
  --mode screen     only show a hub that runs elsewhere (needs --url)

Options:
  --port N               port the hub listens on (default 3000; 80 gives the shortest address)
  --url URL              for --mode screen: the hub to show, e.g. https://your-hub.up.railway.app
  --kiosk-user NAME      the desktop user whose screen shows the kiosk (default: you)
  --autologin            sign that user in automatically at power-on, so the kiosk survives a power cut
  --no-autologin         don't (default)
  --password PW          owner password for the admin area (otherwise you're asked, or one is made up)
  --node-version N       Node.js release line or exact version to download (default $NODE_MAJOR)
  --use-system-node      use the Node.js already on this computer instead of downloading one
  --no-firewall          don't open the port in the firewall
  --yes                  don't ask questions; use the defaults or what was chosen last time
  --uninstall [--purge]  remove the hub (--purge also deletes its data and settings)
  --help
USAGE
}

MODE=""; PORT=""; URL=""; KIOSK_USER=""; AUTOLOGIN=""; PASSWORD="${HUB_ADMIN_PASSWORD:-}"; NODE_VERSION=""
USE_SYSTEM_NODE=0; FIREWALL=""; ASSUME_YES=0; UNINSTALL=0; PURGE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE=${2:-}; shift 2 ;;
    --mode=*) MODE=${1#*=}; shift ;;
    --port) PORT=${2:-}; shift 2 ;;
    --port=*) PORT=${1#*=}; shift ;;
    --url) URL=${2:-}; shift 2 ;;
    --url=*) URL=${1#*=}; shift ;;
    --kiosk-user) KIOSK_USER=${2:-}; shift 2 ;;
    --kiosk-user=*) KIOSK_USER=${1#*=}; shift ;;
    --autologin) AUTOLOGIN=yes; shift ;;
    --no-autologin) AUTOLOGIN=no; shift ;;
    --password) PASSWORD=${2:-}; shift 2 ;;
    --password=*) PASSWORD=${1#*=}; shift ;;
    --node-version) NODE_VERSION=${2:-}; shift 2 ;;
    --node-version=*) NODE_VERSION=${1#*=}; shift ;;
    --use-system-node) USE_SYSTEM_NODE=1; shift ;;
    --no-firewall) FIREWALL=no; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --purge) PURGE=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) die "Unknown option: $1  (see --help)" ;;
  esac
done

[ "$(uname -s)" = "Linux" ] || die "This installer is for Linux."
[ "$(id -u)" -eq 0 ] || die "Please run it with sudo:  sudo bash install.sh"

INTERACTIVE=0
if [ "$ASSUME_YES" -eq 0 ] && [ -t 0 ] && [ -t 1 ]; then INTERACTIVE=1; fi

ask() { # prompt default -> answer in REPLY
  local prompt=$1 default=${2:-}
  if [ "$INTERACTIVE" -eq 1 ]; then
    read -r -p "$prompt${default:+ [$default]}: " REPLY || REPLY=""
    REPLY=${REPLY:-$default}
  else
    REPLY=$default
  fi
}
ask_yes_no() { # prompt default(y|n)
  local hint="y/N"; [ "$2" = "y" ] && hint="Y/n"
  ask "$1 ($hint)" ""
  case "${REPLY,,}" in y|yes) return 0 ;; n|no) return 1 ;; *) [ "$2" = "y" ] ;; esac
}

# ---------------------------------------------------------------------------------------------
# Uninstall
# ---------------------------------------------------------------------------------------------
if [ "$UNINSTALL" -eq 1 ]; then
  [ -x "$HUB_BIN_DIR/employee-hub" ] || die "The hub doesn't seem to be installed (no $HUB_BIN_DIR/employee-hub)."
  args=(uninstall)
  [ "$PURGE" -eq 1 ] && args+=(--purge)
  [ "$ASSUME_YES" -eq 1 ] && args+=(--yes)
  exec "$HUB_BIN_DIR/employee-hub" "${args[@]}"
fi

# ---------------------------------------------------------------------------------------------
# What are we setting up?
# ---------------------------------------------------------------------------------------------
load_install_conf
PREV_MODE=$HUB_MODE
PREV_PORT=$HUB_PORT
PREV_FIREWALL=$HUB_FIREWALL
MODE=${MODE:-$HUB_MODE}
PORT=${PORT:-${HUB_PORT:-3000}}
URL=${URL:-}
KIOSK_USER=${KIOSK_USER:-$HUB_KIOSK_USER}
AUTOLOGIN=${AUTOLOGIN:-$HUB_AUTOLOGIN}
FIREWALL=${FIREWALL:-${HUB_FIREWALL:-yes}}

guess_desktop_user() {
  local u=${SUDO_USER:-}
  if [ -n "$u" ] && [ "$u" != "root" ] && [ -d "$(user_home "$u")" ]; then echo "$u"; return; fi
  # the first ordinary account with a real login shell
  getent passwd | awk -F: '$3 >= 1000 && $3 < 60000 && $7 !~ /(nologin|false)$/ { print $1; exit }'
}

say ""
say "${_b}Employee Hub — setup for this computer${_0}"
[ -n "$BUNDLE_VERSION" ] && say "Installer version $BUNDLE_VERSION, made $BUNDLE_BUILT. Everything it needs is inside; nothing is downloaded."
say ""

if [ -z "$MODE" ]; then
  if [ "$INTERACTIVE" -eq 1 ]; then
    say "What should this computer do?"
    say "  1) Run the hub AND show the kiosk full screen on this computer's monitor"
    say "  2) Run the hub only (tablets, scanners and phones open it over the network)"
    say "  3) Only show a hub that runs somewhere else (for example on Railway)"
    ask "Choose 1, 2 or 3" "1"
    case "$REPLY" in 2) MODE=server ;; 3) MODE=screen ;; *) MODE=full ;; esac
  else
    if [ -n "$(guess_desktop_user)" ]; then MODE=full; else MODE=server; fi
  fi
fi
case "$MODE" in full|server|screen) ;; *) die "--mode must be full, server or screen." ;; esac

WANT_SERVER=0; WANT_SCREEN=0
[ "$MODE" != "screen" ] && WANT_SERVER=1
[ "$MODE" != "server" ] && WANT_SCREEN=1

case "$PORT" in ''|*[!0-9]*) die "--port must be a number." ;; esac
{ [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ]; } || die "--port must be between 1 and 65535."

if [ "$WANT_SERVER" -eq 1 ]; then
  have systemctl || die "This computer doesn't use systemd, which the installer needs to keep the hub running."
  # EMPLOYEE_HUB_SKIP_SYSTEMD_CHECK is for building images and tests, where systemd isn't running yet.
  if [ ! -d /run/systemd/system ] && [ -z "${EMPLOYEE_HUB_SKIP_SYSTEMD_CHECK:-}" ]; then
    die "systemd isn't running here (is this a container?). The installer needs it to keep the hub running."
  fi
fi

if [ "$MODE" = "screen" ]; then
  URL=${URL:-$HUB_KIOSK_URL}
  if [ -z "$URL" ] && [ "$INTERACTIVE" -eq 1 ]; then
    if [ -n "$BUNDLE_DEFAULT_URL" ]; then ask "Web address of the hub to show" "$BUNDLE_DEFAULT_URL"
    else ask "Web address of the hub to show (e.g. https://your-hub.up.railway.app)" ""; fi
    URL=$REPLY
  fi
  URL=${URL:-$BUNDLE_DEFAULT_URL}
  [ -n "$URL" ] || die "--mode screen needs --url with the hub's web address."
  case "$URL" in http://*|https://*) ;; *) URL="https://$URL" ;; esac
  case "$URL" in *[\"\$\`\\\ ]*) die "That web address has characters that don't belong in one (quotes, spaces, \$ or \\)." ;; esac
fi

if [ "$WANT_SCREEN" -eq 1 ]; then
  KIOSK_USER=${KIOSK_USER:-$(guess_desktop_user)}
  if [ -z "$KIOSK_USER" ] || ! getent passwd "$KIOSK_USER" >/dev/null; then
    if [ "$MODE" = "full" ]; then
      warn "Couldn't work out which desktop user should show the kiosk, so only the hub itself is being set up."
      warn "Run again with --kiosk-user NAME to add the kiosk screen."
      MODE=server; WANT_SCREEN=0; KIOSK_USER=""
    else
      die "Which desktop user should show the kiosk? Add --kiosk-user NAME."
    fi
  fi
fi

if [ "$WANT_SCREEN" -eq 1 ] && [ -z "$AUTOLOGIN" ]; then
  if [ "$INTERACTIVE" -eq 1 ]; then
    say ""
    say "After a power cut, should this computer sign \"$KIOSK_USER\" in by itself so the kiosk comes back"
    say "without anyone typing a password? (Anyone who switches it on then gets that user's desktop.)"
    if ask_yes_no "Sign in automatically at power-on?" n; then AUTOLOGIN=yes; else AUTOLOGIN=no; fi
  else
    AUTOLOGIN=no
  fi
fi

# ---------------------------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------------------------
fetch() { # url [output file]; prints to stdout without a file
  if have curl; then
    if [ $# -ge 2 ]; then curl -fsSL --retry 3 --connect-timeout 20 -o "$2" "$1"; else curl -fsSL --retry 3 --connect-timeout 20 "$1"; fi
  elif have wget; then
    if [ $# -ge 2 ]; then wget -q -O "$2" "$1"; else wget -q -O - "$1"; fi
  else
    return 127
  fi
}

pkg_install() { # best effort; returns non-zero when nothing could be installed
  if have apt-get; then DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" >/dev/null 2>&1
  elif have dnf; then dnf install -y "$@" >/dev/null 2>&1
  elif have zypper; then zypper --non-interactive install "$@" >/dev/null 2>&1
  elif have pacman; then pacman -S --noconfirm --needed "$@" >/dev/null 2>&1
  else return 1; fi
}

node_major_of() { "$1" -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0; }

NODE_BIN=""
# Run from a ready-made installer file, the files are unpacked to a temporary folder that is gone afterwards,
# so there is no folder to update from later: "employee-hub update" then says to run a newer installer file.
KEPT_SOURCE_DIR=$SRC_DIR
[ -n "${EMPLOYEE_HUB_BUNDLE_FILE:-}" ] && KEPT_SOURCE_DIR=""
install_node() {
  local sys major arch base sums ext file version tmp want
  if [ "$USE_SYSTEM_NODE" -eq 1 ]; then
    sys=$(command -v node || true)
    [ -n "$sys" ] || die "--use-system-node: no \"node\" command found."
    major=$(node_major_of "$sys")
    [ "$major" -ge "$MIN_NODE_MAJOR" ] || die "The Node.js on this computer is version $major; the hub needs $MIN_NODE_MAJOR or newer."
    have npm || die "--use-system-node: \"npm\" is missing. Install it, or let the installer download Node.js."
    NODE_BIN=$(readlink -f "$sys")
    ok "Using the Node.js already installed ($("$NODE_BIN" -v))"
    return
  fi

  case "$(uname -m)" in
    x86_64|amd64) arch=x64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) die "No ready-made Node.js for this kind of processor ($(uname -m)). Install Node.js $MIN_NODE_MAJOR or newer yourself, then run again with --use-system-node." ;;
  esac
  have tar || die "Need \"tar\"."
  if [ -z "$NODE_VERSION" ] && install_bundled_node "$arch"; then return; fi
  have curl || have wget || pkg_install curl || die "Need \"curl\" to download Node.js. Install it (e.g. sudo apt install curl) and run again."

  want=${NODE_VERSION:-$NODE_MAJOR}
  case "$want" in
    *.*.*) base="https://nodejs.org/dist/v${want#v}" ;;
    *) base="https://nodejs.org/dist/latest-v${want#v}.x" ;;
  esac
  if have xz; then ext=tar.xz; else ext=tar.gz; fi

  step "Getting Node.js (the engine the hub runs on)"
  if ! sums=$(fetch "$base/SHASUMS256.txt"); then
    sys=$(command -v node || true)
    if [ -n "$sys" ] && [ "$(node_major_of "$sys")" -ge "$MIN_NODE_MAJOR" ] && have npm; then
      warn "Couldn't reach nodejs.org, so the Node.js already on this computer is used instead."
      NODE_BIN=$(readlink -f "$sys"); return
    fi
    die "Couldn't download Node.js from nodejs.org. Check the internet connection and run the installer again."
  fi
  file=$(printf '%s\n' "$sums" | awk -v suffix="-linux-$arch.$ext" '{ n = $2; sub(/^\*/, "", n); if (substr(n, length(n) - length(suffix) + 1) == suffix) { print n; exit } }')
  [ -n "$file" ] || die "nodejs.org has no Node.js $want for this computer."
  version=${file#node-}; version=${version%%-linux-*}

  if [ -x "$HUB_RUNTIME_DIR/bin/node" ] && [ "$("$HUB_RUNTIME_DIR/bin/node" -v 2>/dev/null)" = "$version" ]; then
    NODE_BIN=$HUB_RUNTIME_DIR/bin/node
    ok "Node.js $version is already here"
    return
  fi

  tmp=$(mktemp -d)
  fetch "$base/$file" "$tmp/$file" || { rm -rf "$tmp"; die "The Node.js download failed. Run the installer again."; }
  if have sha256sum; then
    (cd "$tmp" && printf '%s\n' "$sums" | grep " $file\$" | sha256sum -c - >/dev/null 2>&1) || { rm -rf "$tmp"; die "The Node.js download was damaged (checksum mismatch). Run the installer again."; }
  fi
  unpack_node "$tmp/$file" "$version" || { rm -rf "$tmp"; die "The downloaded Node.js doesn't run here (very old Linux?). Install Node.js $MIN_NODE_MAJOR or newer yourself and use --use-system-node."; }
  rm -rf "$tmp"
}

# Put a Node.js archive in place as the hub's own runtime. Fails, leaving things as they were, if it doesn't run here.
unpack_node() { # archive version
  rm -rf "$HUB_RUNTIME_DIR.new"
  mkdir -p "$HUB_RUNTIME_DIR.new"
  if ! tar -xf "$1" -C "$HUB_RUNTIME_DIR.new" --strip-components=1 --no-same-owner 2>/dev/null \
    || ! "$HUB_RUNTIME_DIR.new/bin/node" -e 'process.exit(0)' 2>/dev/null; then
    rm -rf "$HUB_RUNTIME_DIR.new"
    return 1
  fi
  rm -rf "$HUB_RUNTIME_DIR.old"
  [ -d "$HUB_RUNTIME_DIR" ] && mv "$HUB_RUNTIME_DIR" "$HUB_RUNTIME_DIR.old"
  mv "$HUB_RUNTIME_DIR.new" "$HUB_RUNTIME_DIR"
  rm -rf "$HUB_RUNTIME_DIR.old"
  NODE_BIN=$HUB_RUNTIME_DIR/bin/node
  ok "Node.js $2 installed in $HUB_RUNTIME_DIR"
}

# The Node.js carried inside a ready-made installer file. Returns non-zero when there is none for this
# computer (or it can't be used), and the caller downloads one instead.
install_bundled_node() { # arch
  local file name version
  file=$(find "$VENDOR_DIR" -maxdepth 1 -name "node-v*-linux-$1.tar.*" 2>/dev/null | sort | tail -n1)
  [ -n "$file" ] || return 1
  name=$(basename "$file")
  version=${name#node-}; version=${version%%-linux-*}
  case "$name" in *.tar.xz) have xz || { warn "The Node.js inside this installer needs the \"xz\" tool, which is missing; downloading Node.js instead."; return 1; } ;; esac
  if [ -x "$HUB_RUNTIME_DIR/bin/node" ] && [ "$("$HUB_RUNTIME_DIR/bin/node" -v 2>/dev/null)" = "$version" ]; then
    NODE_BIN=$HUB_RUNTIME_DIR/bin/node
    ok "Node.js $version is already here"
    return 0
  fi
  step "Installing Node.js $version (the engine the hub runs on) from this installer"
  if have sha256sum && [ -r "$VENDOR_DIR/SHASUMS256.txt" ]; then
    (cd "$VENDOR_DIR" && grep " $name\$" SHASUMS256.txt | sha256sum -c - >/dev/null 2>&1) \
      || die "The Node.js inside this installer is damaged. Copy the installer file again (the copy may have been cut short) and run it again."
  fi
  if ! unpack_node "$file" "$version"; then
    warn "The Node.js inside this installer doesn't run on this computer; downloading one instead."
    return 1
  fi
}

install_app() {
  local node_dir
  node_dir=$(dirname "$NODE_BIN")
  case "$SRC_DIR/" in "$HUB_PREFIX"/*) die "Run the installer from the folder you downloaded, not from $HUB_PREFIX." ;; esac
  [ -f "$SRC_DIR/server.js" ] && [ -f "$SRC_DIR/package-lock.json" ] || die "The hub's files are missing next to the installer ($SRC_DIR). Download the whole folder again."

  step "Installing the hub into $HUB_APP_DIR"
  rm -rf "$HUB_PREFIX/app.new"
  mkdir -p "$HUB_PREFIX/app.new"
  # A ready-made installer brings the hub's components (node_modules) with it; a plain copy of the
  # source folder downloads them.
  local bundled=0
  if [ -n "$BUNDLE_VERSION" ] && [ -d "$SRC_DIR/node_modules/express" ]; then bundled=1; fi
  (cd "$SRC_DIR" && tar -cf - --exclude=./node_modules --exclude=./storage --exclude=./.git --exclude=./.github --exclude=./.env --exclude=./test --exclude=./linux/vendor --exclude=./dist .) \
    | tar -xf - -C "$HUB_PREFIX/app.new" --no-same-owner
  if [ "$bundled" -eq 1 ]; then
    (cd "$SRC_DIR" && tar -cf - ./node_modules) | tar -xf - -C "$HUB_PREFIX/app.new" --no-same-owner
  elif ! (cd "$HUB_PREFIX/app.new" && PATH="$node_dir:$PATH" npm ci --omit=dev --ignore-scripts --no-audit --no-fund >"$HUB_PREFIX/npm-install.log" 2>&1); then
    tail -n 15 "$HUB_PREFIX/npm-install.log" >&2 || true
    rm -rf "$HUB_PREFIX/app.new"
    die "Couldn't download the hub's components (see above). Check the internet connection and run the installer again. The version already installed, if any, is untouched."
  fi
  rm -f "$HUB_PREFIX/npm-install.log"
  chown -R root:root "$HUB_PREFIX/app.new"
  chmod -R go-w "$HUB_PREFIX/app.new"
  rm -rf "$HUB_PREFIX/app.old"
  [ -d "$HUB_APP_DIR" ] && mv "$HUB_APP_DIR" "$HUB_PREFIX/app.old"
  mv "$HUB_PREFIX/app.new" "$HUB_APP_DIR"
  rm -rf "$HUB_PREFIX/app.old"
  ok "Hub version $("$NODE_BIN" "$HUB_APP_DIR/lib/cli.js" version) installed"
}

GENERATED_PASSWORD=""
write_env_file() {
  install -d -m 755 "$HUB_ETC_DIR"
  if [ -f "$HUB_ENV_FILE" ]; then
    # Keep everything; only the port follows what was asked for this time.
    printf '%s\n' "$PORT" | "$NODE_BIN" "$HUB_APP_DIR/lib/cli.js" set-env "$HUB_ENV_FILE" PORT
    if [ -n "$PASSWORD" ]; then printf '%s\n' "$PASSWORD" | "$NODE_BIN" "$HUB_APP_DIR/lib/cli.js" set-env "$HUB_ENV_FILE" ADMIN_PASSWORD; fi
  else
    if [ -z "$PASSWORD" ] && [ "$INTERACTIVE" -eq 1 ]; then
      say ""
      say "Choose the owner password for the admin area (username: admin). At least 8 characters."
      while :; do
        read -r -s -p "Password: " PASSWORD || PASSWORD=""; echo
        [ "${#PASSWORD}" -ge 8 ] || { warn "That's shorter than 8 characters."; continue; }
        read -r -s -p "Again:    " REPLY || REPLY=""; echo
        [ "$PASSWORD" = "$REPLY" ] && break
        warn "Those didn't match. Try again."
      done
    fi
    if [ -z "$PASSWORD" ]; then
      PASSWORD=$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n' | cut -c1-16)
      GENERATED_PASSWORD=$PASSWORD
    fi
    case "$PASSWORD" in *$'\n'*|*$'\r'*) die "The password can't contain line breaks." ;; esac
    umask 027
    {
      echo "# Employee Hub settings. One NAME=\"value\" per line; everything after = is taken as written."
      echo "# After changing anything here:  sudo employee-hub restart"
      echo "#"
      echo "# Owner password for the admin area (username: admin). Change it with:  sudo employee-hub password"
      printf 'ADMIN_PASSWORD="%s"\n' "$PASSWORD"
      echo "# Port the hub listens on. Change it by running the installer again with --port."
      printf 'PORT="%s"\n' "$PORT"
      echo "#"
      echo "# Optional:"
      echo "# PUBLIC_URL=\"http://192.168.1.50:3000\"   the address in the QR code, if the automatic one is wrong"
      echo "# MONDAY_API_TOKEN=\"\"                      only for alerts sent to a monday.com board"
      echo "# HOST=\"127.0.0.1\"                         only this computer may open the hub (no tablets or phones)"
      echo "# TRUST_PROXY=\"1\"                          only if you put Caddy/nginx in front of the hub for https"
    } > "$HUB_ENV_FILE"
    umask 022
  fi
  chown "root:$HUB_SERVICE_USER" "$HUB_ENV_FILE"
  chmod 640 "$HUB_ENV_FILE"
}

install_service() {
  local nologin extra=""
  if ! getent passwd "$HUB_SERVICE_USER" >/dev/null; then
    nologin=$(command -v nologin || echo /usr/sbin/nologin)
    useradd --system --user-group --home-dir "$HUB_DATA_DIR" --no-create-home --shell "$nologin" "$HUB_SERVICE_USER"
  fi
  install -d -o "$HUB_SERVICE_USER" -g "$HUB_SERVICE_USER" -m 750 "$HUB_DATA_DIR"
  write_env_file
  [ "$PORT" -lt 1024 ] && extra="AmbientCapabilities=CAP_NET_BIND_SERVICE"$'\n'"CapabilityBoundingSet=CAP_NET_BIND_SERVICE"
  awk -v user="$HUB_SERVICE_USER" -v app="$HUB_APP_DIR" -v envf="$HUB_ENV_FILE" -v data="$HUB_DATA_DIR" -v node="$NODE_BIN" -v extra="$extra" '
    { gsub(/@USER@/, user); gsub(/@APP_DIR@/, app); gsub(/@ENV_FILE@/, envf); gsub(/@DATA_DIR@/, data); gsub(/@NODE@/, node) }
    /^@EXTRA@$/ { if (extra != "") print extra; next }
    { print }
  ' "$SRC_DIR/linux/employee-hub.service.in" > "$HUB_UNIT_FILE"
  chmod 644 "$HUB_UNIT_FILE"
  systemctl daemon-reload
  systemctl enable "$HUB_SERVICE.service" >/dev/null 2>&1
  systemctl restart "$HUB_SERVICE.service"
}

wait_for_hub() {
  for _ in $(seq 1 40); do
    if "$NODE_BIN" -e 'fetch("http://127.0.0.1:" + process.argv[1] + "/healthz", { signal: AbortSignal.timeout(2000) }).then((r) => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))' "$PORT" 2>/dev/null; then return 0; fi
    sleep 0.5
  done
  return 1
}

open_firewall() {
  [ "$FIREWALL" = "yes" ] || return 0
  if have ufw && ufw status 2>/dev/null | grep -q "^Status: active"; then
    ufw allow "$PORT/tcp" comment "Employee Hub" >/dev/null 2>&1 && ok "Opened port $PORT in the firewall (ufw)"
  elif have firewall-cmd && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port="$PORT/tcp" >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 && ok "Opened port $PORT in the firewall (firewalld)"
  fi
  return 0
}

install_commands() {
  install -d -m 755 "$HUB_LIB_DIR" "$HUB_ETC_DIR"
  install -m 644 "$SRC_DIR/linux/lib.sh" "$HUB_LIB_DIR/lib.sh"
  install -m 755 "$SRC_DIR/linux/employee-hub" "$HUB_BIN_DIR/employee-hub"
}

find_kiosk_browser() { # prints the browser the kiosk would use, or nothing
  local b
  for b in chromium chromium-browser google-chrome google-chrome-stable brave-browser microsoft-edge microsoft-edge-stable vivaldi firefox firefox-esr; do
    if have "$b" || [ -x "/snap/bin/$b" ]; then echo "$b"; return; fi
  done
  if have flatpak; then
    for b in org.chromium.Chromium com.google.Chrome com.brave.Browser org.mozilla.firefox; do
      flatpak info "$b" >/dev/null 2>&1 && { echo "$b"; return; }
    done
  fi
}

KIOSK_URL=""
install_screen() {
  local base path browser admin_url
  step "Setting up the kiosk screen for \"$KIOSK_USER\""
  if [ "$MODE" = "screen" ]; then
    base=${URL%%\?*}; base=${base%/}
    path=${base#*://}; case "$path" in */*) ;; *) base="$base/kiosk" ;; esac   # just a site name: go to its kiosk page
    case "$URL" in *\?*) KIOSK_URL="$base?${URL#*\?}" ;; *) KIOSK_URL="$base" ;; esac
    admin_url="${URL%%\?*}"; admin_url="${admin_url%/}"; admin_url="${admin_url%/kiosk}/admin"
  else
    KIOSK_URL="http://localhost:$PORT/kiosk"
    admin_url="http://localhost:$PORT/admin"
  fi
  case "$KIOSK_URL" in *kiosk=*) ;; *\?*) KIOSK_URL="$KIOSK_URL&kiosk=1" ;; *) KIOSK_URL="$KIOSK_URL?kiosk=1" ;; esac

  install -m 755 "$SRC_DIR/linux/employee-hub-kiosk" "$HUB_BIN_DIR/employee-hub-kiosk"
  if [ -f "$HUB_KIOSK_CONF" ]; then
    # keep the person's own edits; only the address follows this run
    if grep -q '^KIOSK_URL=' "$HUB_KIOSK_CONF"; then
      awk -v line="KIOSK_URL=\"$KIOSK_URL\"" '/^KIOSK_URL=/ { print line; next } { print }' "$HUB_KIOSK_CONF" > "$HUB_KIOSK_CONF.new" && cat "$HUB_KIOSK_CONF.new" > "$HUB_KIOSK_CONF" && rm -f "$HUB_KIOSK_CONF.new"
    else
      printf 'KIOSK_URL="%s"\n' "$KIOSK_URL" >> "$HUB_KIOSK_CONF"
    fi
  else
    {
      echo "# Settings for the kiosk screen on this computer. After changing them:  employee-hub kiosk restart"
      printf 'KIOSK_URL="%s"\n' "$KIOSK_URL"
      echo "# Which browser to use. Empty = pick Chromium, Chrome, Brave, Edge or Firefox automatically."
      echo "#KIOSK_BROWSER=\"\""
      echo "# 1 = stop this computer blanking or locking the screen while the kiosk is showing. 0 = leave power settings alone."
      echo "#KIOSK_KEEP_AWAKE=1"
      echo "# 1 = hide the mouse pointer when it isn't moving (needs the \"unclutter\" package; X11 only)."
      echo "#KIOSK_HIDE_CURSOR=0"
      echo "# Extra options passed to the browser."
      echo "#KIOSK_EXTRA_FLAGS=\"\""
    } > "$HUB_KIOSK_CONF"
  fi
  chmod 644 "$HUB_KIOSK_CONF"

  install -D -m 644 "$SRC_DIR/linux/employee-hub.svg" "$HUB_ICON_FILE"
  install -d -m 755 "$HUB_APPS_DIR"
  cat > "$HUB_APPS_DIR/employee-hub-kiosk.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Employee Hub Kiosk
Comment=Show the Employee Hub full screen
Exec=$HUB_BIN_DIR/employee-hub-kiosk
Icon=employee-hub
Terminal=false
Categories=Office;
DESKTOP
  cat > "$HUB_APPS_DIR/employee-hub-admin.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Employee Hub Admin
Comment=Set up the tiles, notes and look of the Employee Hub
Exec=xdg-open $admin_url
Icon=employee-hub
Terminal=false
Categories=Office;
DESKTOP
  have update-desktop-database && update-desktop-database "$HUB_APPS_DIR" >/dev/null 2>&1 || true

  install_autostart "$KIOSK_USER"
  ok "The kiosk starts when \"$KIOSK_USER\" logs in"

  browser=$(find_kiosk_browser)
  if [ -z "$browser" ]; then
    warn "No web browser found for the kiosk. Trying to install Chromium…"
    if pkg_install chromium || pkg_install chromium-browser || pkg_install firefox; then browser=$(find_kiosk_browser); fi
  fi
  if [ -n "$browser" ]; then ok "The kiosk will use: $browser"
  else warn "Please install Chromium, Chrome or Firefox; the kiosk needs one of them."; fi

  if [ "$AUTOLOGIN" = "yes" ]; then
    if enable_autologin "$KIOSK_USER"; then ok "\"$KIOSK_USER\" is signed in automatically at power-on"
    else warn "Couldn't set up automatic sign-in on this desktop."; autologin_manual_help "$KIOSK_USER"; fi
  fi
}

# ---------------------------------------------------------------------------------------------
# Do it
# ---------------------------------------------------------------------------------------------
install_commands

if [ "$WANT_SERVER" -eq 1 ]; then
  install -d -m 755 "$HUB_PREFIX"
  install_node
  install_app
  step "Starting the hub (and making it start with the computer)"
  install_service
  if wait_for_hub; then
    ok "The hub is running on port $PORT"
  else
    warn "The hub didn't answer on port $PORT. The last lines of its log:"
    journalctl -u "$HUB_SERVICE" -n 20 --no-pager 2>/dev/null >&2 || true
    # record what was set up so far, so "employee-hub logs" and "status" work while this is sorted out
    HUB_MODE=${PREV_MODE:-server}; HUB_PORT=$PORT; HUB_SOURCE_DIR=$KEPT_SOURCE_DIR; HUB_NODE_BIN=$NODE_BIN; HUB_FIREWALL=$FIREWALL
    save_install_conf
    die "Fix the problem above (is another program using port $PORT? try --port 3001) and run the installer again."
  fi
  # moved to another port: take back the opening for the old one
  if [ -n "$PREV_PORT" ] && [ "$PREV_PORT" != "$PORT" ] && [ "$PREV_FIREWALL" = "yes" ]; then close_firewall "$PREV_PORT"; fi
  open_firewall
elif [ "$PREV_MODE" = "full" ] || [ "$PREV_MODE" = "server" ]; then
  warn "The hub that was running on this computer is left as it is. To remove it: sudo employee-hub uninstall"
fi

if [ "$WANT_SCREEN" -eq 1 ]; then
  install_screen
elif [ -n "$HUB_KIOSK_USER" ]; then
  # switched from a mode with a screen to server-only
  remove_autostart "$HUB_KIOSK_USER"
  rm -f "$HUB_APPS_DIR/employee-hub-kiosk.desktop"
fi

HUB_MODE=$MODE; HUB_PORT=$PORT; HUB_KIOSK_USER=$KIOSK_USER; HUB_KIOSK_URL=${URL:-}; HUB_SOURCE_DIR=$KEPT_SOURCE_DIR
HUB_AUTOLOGIN=$AUTOLOGIN; HUB_NODE_BIN=$NODE_BIN; HUB_FIREWALL=$FIREWALL
save_install_conf

# ---------------------------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------------------------
say ""
say "${_g}${_b}Done.${_0}"
say ""
if [ "$WANT_SERVER" -eq 1 ]; then
  say "${_b}On this computer${_0}"
  say "   Kiosk:  http://localhost:$PORT/kiosk"
  say "   Admin:  http://localhost:$PORT/admin     (username: admin)"
  ips=$(lan_ips || true)
  if [ -n "$ips" ]; then
    say ""
    say "${_b}From tablets, scanners and phones on the same network${_0}"
    for ip in $ips; do say "   $(url_for_ip "$ip" "$PORT")/kiosk     (admin: $(url_for_ip "$ip" "$PORT")/admin)"; done
    say "   Tip: in your router, reserve this computer's address so it never changes."
  fi
  if [ -n "$GENERATED_PASSWORD" ]; then
    say ""
    say "${_b}Owner password (write it down, it is not shown again):${_0}  $GENERATED_PASSWORD"
    say "   Change it any time with:  sudo employee-hub password"
  fi
  say ""
  say "The hub starts by itself whenever this computer is switched on."
fi
if [ "$WANT_SCREEN" -eq 1 ]; then
  [ "$WANT_SERVER" -eq 1 ] && say ""
  say "${_b}Kiosk screen${_0}"
  say "   Shows:  $KIOSK_URL"
  say "   It opens full screen each time \"$KIOSK_USER\" logs in. To see it now, log out and back in,"
  say "   or open \"Employee Hub Kiosk\" from the applications menu."
  say "   To leave the kiosk: press Alt+F4, and Alt+F4 again when it comes back."
  say "   From another computer or a terminal:  employee-hub kiosk stop"
  [ "$AUTOLOGIN" = "yes" ] || say "   For the kiosk to come back by itself after a power cut, run:  sudo employee-hub autologin on"
fi
say ""
if [ "$WANT_SERVER" -eq 1 ]; then say "Everyday commands:  employee-hub status | restart | logs | backup | update | help"
else say "Everyday commands:  employee-hub status | kiosk stop | kiosk start | update | help"; fi
say ""
