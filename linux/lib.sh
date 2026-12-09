# shellcheck shell=bash
# shellcheck disable=SC2034   # the names below are used by the scripts that source this file
# Shared by the installer (linux/install.sh) and the `employee-hub` command. Not run on its own.

HUB_SERVICE=employee-hub
HUB_SERVICE_USER=employee-hub
HUB_PREFIX=/opt/employee-hub
HUB_APP_DIR=$HUB_PREFIX/app
HUB_RUNTIME_DIR=$HUB_PREFIX/runtime
HUB_DATA_DIR=/var/lib/employee-hub
HUB_ETC_DIR=/etc/employee-hub
HUB_ENV_FILE=$HUB_ETC_DIR/hub.env
HUB_CONF_FILE=$HUB_ETC_DIR/install.conf
HUB_KIOSK_CONF=$HUB_ETC_DIR/kiosk.conf
HUB_UNIT_FILE=/etc/systemd/system/$HUB_SERVICE.service
HUB_BIN_DIR=/usr/local/bin
HUB_LIB_DIR=/usr/local/lib/employee-hub
HUB_APPS_DIR=/usr/share/applications
HUB_ICON_FILE=/usr/share/icons/hicolor/scalable/apps/employee-hub.svg
# Tests point this at a scratch folder so display-manager files can be edited without touching the real ones.
HUB_ROOT=${HUB_TEST_ROOT:-}

if [ -t 1 ]; then _b=$'\033[1m'; _r=$'\033[31m'; _y=$'\033[33m'; _g=$'\033[32m'; _0=$'\033[0m'; else _b=""; _r=""; _y=""; _g=""; _0=""; fi
say()  { printf '%s\n' "$*"; }
step() { printf '%s==>%s %s\n' "$_b" "$_0" "$*"; }
ok()   { printf '%s ✓%s %s\n' "$_g" "$_0" "$*"; }
warn() { printf '%s !%s %s\n' "$_y" "$_0" "$*" >&2; }
die()  { printf '%sError:%s %s\n' "$_r" "$_0" "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

# Settings remembered between runs (mode, port, kiosk user…). Written by us, read back with `source`.
load_install_conf() {
  HUB_MODE=""; HUB_PORT=""; HUB_KIOSK_USER=""; HUB_KIOSK_URL=""; HUB_SOURCE_DIR=""; HUB_AUTOLOGIN=""; HUB_NODE_BIN=""; HUB_FIREWALL=""
  # shellcheck disable=SC1090
  [ -r "$HUB_CONF_FILE" ] && . "$HUB_CONF_FILE"
  return 0
}
save_install_conf() {
  install -d -m 755 "$HUB_ETC_DIR"
  {
    echo "# Written by the Employee Hub installer. Change things by running the installer again."
    printf 'HUB_MODE=%q\n' "$HUB_MODE"
    printf 'HUB_PORT=%q\n' "$HUB_PORT"
    printf 'HUB_KIOSK_USER=%q\n' "$HUB_KIOSK_USER"
    printf 'HUB_KIOSK_URL=%q\n' "$HUB_KIOSK_URL"
    printf 'HUB_SOURCE_DIR=%q\n' "$HUB_SOURCE_DIR"
    printf 'HUB_AUTOLOGIN=%q\n' "$HUB_AUTOLOGIN"
    printf 'HUB_NODE_BIN=%q\n' "$HUB_NODE_BIN"
    printf 'HUB_FIREWALL=%q\n' "$HUB_FIREWALL"
  } > "$HUB_CONF_FILE"
  chmod 644 "$HUB_CONF_FILE"
}

user_home() { getent passwd "$1" | cut -d: -f6; }
user_group() { id -gn "$1"; }

# This computer's addresses on the network, one per line (192.168.1.50 …). Docker and other virtual ones left out.
lan_ips() {
  if have ip; then
    ip -4 -o addr show scope global 2>/dev/null | awk '$2 !~ /^(docker|br-|veth|virbr|vmnet|vboxnet|zt|tun|tap|wg|podman|cni|lxc|lxd)/ { sub(/\/.*/, "", $4); print $4 }'
  elif have hostname; then
    hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+\.' || true
  fi
}
url_for_ip() { # ip port
  if [ "$2" = "80" ]; then printf 'http://%s' "$1"; else printf 'http://%s:%s' "$1" "$2"; fi
}

# ---------------------------------------------------------------------------------------------
# Signing the kiosk user in automatically at power-on (so the kiosk comes back after a power cut)
# ---------------------------------------------------------------------------------------------

# Set key=value inside [section] of an ini file, replacing an existing or commented-out line.
ini_set() { # file section key value
  local file=$1 section=$2 key=$3 value=$4 tmp
  [ -f "$file" ] || : > "$file"
  tmp=$(mktemp)
  awk -v section="$section" -v key="$key" -v value="$value" '
    function emit() { if (insec && !done) { print key "=" value; done = 1 } }
    /^[[:space:]]*\[/ {
      emit()
      insec = ($0 ~ ("^[[:space:]]*\\[" section "\\][[:space:]]*$"))
      if (insec) found = 1
      print; next
    }
    insec && $0 ~ ("^[[:space:]]*#?[[:space:]]*" key "[[:space:]]*=") {
      if (!done) { print key "=" value; done = 1 }
      next
    }
    { print }
    END { emit(); if (!found) { print ""; print "[" section "]"; print key "=" value } }
  ' "$file" > "$tmp"
  cat "$tmp" > "$file"   # (not mv) so the file keeps its owner and permissions
  rm -f "$tmp"
}
ini_get() { # file section key
  [ -f "$1" ] || return 0
  awk -v section="$2" -v key="$3" '
    /^[[:space:]]*\[/ { insec = ($0 ~ ("^[[:space:]]*\\[" section "\\][[:space:]]*$")); next }
    insec && $0 ~ ("^[[:space:]]*" key "[[:space:]]*=") { sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print; exit }
  ' "$1"
}

# gdm | lightdm | sddm | "" (unknown)
detect_display_manager() {
  local name=""
  if [ -r "$HUB_ROOT/etc/X11/default-display-manager" ]; then
    name=$(basename "$(head -n1 "$HUB_ROOT/etc/X11/default-display-manager")")
  elif [ -L "$HUB_ROOT/etc/systemd/system/display-manager.service" ]; then
    name=$(basename "$(readlink "$HUB_ROOT/etc/systemd/system/display-manager.service")" .service)
  fi
  case "$name" in
    gdm|gdm3) echo gdm ;;
    lightdm) echo lightdm ;;
    sddm) echo sddm ;;
    *) echo "" ;;
  esac
}

