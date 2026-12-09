#!/usr/bin/env bash
# Builds the one-file installer for a USB stick:  dist/employee-hub-installer.sh
#
#   bash linux/build-usb.sh [--default-url https://your-hub.example] [--out DIR] [--node-version N] [--arch x64|arm64|both]
#
# The file carries the hub, its components and Node.js, so the computer it is run on downloads nothing:
#
#   sudo bash employee-hub-installer.sh
#
# --default-url is offered as the answer to "which hub should this screen show?" (the kiosk-screen-only set-up).
# Needs, on the computer that BUILDS the file: bash, tar, gzip, curl, sha256sum, node and npm, and the internet.

set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$SRC_DIR/dist"; DEFAULT_URL=""; NODE_WANT=24; ARCHES="x64"

while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT_DIR=${2:-}; shift 2 ;;
    --default-url) DEFAULT_URL=${2:-}; shift 2 ;;
    --node-version) NODE_WANT=${2:-}; shift 2 ;;
    --arch) case "${2:-}" in x64|arm64) ARCHES=$2 ;; both) ARCHES="x64 arm64" ;; *) echo "--arch must be x64, arm64 or both" >&2; exit 2 ;; esac; shift 2 ;;
    --help|-h) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
for tool in tar gzip curl sha256sum node npm; do command -v "$tool" >/dev/null 2>&1 || die "\"$tool\" is needed to build the installer."; done
case "$DEFAULT_URL" in
  "") ;;
  http://*|https://*) case "$DEFAULT_URL" in *[\"\$\`\\\ ]*) die "--default-url has characters that don't belong in a web address." ;; esac ;;
  *) die "--default-url must start with https:// or http://" ;;
esac

VERSION=$(node -p 'require(process.argv[1]).version' "$SRC_DIR/package.json")
BUILT=$(date -u +%Y-%m-%d)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/employee-hub"
mkdir -p "$STAGE" "$OUT_DIR"

echo "==> Copying the hub (version $VERSION)"
(cd "$SRC_DIR" && tar -cf - --exclude=./node_modules --exclude=./storage --exclude=./.git --exclude=./.github --exclude=./.env \
  --exclude=./test --exclude=./dist --exclude=./linux/vendor .) | tar -xf - -C "$STAGE"

echo "==> Adding the hub's components"
(cd "$STAGE" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund >"$WORK/npm.log" 2>&1) || { tail -n 20 "$WORK/npm.log" >&2; die "npm couldn't fetch the components."; }
# Programs compiled for one kind of computer would not survive the trip; the hub has none, and must stay that way.
if find "$STAGE/node_modules" -name '*.node' | grep -q .; then die "A component contains compiled code, which this one-file installer can't carry."; fi

echo "==> Adding Node.js $NODE_WANT"
mkdir -p "$STAGE/linux/vendor"
case "$NODE_WANT" in
  *.*.*) BASE="https://nodejs.org/dist/v${NODE_WANT#v}" ;;
  *) BASE="https://nodejs.org/dist/latest-v${NODE_WANT#v}.x" ;;
esac
SUMS=$(curl -fsSL --retry 3 "$BASE/SHASUMS256.txt") || die "Couldn't reach nodejs.org."
: > "$STAGE/linux/vendor/SHASUMS256.txt"
for arch in $ARCHES; do
  file=$(printf '%s\n' "$SUMS" | awk -v suffix="-linux-$arch.tar.xz" '{ n = $2; sub(/^\*/, "", n); if (substr(n, length(n) - length(suffix) + 1) == suffix) { print n; exit } }')
  [ -n "$file" ] || die "nodejs.org has no Node.js $NODE_WANT for $arch."
  curl -fsSL --retry 3 -o "$STAGE/linux/vendor/$file" "$BASE/$file" || die "Couldn't download $file."
  printf '%s\n' "$SUMS" | grep " $file\$" >> "$STAGE/linux/vendor/SHASUMS256.txt"
  (cd "$STAGE/linux/vendor" && grep " $file\$" SHASUMS256.txt | sha256sum -c - >/dev/null) || die "$file was damaged on the way (checksum mismatch)."
  echo "    $file"
