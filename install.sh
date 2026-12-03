#!/usr/bin/env bash
# RyTheme – one-command installer for Pterodactyl Panel 1.x
#
#   git clone https://github.com/therynzo/RyTheme.git
#   cd RyTheme
#   sudo ./install.sh                 # auto-detects the panel folder
#   sudo ./install.sh /path/to/panel  # or give it yourself
#
# It will: unzip a theme zip if that is what you uploaded, find the panel,
# install Node.js if needed, build the theme, back up the original views,
# install everything, and clear the panel cache. Safe to re-run to update.
set -euo pipefail

say()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*"; }
die()  { printf '\033[1;31mxx\033[0m  %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run as root:  sudo ./install.sh"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"

pkg_install() {
  if   command -v apt-get >/dev/null; then apt-get update -y >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
  elif command -v dnf     >/dev/null; then dnf install -y "$@"
  elif command -v yum     >/dev/null; then yum install -y "$@"
  else die "Install these manually, then re-run: $*"; fi
}

# ---------- 1. unzip an uploaded theme zip ----------
if [ ! -f package.json ]; then
  ZIP="$(ls -1 ./*.zip 2>/dev/null | head -n1 || true)"
  [ -n "$ZIP" ] || die "No package.json and no .zip found in $HERE"
  say "Unzipping $(basename "$ZIP")"
  command -v unzip >/dev/null || pkg_install unzip
  TMP="$(mktemp -d)"; unzip -q "$ZIP" -d "$TMP"
  SRC="$TMP"
  while [ "$(ls -A "$SRC" | wc -l)" -eq 1 ] && [ -d "$SRC/$(ls -A "$SRC")" ]; do SRC="$SRC/$(ls -A "$SRC")"; done
  cp -a "$SRC"/. "$HERE"/; rm -rf "$TMP"
  [ -f package.json ] || die "Zip did not contain a package.json"
fi
[ -f pterodactyl/views/rytheme.blade.php ] || die "pterodactyl/views/rytheme.blade.php is missing"

# ---------- 2. find the panel ----------
is_panel() { [ -f "$1/artisan" ] && [ -d "$1/resources/views/templates/base" ] && [ -d "$1/app/Models" ]; }
PANEL="${1:-${PANEL_DIR:-}}"
if [ -z "$PANEL" ]; then
  for d in /var/www/pterodactyl /var/www/panel /var/www/html/pterodactyl /srv/pterodactyl /opt/pterodactyl /home/pterodactyl; do
    is_panel "$d" && PANEL="$d" && break
  done
fi
if [ -z "$PANEL" ]; then
  say "Searching for the panel…"
  while IFS= read -r f; do is_panel "$(dirname "$f")" && PANEL="$(dirname "$f")" && break; done \
    < <(find /var /srv /opt /home -maxdepth 4 -name artisan 2>/dev/null)
fi
[ -n "$PANEL" ] && is_panel "$PANEL" || die "Could not find the Pterodactyl panel. Run: sudo ./install.sh /path/to/panel"
PANEL="$(cd "$PANEL" && pwd)"
say "Panel found: $PANEL"

# ---------- 3. Node.js (>= 20.19) ----------
node_ok() {
  command -v node >/dev/null && command -v npm >/dev/null || return 1
  local v; v="$(node -p 'process.versions.node')"
  local ma="${v%%.*}" rest="${v#*.}"; local mi="${rest%%.*}"
  [ "$ma" -gt 20 ] || { [ "$ma" -eq 20 ] && [ "$mi" -ge 19 ]; }
}
if ! node_ok; then
  say "Installing Node.js 22"
  command -v curl >/dev/null || pkg_install curl ca-certificates
  if command -v apt-get >/dev/null; then
    curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
    DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs
  else
    curl -fsSL https://rpm.nodesource.com/setup_22.x | bash -
    pkg_install nodejs
  fi
  node_ok || die "Node.js install failed. Install Node 20.19+ (or 22) and re-run."
fi
say "Node $(node -v)"

# ---------- 4. build ----------
say "Installing dependencies and building (a few minutes)…"
export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=2048}"
npm install --legacy-peer-deps --no-audit --no-fund
npm run build
[ -f dist/rytheme.js ] && [ -f dist/rytheme.css ] || die "Build did not produce dist/rytheme.js and rytheme.css"

# ---------- 5. back up originals (only once) ----------
VIEWS="$PANEL/resources/views/templates"
BK="$PANEL/storage/rytheme-backup"
if ! grep -q "templates.rytheme" "$VIEWS/base/core.blade.php" 2>/dev/null; then
  mkdir -p "$BK"
  cp "$VIEWS/base/core.blade.php" "$BK/base-core.blade.php"
  cp "$VIEWS/auth/core.blade.php" "$BK/auth-core.blade.php"
  say "Original views backed up to $BK"
else
  say "Theme already installed – updating (existing backup kept)"
fi

# ---------- 6. install ----------
say "Installing theme files"
rm -rf "$PANEL/public/rytheme"
mkdir -p "$PANEL/public/rytheme" "$PANEL/public/assets/aistudio"
cp dist/rytheme.js dist/rytheme.css "$PANEL/public/rytheme/"
[ -d dist/assets ] && cp -r dist/assets "$PANEL/public/rytheme/assets"
cp -r public/assets/aistudio/. "$PANEL/public/assets/aistudio/"
cp pterodactyl/views/rytheme.blade.php "$VIEWS/rytheme.blade.php"
printf "@include('templates.rytheme')\n" > "$VIEWS/base/core.blade.php"
printf "@include('templates.rytheme')\n" > "$VIEWS/auth/core.blade.php"

OWNER="$(stat -c '%U:%G' "$PANEL/artisan")"
chown -R "$OWNER" "$PANEL/public/rytheme" "$PANEL/public/assets/aistudio" "$VIEWS" 2>/dev/null || true

# ---------- 7. clear caches ----------
cd "$PANEL"
RUNAS="${OWNER%%:*}"
run_php() { if [ "$RUNAS" != root ] && id "$RUNAS" >/dev/null 2>&1; then sudo -u "$RUNAS" php artisan "$@"; else php artisan "$@"; fi; }
run_php view:clear || warn "view:clear failed – run 'php artisan view:clear' in $PANEL"
run_php config:clear || true

say "Done! Open your panel and hard-refresh (Ctrl+Shift+R)."
echo "    Undo anytime:  sudo ./uninstall.sh $PANEL"
