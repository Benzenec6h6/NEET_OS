#!/usr/bin/env bash
set -euo pipefail

SPEC_FILE="/etc/flatpak/manifest.json"
[ -f "$SPEC_FILE" ] || exit 0

if ! desired=$(jq -r '.packages[]?' "$SPEC_FILE" | LC_ALL=C sort -u); then
  echo "neet-flatpak: warning: failed to parse $SPEC_FILE; skipping reconcile"
  exit 0
fi

if ! actual=$(flatpak list --system --app --columns=application | LC_ALL=C sort -u); then
  echo "neet-flatpak: warning: failed to list system flatpaks; skipping reconcile"
  exit 0
fi

mapfile -t remove < <(LC_ALL=C comm -13 <(printf '%s\n' "$desired") <(printf '%s\n' "$actual") | sed '/^$/d')
mapfile -t add < <(LC_ALL=C comm -23 <(printf '%s\n' "$desired") <(printf '%s\n' "$actual") | sed '/^$/d')

if ((${#remove[@]} == 0 && ${#add[@]} == 0)); then
  exit 0
fi

echo "neet-flatpak: reconciling system flatpaks..."

# --- 削除フェーズ ---
if ((${#remove[@]})); then
  for app in "${remove[@]}"; do
    echo "neet-flatpak: [-] pruning $app..."
    flatpak uninstall --system -y --noninteractive "$app" ||
      echo "neet-flatpak: warning: failed to uninstall $app"
  done
  flatpak uninstall --system --unused -y --noninteractive ||
    echo "neet-flatpak: warning: failed to prune unused runtimes"
fi

# --- インストールフェーズ ---
if ((${#add[@]})); then
  flatpak remote-add --system --if-not-exists flathub \
    https://dl.flathub.org/repo/flathub.flatpakrepo || true
  for app in "${add[@]}"; do
    echo "neet-flatpak: [+] installing $app..."
    flatpak install --system -y --noninteractive --or-update flathub "$app" ||
      echo "neet-flatpak: warning: failed to install $app (offline?). Will retry next cycle."
  done
fi

exit 0
