#!/usr/bin/env bash
# Antigravity Linux Installer
# Installs/updates Google Antigravity 2.0 and, optionally, Antigravity IDE on Debian/Ubuntu.
# It resolves the latest official Google tarballs from https://antigravity.google/download.
set -euo pipefail

ORIGINAL_ARGS=("$@")
SCRIPT_SOURCE=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ] && [ -r "${BASH_SOURCE[0]}" ]; then
  SCRIPT_SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
fi
PROJECT_NAME="antigravity-linux"
LOCAL_INSTALLER_DIR="/usr/local/share/antigravity-linux"
LOCAL_INSTALLER="$LOCAL_INSTALLER_DIR/install.sh"
DOWNLOAD_PAGE="https://antigravity.google/download"
CLI_INSTALLER="https://antigravity.google/cli/install.sh"
INSTALL_DESKTOP=1
INSTALL_IDE=0
INSTALL_CLI=0
INSTALL_NAUTILUS=1
INSTALL_DEPS=1
DO_UNINSTALL=0
DO_STATUS=0
DO_PRINT_DOWNLOADS=0
FORCE=0
YES=0
INSTALLER_URL="${ANTIGRAVITY_LINUX_INSTALLER_URL:-}"

log() { printf '%s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
err() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || err "Required command not found: $1"; }

usage() {
  cat <<'USAGE'
Antigravity Linux Installer

Usage:
  install.sh [install|update] [options]
  install.sh --status
  install.sh --print-downloads
  install.sh --uninstall

Default:
  Installs or updates Antigravity 2.0 desktop app system-wide.

Options:
  --desktop              Install/update Antigravity 2.0 desktop app only (default)
  --ide                  Install/update Antigravity IDE only
  --all                  Install/update Antigravity 2.0 desktop app + Antigravity IDE
  --cli                  Also run Google's official Antigravity CLI installer
  --no-nautilus          Skip GNOME Files/Nautilus context-menu helper
  --no-apt               Do not install apt dependencies automatically
  --force                Reinstall even when the recorded version matches
  --install-url URL      Store URL used by the antigravity-linux update command
  --status               Show installed helper-managed apps and versions
  --print-downloads      Print the resolved official Google tarball URLs
  --uninstall            Remove helper-managed Antigravity desktop/IDE files
  -y, --yes              Non-interactive; assume yes where possible
  -h, --help             Show this help

Recommended GitHub Pages one-liner:
  INSTALLER_URL="https://YOUR_GITHUB_USERNAME.github.io/antigravity-linux/install.sh"; \
  curl -fsSL "$INSTALLER_URL" | sudo -E env ANTIGRAVITY_LINUX_INSTALLER_URL="$INSTALLER_URL" bash -s -- --all

Update after install:
  sudo antigravity-linux update --all
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    install|update) ;;
    --desktop) INSTALL_DESKTOP=1; INSTALL_IDE=0 ;;
    --ide) INSTALL_DESKTOP=0; INSTALL_IDE=1 ;;
    --all) INSTALL_DESKTOP=1; INSTALL_IDE=1 ;;
    --cli) INSTALL_CLI=1 ;;
    --no-nautilus) INSTALL_NAUTILUS=0 ;;
    --no-apt) INSTALL_DEPS=0 ;;
    --force) FORCE=1 ;;
    --install-url)
      shift
      [ $# -gt 0 ] || err "--install-url needs a URL"
      INSTALLER_URL="$1"
      ;;
    --status) DO_STATUS=1 ;;
    --print-downloads) DO_PRINT_DOWNLOADS=1 ;;
    --uninstall) DO_UNINSTALL=1 ;;
    -y|--yes) YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown option: $1" ;;
  esac
  shift
done

if [ "$(uname -s)" != "Linux" ]; then
  err "This installer is for Linux only."
fi