done

{
  echo "# Written when this installer file was built."
  printf 'BUNDLE_VERSION="%s"\n' "$VERSION"
  printf 'BUNDLE_BUILT="%s"\n' "$BUILT"
  printf 'BUNDLE_DEFAULT_URL="%s"\n' "$DEFAULT_URL"
} > "$STAGE/linux/vendor/bundle.conf"

echo "==> Packing"
tar -C "$WORK" --owner=0 --group=0 --numeric-owner -czf "$WORK/payload.tar.gz" employee-hub
PAYLOAD_SHA=$(sha256sum "$WORK/payload.tar.gz" | cut -d' ' -f1)

OUT="$OUT_DIR/employee-hub-installer.sh"
HEAD="$WORK/head.sh"
cat > "$HEAD" <<'HEADER'
#!/usr/bin/env bash
# Employee Hub: installer for a Linux desktop. Everything it needs is inside this one file.
#
#   sudo bash employee-hub-installer.sh
#
# Copy this file to a USB stick, plug the stick into the computer, open a terminal there and run the line
# above (with the file's full name, or from the stick's folder). Add --help to see the options.
# Running a newer copy later updates the hub and keeps your tiles, settings and password.
#
# Don't open and save this file in an editor: the part after the first lines is not text.
# Started with "sh" by mistake: carry on with bash.
if [ -z "${BASH_VERSION:-}" ]; then
  command -v bash >/dev/null 2>&1 || { echo "This installer needs the bash shell." >&2; exit 1; }
  exec bash "$0" "$@"
fi
set -u
VERSION="@VERSION@"; BUILT="@BUILT@"; PAYLOAD_SHA256="@SHA@"; PAYLOAD_LINE=@LINE@
SELF=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null) || SELF=${BASH_SOURCE[0]}
die() { printf '\nError: %s\n' "$*" >&2; exit 1; }
case "${1:-}" in --version) echo "Employee Hub installer $VERSION (made $BUILT)"; exit 0 ;; esac
for tool in tar gzip tail mktemp; do command -v "$tool" >/dev/null 2>&1 || die "This computer is missing the \"$tool\" command."; done
if command -v sha256sum >/dev/null 2>&1; then
  got=$(tail -n +"$PAYLOAD_LINE" "$SELF" | sha256sum | cut -d' ' -f1)
  [ "$got" = "$PAYLOAD_SHA256" ] || die "This copy of the installer is damaged (the download or the copy to the USB stick was probably cut short). Download it again, copy it again, and eject the stick properly before unplugging it."
fi
needs_root=1
for a in "$@"; do case "$a" in --help|-h) needs_root=0 ;; esac; done
if [ "$needs_root" -eq 1 ] && [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 || die "This needs administrator rights. Run it as root:  bash $SELF"
  echo "Administrator rights are needed to install. You may be asked for your password."
  exec sudo bash "$SELF" "$@"
fi
TMP=$(mktemp -d "${TMPDIR:-/var/tmp}/employee-hub-installer.XXXXXX") || die "Couldn't make a temporary folder."
trap 'rm -rf "$TMP"' EXIT
tail -n +"$PAYLOAD_LINE" "$SELF" | tar -xzf - -C "$TMP" --no-same-owner || die "Couldn't unpack the installer (is the disk full?)."
EMPLOYEE_HUB_BUNDLE_FILE="$SELF" bash "$TMP/employee-hub/linux/install.sh" "$@"
exit $?
HEADER
LINES=$(( $(wc -l < "$HEAD") + 1 ))
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILT@/$BUILT/" -e "s/@SHA@/$PAYLOAD_SHA/" -e "s/@LINE@/$LINES/" "$HEAD" > "$OUT"
cat "$WORK/payload.tar.gz" >> "$OUT"
chmod 755 "$OUT"

SIZE=$(du -h "$OUT" | cut -f1)
echo ""
echo "Made $OUT ($SIZE)"
echo "  sha256: $(sha256sum "$OUT" | cut -d' ' -f1)"
echo ""
echo "Copy it to a USB stick. On the computer:  sudo bash employee-hub-installer.sh"
