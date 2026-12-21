#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

bash -n install.sh
bash -n docs/install.sh
bash -n scripts/sync-site.sh

if ! cmp -s install.sh docs/install.sh; then
  echo "docs/install.sh is out of sync. Run: bash scripts/sync-site.sh" >&2
  exit 1
fi

bash install.sh --status >/dev/null

if ! grep -q '/opt/antigravity.new' install.sh || ! grep -q '/opt/antigravity-ide.new' install.sh; then
  echo "install.sh uninstall must remove interrupted .new staging directories." >&2
  exit 1
fi

if ! grep -q 'LOCAL_INSTALLER_DIR="/usr/local/share/antigravity-linux"' install.sh || ! grep -q '"\$LOCAL_INSTALLER_DIR"' install.sh; then
  echo "install.sh must manage and clean up /usr/local/share/antigravity-linux." >&2
  exit 1
fi

echo "All checks passed."