case "$(uname -m)" in
  x86_64|amd64) AG_PLATFORM="linux-x64"; DESKTOP_TOP="Antigravity-x64" ;;
  aarch64|arm64) AG_PLATFORM="linux-arm"; DESKTOP_TOP="Antigravity-arm64" ;;
  *) err "Unsupported CPU architecture: $(uname -m). Google currently provides x64 and ARM64 Linux builds." ;;
esac

require_root_or_reexec() {
  if [ "$(id -u)" -eq 0 ]; then
    return 0
  fi
  if command -v sudo >/dev/null 2>&1 && [ -n "${BASH_SOURCE[0]:-}" ] && [ -r "${BASH_SOURCE[0]}" ] && [ "${BASH_SOURCE[0]}" != "bash" ] && [ "${BASH_SOURCE[0]}" != "sh" ]; then
    exec sudo -E env "ANTIGRAVITY_LINUX_INSTALLER_URL=$INSTALLER_URL" bash "${BASH_SOURCE[0]}" "${ORIGINAL_ARGS[@]}"
  fi
  err "System-wide install needs root. Use: curl -fsSL <installer-url> | sudo -E env ANTIGRAVITY_LINUX_INSTALLER_URL=<installer-url> bash"
}

install_deps_debian() {
  [ "$INSTALL_DEPS" -eq 1 ] || return 0
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    local packages=(ca-certificates curl tar python3 desktop-file-utils xdg-utils)
    if [ "$INSTALL_NAUTILUS" -eq 1 ] && [ "$INSTALL_IDE" -eq 1 ]; then
      packages+=(python3-nautilus)
    fi
    apt-get install -y "${packages[@]}"
  else
    for c in curl tar python3; do need "$c"; done
  fi
}

resolve_main_bundle() {
  local tmpdir="$1"
  local html="$tmpdir/download.html"
  local js="$tmpdir/download.js"
  curl -fsSL --compressed --retry 3 -o "$html" "$DOWNLOAD_PAGE"
  if grep -Eq 'Antigravity(\.tar\.gz|(%20|\+| )IDE\.tar\.gz)' "$html"; then
    printf '%s\n' "$html"
    return 0
  fi
  local main_js_url
  main_js_url=$(python3 - "$html" "$DOWNLOAD_PAGE" <<'PY'
import re, sys
from pathlib import Path
from urllib.parse import urljoin
html = Path(sys.argv[1]).read_text(errors='replace')
page = sys.argv[2]
# Prefer the application bundle that contains the download data.
matches = re.findall(r'(?:src|href)=["\']([^"\']*main-[^"\']+\.js)["\']', html)
if not matches:
    matches = re.findall(r'(?:src|href)=["\']([^"\']+\.js)["\']', html)
if not matches:
    raise SystemExit('Could not find JavaScript bundle on the official Antigravity download page')
print(urljoin(page, matches[-1]))
PY
)
  curl -fsSL --compressed --retry 3 -o "$js" "$main_js_url"
  printf '%s\n' "$js"
}

