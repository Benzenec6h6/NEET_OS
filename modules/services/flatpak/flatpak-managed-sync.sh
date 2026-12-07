#!/usr/bin/env bash
set -euo pipefail

SPEC_FILE="/etc/flatpak/manifest.json"
MANAGED_TRACKER="/var/lib/flatpak/managed-apps.list"

# マニフェストが存在しない場合は何もしない
if [ ! -f "$SPEC_FILE" ]; then
  exit 0
fi

mkdir -p /var/lib/flatpak
touch "$MANAGED_TRACKER"

# 1. 宣言されたアプリ（Desired）
DESIRED=$(jq -r '.packages[]?' "$SPEC_FILE" | sort -u)

# 2. 実機にインストール済みのアプリ（Actual）
ACTUAL=$(flatpak list --system --app --columns=application 2>/dev/null | sort -u || true)

# 3. 過去に Nix で管理したとマークされている一覧
PREV_MANAGED=$(sort -u "$MANAGED_TRACKER")

# 差分（Delta）の計算
# A. 新規インストール対象: (Desired にある) - (Actual にある)
TO_INSTALL=$(comm -23 <(echo "$DESIRED") <(echo "$ACTUAL") | grep -v '^$' || true)

# B. 削除対象: (以前管理していた) - (Desired にある)
#    ※ PREV_MANAGED にいない「手動インストールアプリ」は絶対に引っかからない
TO_UNINSTALL=$(comm -23 <(echo "$PREV_MANAGED") <(echo "$DESIRED") | grep -v '^$' || true)

# 差分が一切なければ即座に終了（平常時 0 秒）
if [ -z "$TO_INSTALL" ] && [ -z "$TO_UNINSTALL" ]; then
  exit 0
fi

echo "neet-flatpak: reconciling state towards desired specification..."

# Flathub リモートの確認
flatpak remote-add --system --if-not-exists flathub \
  https://dl.flathub.org/repo/flathub.flatpakrepo || true

# --- 削除フェーズ ---
if [ -n "$TO_UNINSTALL" ]; then
  for app in $TO_UNINSTALL; do
    echo "neet-flatpak: [-] pruning $app..."
    # 削除はローカル操作なのでオフラインでも通る
    if flatpak uninstall --system -y --noninteractive "$app"; then
      # 削除成功時のみ管理簿から除去
      sed -i "/^$app$/d" "$MANAGED_TRACKER"
    else
      echo "neet-flatpak: warning: failed to uninstall $app"
    fi
  done
fi

# --- インストールフェーズ ---
if [ -n "$TO_INSTALL" ]; then
  for app in $TO_INSTALL; do
    echo "neet-flatpak: [+] ensuring $app..."
    # ネットワーク等で失敗してもスクリプトを落とさず（set -e をすり抜け）、次回に回す
    if flatpak install --system -y --noninteractive --or-update flathub "$app"; then
      # 成功したものだけを管理簿に追加
      echo "$app" >> "$MANAGED_TRACKER"
    else
      echo "neet-flatpak: [!] failed to install $app (network offline?). Will retry on next reconcile cycle."
    fi
  done
fi

# 管理簿をソートして一意にしておく
sort -u "$MANAGED_TRACKER" -o "$MANAGED_TRACKER"

# ネットワークエラー等があっても exit 0 で抜け、OSのブートや rebuild は絶対に失敗させない
exit 0