gdm_conf_file() {
  local f
  for f in "$HUB_ROOT/etc/gdm3/custom.conf" "$HUB_ROOT/etc/gdm/custom.conf"; do [ -f "$f" ] && { echo "$f"; return; }; done
  for f in "$HUB_ROOT/etc/gdm3" "$HUB_ROOT/etc/gdm"; do [ -d "$f" ] && { echo "$f/custom.conf"; return; }; done
  echo ""
}

sddm_session_name() {
  local d f
  for f in plasma plasmawayland plasmax11; do
    for d in "$HUB_ROOT/usr/share/wayland-sessions" "$HUB_ROOT/usr/share/xsessions"; do
      [ -f "$d/$f.desktop" ] && { echo "$f"; return; }
    done
  done
  for d in "$HUB_ROOT/usr/share/wayland-sessions" "$HUB_ROOT/usr/share/xsessions"; do
    for f in "$d"/*.desktop; do [ -f "$f" ] && { basename "$f" .desktop; return; }; done
  done
  echo ""
}

LIGHTDM_DROPIN=etc/lightdm/lightdm.conf.d/50-employee-hub-autologin.conf
SDDM_DROPIN=etc/sddm.conf.d/50-employee-hub-autologin.conf

# Returns 0 when it was set up, 1 when this computer's login screen isn't one we know how to change.
enable_autologin() { # user
  local user=$1 dm conf session g
  dm=$(detect_display_manager)
  case "$dm" in
    gdm)
      conf=$(gdm_conf_file)
      [ -n "$conf" ] || return 1
      [ -f "$conf" ] && [ ! -f "$conf.before-employee-hub" ] && cp -p "$conf" "$conf.before-employee-hub"
      ini_set "$conf" daemon AutomaticLoginEnable true
      ini_set "$conf" daemon AutomaticLogin "$user"
      ;;
    lightdm)
      install -d -m 755 "$HUB_ROOT/$(dirname "$LIGHTDM_DROPIN")"
      printf '# Added by the Employee Hub installer: sign %s in automatically so the kiosk starts at power-on.\n[Seat:*]\nautologin-user=%s\nautologin-user-timeout=0\n' "$user" "$user" > "$HUB_ROOT/$LIGHTDM_DROPIN"
      # Some systems only allow this for members of these groups.
      if [ -z "$HUB_ROOT" ]; then
        for g in autologin nopasswdlogin; do getent group "$g" >/dev/null 2>&1 && gpasswd -a "$user" "$g" >/dev/null 2>&1 || true; done
      fi
      ;;
    sddm)
      session=$(sddm_session_name)
      install -d -m 755 "$HUB_ROOT/$(dirname "$SDDM_DROPIN")"
      {
        printf '# Added by the Employee Hub installer: sign %s in automatically so the kiosk starts at power-on.\n[Autologin]\nUser=%s\n' "$user" "$user"
        [ -n "$session" ] && printf 'Session=%s\n' "$session"
        printf 'Relogin=false\n'
      } > "$HUB_ROOT/$SDDM_DROPIN"
      ;;
    *) return 1 ;;
  esac
  return 0
}

disable_autologin() { # user (only undoes what we set for that user)
  local user=$1 conf
  rm -f "$HUB_ROOT/$LIGHTDM_DROPIN" "$HUB_ROOT/$SDDM_DROPIN"
  conf=$(gdm_conf_file)
  if [ -n "$conf" ] && [ -f "$conf" ] && [ "$(ini_get "$conf" daemon AutomaticLogin)" = "$user" ]; then
    ini_set "$conf" daemon AutomaticLoginEnable false
  fi
  return 0
}

autologin_manual_help() { # user
  cat <<HELP
   Turn it on by hand in your desktop's settings:
     • GNOME / Ubuntu:   Settings → System → Users → Unlock → Automatic Login
     • Linux Mint:       Login Window → Users → Automatic login → $1
     • KDE Plasma:       System Settings → Startup and Shutdown → Login Screen (SDDM) → Behaviour
     • Xfce / LightDM:   add "autologin-user=$1" under [Seat:*] in /etc/lightdm/lightdm.conf
HELP
}

# ---------------------------------------------------------------------------------------------
# The kiosk screen: autostart entry and menu shortcuts
# ---------------------------------------------------------------------------------------------

autostart_file() { # user
  printf '%s/.config/autostart/employee-hub-kiosk.desktop' "$(user_home "$1")"
}

install_autostart() { # user
  local user=$1 home group file
  home=$(user_home "$user"); group=$(user_group "$user")
  [ -n "$home" ] && [ -d "$home" ] || die "User \"$user\" has no home folder."
  install -d -o "$user" -g "$group" -m 755 "$home/.config" "$home/.config/autostart"
  file=$(autostart_file "$user")
  cat > "$file" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Employee Hub Kiosk
Comment=Shows the Employee Hub full screen when you log in
Exec=$HUB_BIN_DIR/employee-hub-kiosk
Icon=employee-hub
Terminal=false
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=2
DESKTOP
  chown "$user:$group" "$file"; chmod 644 "$file"
}

remove_autostart() { # user
  [ -n "$1" ] && [ -n "$(user_home "$1")" ] && rm -f "$(autostart_file "$1")"
  return 0
}

# Take back the firewall opening the installer made (only when it made one).
close_firewall() { # port
  local port=$1
  [ -n "$port" ] || return 0
  if have ufw && ufw status 2>/dev/null | grep -q "^Status: active"; then
    ufw delete allow "$port/tcp" >/dev/null 2>&1 || true
  elif have firewall-cmd && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --remove-port="$port/tcp" >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  return 0
}