resolve_download_from_bundle() {
  local js="$1"
  local product="$2"
  python3 - "$js" "$AG_PLATFORM" "$product" <<'PY'
import html, re, sys
from pathlib import Path
from urllib.parse import unquote
bundle = html.unescape(Path(sys.argv[1]).read_text(errors='replace'))
platform = sys.argv[2]
product = sys.argv[3]

# Normalize escaped slashes sometimes found in JS string literals.
text = bundle.replace('\\/', '/')

def fail(msg):
    raise SystemExit(msg)

def version_from_url(url):
    decoded = unquote(url)
    # Known current layouts include antigravity-hub/<version>/ and stable/<version>/.
    for pattern in (r'/antigravity-hub/([^/]+)/', r'/stable/([^/]+)/', r'/(\d+\.\d+\.\d+(?:-[^/]+)?)/'):
        m = re.search(pattern, decoded)
        if m:
            return m.group(1).split('-', 1)[0]
    return 'unknown'

if product == 'desktop':
    marker = 'id:"antigravity-2"'
    next_marker = 'id:"antigravity-cli"'
    filename_patterns = [r'Antigravity\.tar\.gz']
    label = 'Antigravity 2.0'
elif product == 'ide':
    marker = 'id:"antigravity-ide"'
    next_marker = 'id:"antigravity-sdk"'
    filename_patterns = [r'Antigravity%20IDE\.tar\.gz', r'Antigravity\+IDE\.tar\.gz', r'Antigravity IDE\.tar\.gz']
    label = 'Antigravity IDE'
else:
    fail(f'Unknown product: {product}')

sections = []
start = text.find(marker)
if start != -1:
    end = text.find(next_marker, start)
    sections.append(text[start:end if end != -1 else None])
sections.append(text)

for section in sections:
    for filename_re in filename_patterns:
        pattern = r'https?://[^"\'\s<>)]*/' + re.escape(platform) + r'/' + filename_re
        matches = re.findall(pattern, section)
        if matches:
            url = matches[-1]
            print(version_from_url(url), url)
            sys.exit(0)

fail(f'Could not find official {label} tarball for {platform} in Google download bundle')
PY
}

resolve_desktop_download() { resolve_download_from_bundle "$1" desktop; }
resolve_ide_download() { resolve_download_from_bundle "$1" ide; }

asar_extract_icon_png() {
  local asar="$1"
  local out="$2"
  python3 - "$asar" "$out" <<'PY'
import json, struct, sys
from pathlib import Path
asar = Path(sys.argv[1])
out = Path(sys.argv[2])
with asar.open('rb') as f:
    f.read(4)
    header_size = struct.unpack('<I', f.read(4))[0]
    f.read(4)
    json_size = struct.unpack('<I', f.read(4))[0]
    header = json.loads(f.read(json_size).decode())
icon = header.get('files', {}).get('icon.png')
if not icon:
    raise SystemExit('icon.png not found in app.asar')
with asar.open('rb') as f:
    f.seek(8 + header_size + int(icon['offset']))
    out.write_bytes(f.read(int(icon['size'])))
PY
}

safe_replace_dir() {
  local newdir="$1"
  local target="$2"
  rm -rf "${target}.previous"
  if [ -d "$target" ]; then
    mv "$target" "${target}.previous"
  fi
  mv "$newdir" "$target"
}

fix_chrome_sandbox() {
  local sandbox="$1"
  if [ -f "$sandbox" ]; then
    chown root:root "$sandbox"
    chmod 4755 "$sandbox"
  fi
}

refresh_desktop_caches() {
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q /usr/share/icons/hicolor >/dev/null 2>&1 || true
  fi
}

installed_version() {
  local file="$1"
  cat "$file" 2>/dev/null || true
}

remove_helper_symlink() {
  local link="$1"
  local target_prefix="$2"
  if [ -L "$link" ]; then
    case "$(readlink "$link" 2>/dev/null || true)" in
      "${target_prefix}"*)
        rm -f "$link"
        return 0
        ;;
    esac
  fi
  return 1
}

installed_desktop_command() {
  local cmd
  for cmd in /usr/local/bin/antigravity-app /usr/local/bin/antigravity; do
    if [ -x "$cmd" ] && [ -L "$cmd" ]; then
      case "$(readlink "$cmd" 2>/dev/null || true)" in
        /opt/antigravity/*)
          printf '%s\n' "$cmd"
          return 0
          ;;
      esac
    fi
  done
  return 0
}

cleanup_legacy_desktop_launcher() {
  local active_launcher="$1"
  local legacy_launcher="antigravity"
  if [ "$active_launcher" = "antigravity" ]; then
    legacy_launcher="antigravity-app"
  fi
  local migrated=0
  if remove_helper_symlink "/usr/local/bin/$legacy_launcher" "/opt/antigravity/"; then
    migrated=1
  fi
  local legacy_desktop="/usr/share/applications/${legacy_launcher}.desktop"
  if [ -f "$legacy_desktop" ] && grep -Eq "^Exec=/usr/local/bin/${legacy_launcher}([[:space:]]|$)" "$legacy_desktop"; then
    rm -f "$legacy_desktop"
    migrated=1
  fi
  if [ "$migrated" -eq 1 ]; then
    rm -f "/usr/share/icons/hicolor/512x512/apps/${legacy_launcher}.png"
    log "Migrated legacy Antigravity launcher from $legacy_launcher to $active_launcher."
    return 0
  fi
  return 1
}

install_desktop_app() {
  local tmpdir="$1"
  local js="$2"
  local version url
  read -r version url < <(resolve_desktop_download "$js")
  local root="/opt/antigravity"
  local version_file="$root/.antigravity-linux-version"
  local current_launcher=""
  if [ -x "$root/$DESKTOP_TOP/antigravity-app" ] && [ -x /usr/local/bin/antigravity-app ] && [ -f /usr/share/applications/antigravity-app.desktop ]; then
    current_launcher="antigravity-app"
  elif [ -x "$root/$DESKTOP_TOP/antigravity" ] && [ -x /usr/local/bin/antigravity ] && [ -f /usr/share/applications/antigravity.desktop ]; then
    current_launcher="antigravity"
  fi
  if [ "$FORCE" -eq 0 ] && [ -n "$current_launcher" ] && [ "$(installed_version "$version_file")" = "$version" ]; then
    if cleanup_legacy_desktop_launcher "$current_launcher"; then
      refresh_desktop_caches
    fi
    log "Antigravity 2.0 $version is already installed."
    return
  fi

  log "Downloading Antigravity 2.0 $version for $AG_PLATFORM from Google..."
  local archive="$tmpdir/Antigravity.tar.gz"
  curl -fsSL --retry 3 -o "$archive" "$url"
  tar -tzf "$archive" > "$tmpdir/desktop-list.txt"
  local top_dir
  top_dir=$(sed -n '1{s#/.*##;p;q}' "$tmpdir/desktop-list.txt")
  [ "$top_dir" = "$DESKTOP_TOP" ] || err "Unexpected Antigravity archive layout: $top_dir"
  tar -xzf "$archive" -C "$tmpdir"
  local launcher=""
  if [ -x "$tmpdir/$top_dir/antigravity-app" ]; then
    launcher="antigravity-app"
  elif [ -x "$tmpdir/$top_dir/antigravity" ]; then
    launcher="antigravity"
  else
    err "Antigravity launcher not found inside tarball."
  fi

  local icon_staged="$tmpdir/${launcher}.png"
  if [ -f "$tmpdir/$top_dir/resources/app.asar" ]; then
    asar_extract_icon_png "$tmpdir/$top_dir/resources/app.asar" "$icon_staged" || warn "Could not extract desktop icon; continuing."
  fi

  rm -rf "${root}.new"
  mkdir -p "${root}.new"
  cp -a "$tmpdir/$top_dir" "${root}.new/"
  printf '%s\n' "$version" > "${root}.new/.antigravity-linux-version"
  printf '%s\n' "$url" > "${root}.new/.antigravity-linux-source-url"
  fix_chrome_sandbox "${root}.new/$top_dir/chrome-sandbox"
  safe_replace_dir "${root}.new" "$root"

  ln -sfn "$root/$top_dir/$launcher" "/usr/local/bin/$launcher"
  mkdir -p /usr/share/icons/hicolor/512x512/apps /usr/share/applications
  if [ -f "$icon_staged" ]; then
    install -m 0644 "$icon_staged" "/usr/share/icons/hicolor/512x512/apps/${launcher}.png"
  fi
  cat > "/usr/share/applications/${launcher}.desktop" <<DESKTOP
[Desktop Entry]
Name=Antigravity
Comment=Google Antigravity 2.0 agent platform
Exec=/usr/local/bin/${launcher} %U
Icon=${launcher}
Terminal=false
Type=Application
Categories=Development;IDE;
StartupNotify=true
StartupWMClass=Antigravity
DESKTOP
  cleanup_legacy_desktop_launcher "$launcher" || true
  refresh_desktop_caches
  log "Installed Antigravity 2.0 $version at $root/$top_dir"
}

install_ide_app() {
  local tmpdir="$1"
  local js="$2"
  local version url
  read -r version url < <(resolve_ide_download "$js")
  local root="/opt/antigravity-ide"
  local install_dir="Antigravity-IDE"
  local version_file="$root/.antigravity-linux-version"
  if [ "$FORCE" -eq 0 ] && [ -x "$root/$install_dir/antigravity-ide" ] && [ "$(installed_version "$version_file")" = "$version" ]; then
    log "Antigravity IDE $version is already installed."
    return
  fi

  log "Downloading Antigravity IDE $version for $AG_PLATFORM from Google..."
  local archive="$tmpdir/Antigravity-IDE.tar.gz"
  curl -fsSL --retry 3 -o "$archive" "$url"
  tar -tzf "$archive" > "$tmpdir/ide-list.txt"
  local top_dir
  top_dir=$(sed -n '1{s#/.*##;p;q}' "$tmpdir/ide-list.txt")
  [ "$top_dir" = "Antigravity IDE" ] || err "Unexpected Antigravity IDE archive layout: $top_dir"
  tar -xzf "$archive" -C "$tmpdir"
  [ -x "$tmpdir/$top_dir/antigravity-ide" ] || err "Antigravity IDE launcher not found inside tarball."

  rm -rf "${root}.new"
  mkdir -p "${root}.new/$install_dir"
  cp -a "$tmpdir/$top_dir/." "${root}.new/$install_dir/"
  printf '%s\n' "$version" > "${root}.new/.antigravity-linux-version"
  printf '%s\n' "$url" > "${root}.new/.antigravity-linux-source-url"
  fix_chrome_sandbox "${root}.new/$install_dir/chrome-sandbox"
  safe_replace_dir "${root}.new" "$root"

  ln -sfn "$root/$install_dir/antigravity-ide" /usr/local/bin/antigravity-ide
  mkdir -p /usr/share/icons/hicolor/512x512/apps /usr/share/applications
  local icon_source="$root/$install_dir/resources/app/resources/linux/code.png"
  if [ -f "$icon_source" ]; then
    install -m 0644 "$icon_source" /usr/share/icons/hicolor/512x512/apps/antigravity-ide.png
  fi
  cat > /usr/share/applications/antigravity-ide.desktop <<DESKTOP
[Desktop Entry]
Name=Antigravity IDE
Comment=Google Antigravity IDE
Exec=/usr/local/bin/antigravity-ide %F
Icon=antigravity-ide
Terminal=false
Type=Application
Categories=Development;IDE;
MimeType=inode/directory;text/plain;application/x-code-workspace;application/x-antigravity-workspace;x-scheme-handler/antigravity-ide;
StartupNotify=true
StartupWMClass=antigravity-ide
DESKTOP
  refresh_desktop_caches
  log "Installed Antigravity IDE $version at $root/$install_dir"
}

install_nautilus_extension() {
  [ "$INSTALL_NAUTILUS" -eq 1 ] || return 0
  [ "$INSTALL_IDE" -eq 1 ] || return 0
  if ! command -v nautilus >/dev/null 2>&1; then
    return 0
  fi
  if ! python3 - <<'PY' >/dev/null 2>&1
try:
    import gi
    gi.require_version('Nautilus', '4.0')
except Exception:
    raise SystemExit(1)
PY
  then
    warn "Skipping Nautilus extension because Python Nautilus bindings are unavailable."
    return 0
  fi
  mkdir -p /usr/share/nautilus-python/extensions
  cat > /usr/share/nautilus-python/extensions/open-in-antigravity-ide.py <<'PY'
import subprocess
from urllib.parse import unquote, urlparse
from gi.repository import Nautilus, GObject

class OpenInAntigravityIDE(GObject.GObject, Nautilus.MenuProvider):
    def _path(self, file_info):
        uri = file_info.get_uri()
        parsed = urlparse(uri)
        if parsed.scheme != 'file':
            return None
        return unquote(parsed.path)

    def get_file_items(self, files):
        if not files or len(files) != 1:
            return []
        path = self._path(files[0])
        if not path:
            return []
        item = Nautilus.MenuItem(
            name='OpenInAntigravityIDE::open',
            label='Open in Antigravity IDE',
            tip='Open this folder or file in Antigravity IDE'
        )
        item.connect('activate', lambda _item: subprocess.Popen(['antigravity-ide', path]))
        return [item]

    def get_background_items(self, folder):
        path = self._path(folder)
        if not path:
            return []
        item = Nautilus.MenuItem(
            name='OpenInAntigravityIDE::open_background',
            label='Open Folder in Antigravity IDE',
            tip='Open the current folder in Antigravity IDE'
        )
        item.connect('activate', lambda _item: subprocess.Popen(['antigravity-ide', path]))
        return [item]
PY
  log "Installed Nautilus context-menu helper. Restart Files/Nautilus to see it."
}

existing_installer_url() {
  local manager="/usr/local/bin/antigravity-linux"
  if [ -r "$manager" ]; then
    sed -n 's/^SCRIPT_URL="\(.*\)"$/\1/p' "$manager" | head -n 1 | sed 's/\\\([\\"`$]\)/\1/g'
  fi
}

install_manager_command() {
  local installer_url="$INSTALLER_URL"
  if [ -z "$installer_url" ]; then
    installer_url=$(existing_installer_url)
    if [ -n "$installer_url" ]; then
      INSTALLER_URL="$installer_url"
    fi
  fi

  mkdir -p "$LOCAL_INSTALLER_DIR"
  if [ -n "$SCRIPT_SOURCE" ] && [ -r "$SCRIPT_SOURCE" ]; then
    if [ ! "$SCRIPT_SOURCE" -ef "$LOCAL_INSTALLER" ]; then
      install -m 0755 "$SCRIPT_SOURCE" "$LOCAL_INSTALLER"
    fi
  elif [ -n "$installer_url" ]; then
    local tmp_script
    tmp_script=$(mktemp "${TMPDIR:-/tmp}/$PROJECT_NAME-script.XXXXXX")
    if curl -fsSL --retry 3 -o "$tmp_script" "$installer_url" 2>/dev/null && bash -n "$tmp_script" 2>/dev/null; then
      install -m 0755 "$tmp_script" "$LOCAL_INSTALLER"
    fi
    rm -f "$tmp_script"
  fi

  local escaped_url
  escaped_url=$(printf '%s' "$installer_url" | sed 's/[\\"`$]/\\&/g')
  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -euo pipefail\n'
    printf 'SCRIPT_URL="%s"\n' "$escaped_url"
    printf 'LOCAL_SCRIPT="%s"\n' "$LOCAL_INSTALLER"
    cat <<'SH'
is_read_only_offline=0
is_read_only_online=0
skip_next=0
for arg in "$@"; do
  if [ "$skip_next" -eq 1 ]; then
    skip_next=0
    continue
  fi
  case "$arg" in
    --install-url) skip_next=1 ;;
    --status|-h|--help) is_read_only_offline=1 ;;
    --print-downloads) is_read_only_online=1 ;;
  esac
done

run_local() {
  if [ "$is_read_only_offline" -eq 1 ] || [ "$is_read_only_online" -eq 1 ] || [ "$(id -u)" -eq 0 ]; then
    exec env ANTIGRAVITY_LINUX_INSTALLER_URL="$SCRIPT_URL" bash "$LOCAL_SCRIPT" "$@"
  else
    exec sudo -E env ANTIGRAVITY_LINUX_INSTALLER_URL="$SCRIPT_URL" bash "$LOCAL_SCRIPT" "$@"
  fi
}

run_remote() {
  if [ "$is_read_only_offline" -eq 1 ] || [ "$is_read_only_online" -eq 1 ] || [ "$(id -u)" -eq 0 ]; then
    curl -fsSL "$SCRIPT_URL" | env ANTIGRAVITY_LINUX_INSTALLER_URL="$SCRIPT_URL" bash -s -- "$@"
  else
    curl -fsSL "$SCRIPT_URL" | sudo -E env ANTIGRAVITY_LINUX_INSTALLER_URL="$SCRIPT_URL" bash -s -- "$@"
  fi
}

if [ "$is_read_only_offline" -eq 1 ] && [ -r "$LOCAL_SCRIPT" ]; then
  run_local "$@"
fi

if [ -n "$SCRIPT_URL" ]; then
  run_remote "$@"
elif [ -r "$LOCAL_SCRIPT" ]; then
  run_local "$@"
else
  echo "No installer URL or local installer copy was found." >&2
  echo "Reinstall with ANTIGRAVITY_LINUX_INSTALLER_URL set, or run install.sh locally." >&2
  exit 1
fi
SH
  } > /usr/local/bin/antigravity-linux
  chmod +x /usr/local/bin/antigravity-linux
  cat > /usr/local/bin/update-antigravity <<'SH'
#!/usr/bin/env bash
exec antigravity-linux update --desktop "$@"
SH
  chmod +x /usr/local/bin/update-antigravity
  cat > /usr/local/bin/update-antigravity-ide <<'SH'
#!/usr/bin/env bash
exec antigravity-linux update --ide "$@"
SH
  chmod +x /usr/local/bin/update-antigravity-ide
}

print_status() {
  log "Antigravity Linux status"
  local desktop_cmd
  desktop_cmd=$(installed_desktop_command)
  if [ -n "$desktop_cmd" ]; then
    log "- Antigravity 2.0: installed ($(installed_version /opt/antigravity/.antigravity-linux-version))"
    log "  Command: $desktop_cmd"
  else
    log "- Antigravity 2.0: not installed by this helper"
  fi
  if [ -x /usr/local/bin/antigravity-ide ]; then
    log "- Antigravity IDE: installed ($(installed_version /opt/antigravity-ide/.antigravity-linux-version))"
    log "  Command: /usr/local/bin/antigravity-ide"
  else
    log "- Antigravity IDE: not installed by this helper"
  fi
  if [ -x /usr/local/bin/antigravity-linux ]; then
    local stored_url
    stored_url=$(existing_installer_url)
    if [ -n "$stored_url" ]; then
      log "- Update helper: installed (remote: $stored_url)"
    elif [ -r "$LOCAL_INSTALLER" ]; then
      log "- Update helper: installed (local copy)"
    else
      log "- Update helper: installed (no stored URL)"
    fi
  else
    log "- Update helper: not installed"
  fi
}

print_downloads() {
  need curl
  need python3
  local tmp_parent="${TMPDIR:-/tmp}"
  local tmpdir
  tmpdir=$(mktemp -d "$tmp_parent/$PROJECT_NAME.XXXXXX")
  local js
  js=$(resolve_main_bundle "$tmpdir")
  if [ "$INSTALL_DESKTOP" -eq 1 ]; then
    local version url
    read -r version url < <(resolve_desktop_download "$js")
    log "Antigravity 2.0 $version: $url"
  fi
  if [ "$INSTALL_IDE" -eq 1 ]; then
    local version url
    read -r version url < <(resolve_ide_download "$js")
    log "Antigravity IDE $version: $url"
  fi
  rm -rf "$tmpdir"
}

print_success_summary() {
  log ""
  log "Antigravity Linux install complete."
  log ""
  log "Installed:"
  if [ "$INSTALL_DESKTOP" -eq 1 ]; then
    local desktop_cmd
    desktop_cmd=$(installed_desktop_command)
    log "- Antigravity 2.0: ${desktop_cmd:-/usr/local/bin/antigravity-app}"
  fi
  if [ "$INSTALL_IDE" -eq 1 ]; then
    log "- Antigravity IDE: /usr/local/bin/antigravity-ide"
  fi
  log ""
  log "Manage:"
  log "- Status:    antigravity-linux --status"
  log "- Update:    sudo antigravity-linux update --all"
  log "- Uninstall: sudo antigravity-linux --uninstall"
  if [ -z "$INSTALLER_URL" ]; then
    log ""
    if [ -r "$LOCAL_INSTALLER" ]; then
      log "Note: antigravity-linux is using a local copy of install.sh (no remote installer URL stored). Updates will still fetch the latest Google Antigravity releases, or pass --install-url URL to also self-update the helper."
    else
      log "Note: antigravity-linux was installed without a stored URL. Re-run this local script for updates or reinstall from a published URL."
    fi
  fi
  if [ "$INSTALL_IDE" -eq 1 ]; then
    log ""
    log "Folder open integration: use your file manager's Open With menu, or Nautilus context menu after restarting Files."
  fi
}

uninstall_all() {
  require_root_or_reexec
  rm -rf /opt/antigravity /opt/antigravity.new /opt/antigravity.previous /opt/antigravity-ide /opt/antigravity-ide.new /opt/antigravity-ide.previous "$LOCAL_INSTALLER_DIR"
  remove_helper_symlink /usr/local/bin/antigravity /opt/antigravity/ || true
  remove_helper_symlink /usr/local/bin/antigravity-app /opt/antigravity/ || true
  rm -f /usr/local/bin/antigravity-ide /usr/local/bin/update-antigravity /usr/local/bin/update-antigravity-ide /usr/local/bin/antigravity-linux
  rm -f /usr/share/applications/antigravity.desktop /usr/share/applications/antigravity-app.desktop /usr/share/applications/antigravity-ide.desktop
  rm -f /usr/share/icons/hicolor/512x512/apps/antigravity.png /usr/share/icons/hicolor/512x512/apps/antigravity-app.png /usr/share/icons/hicolor/512x512/apps/antigravity-ide.png
  rm -f /usr/share/nautilus-python/extensions/open-in-antigravity-ide.py
  refresh_desktop_caches
  log "Removed helper-managed Antigravity files. User settings under home directories were left untouched."
}

main() {
  if [ "$DO_STATUS" -eq 1 ]; then
    print_status
    exit 0
  fi
  if [ "$DO_PRINT_DOWNLOADS" -eq 1 ]; then
    print_downloads
    exit 0
  fi
  if [ "$DO_UNINSTALL" -eq 1 ]; then
    uninstall_all
    exit 0
  fi

  require_root_or_reexec
  install_deps_debian
  local tmp_parent="${TMPDIR:-/var/tmp}"
  mkdir -p "$tmp_parent"
  local tmpdir
  tmpdir=$(mktemp -d "$tmp_parent/$PROJECT_NAME.XXXXXX")
  CLEANUP_TMPDIR="$tmpdir"
  trap 'rm -rf "${CLEANUP_TMPDIR:-}"' EXIT
  local js
  js=$(resolve_main_bundle "$tmpdir")
  [ "$INSTALL_DESKTOP" -eq 1 ] && install_desktop_app "$tmpdir" "$js"
  [ "$INSTALL_IDE" -eq 1 ] && install_ide_app "$tmpdir" "$js"
  install_nautilus_extension
  if [ "$INSTALL_CLI" -eq 1 ]; then
    log "Running Google's official Antigravity CLI installer for the non-root user..."
    if [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER:-}" != "root" ]; then
      sudo -u "$SUDO_USER" -H bash -lc "curl -fsSL '$CLI_INSTALLER' | bash"
    else
      curl -fsSL "$CLI_INSTALLER" | bash
    fi
  fi
  install_manager_command
  print_success_summary
}

main "$@"
