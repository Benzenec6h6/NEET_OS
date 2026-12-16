#!/usr/bin/env bash
set -euo pipefail

# Nix のオプションから注入される公開鍵リスト
DEFAULT_KEYS=(@defaultPublicKeys@)
DEFAULT_RECIPIENTS=()
for k in "${DEFAULT_KEYS[@]}"; do
  DEFAULT_RECIPIENTS+=("-r" "$k")
done

IDENTITY="${NEET_SECRET_IDENTITY:-@defaultIdentity@}"

EXTRA_RECIPIENTS=()
TARGET_FILE=""
AUTO_TRIM=true

while [[ $# -gt 0 ]]; do
  case "$1" in
    -r|--recipient)
      EXTRA_RECIPIENTS+=("-r" "$2")
      shift 2
      ;;
    -i|--identity)
      IDENTITY="$2"
      shift 2
      ;;
    --no-trim)
      AUTO_TRIM=false
      shift
      ;;
    -h|--help)
      echo "Usage: neet-secret-edit [-i <identity_file>] [-r <recipient_key>...] [--no-trim] <target.age>"
      echo "  --no-trim: 1行シークレットの場合でも末尾改行を削除しない"
      exit 0
      ;;
    *)
      TARGET_FILE="$1"
      shift
      ;;
  esac
done

if [[ -z "$TARGET_FILE" ]]; then
  echo "Error: 対象の .age ファイルを指定してください。" >&2
  exit 1
fi

TMP_DIR="${TMPDIR:-/tmp}"
if [[ -d "/dev/shm" && -w "/dev/shm" ]]; then
  TMP_DIR="/dev/shm"
fi
TMP_FILE=$(mktemp "$TMP_DIR/secret.XXXXXX")

# 終了時に必ず平文を抹消
trap 'shred -u "$TMP_FILE" 2>/dev/null || rm -f "$TMP_FILE"' EXIT

# 1. 既存ファイルがある場合の復号処理
if [[ -f "$TARGET_FILE" ]]; then
  if [[ -f "$IDENTITY" ]]; then
    # ホスト上の SSH 秘密鍵で復号
    age -d -i "$IDENTITY" "$TARGET_FILE" > "$TMP_FILE"
  elif command -v neet-secret >/dev/null 2>&1 && [[ -c /dev/tpmrm0 ]]; then
    # ホスト鍵がなくても、TPM 2.0 が使えるなら TPM で一時復号して開く
    echo "neet-secret-edit: SSH 鍵が見つからないため、TPM 2.0 を使用して復号します..."
    neet-secret print --tpm "$TARGET_FILE" > "$TMP_FILE"
  else
    echo "Error: 復号に必要な秘密鍵が見つかりません: $IDENTITY (かつ TPM 2.0 も利用不可)" >&2
    exit 1
  fi
fi

# 2. エディタ起動
"${EDITOR:-vim}" "$TMP_FILE"

# 3. ★ 末尾改行の自動抹殺 (スマートトリム)
if [[ "$AUTO_TRIM" == "true" && -s "$TMP_FILE" ]]; then
  # 改行数（行数）をカウント
  line_count=$(wc -l < "$TMP_FILE" || echo 0)
  
  # 1行のみ（または末尾改行だけの2行）のシークレットの場合、末尾の改行を完全に削る
  if [[ "$line_count" -le 1 ]]; then
    # 末尾の \r や \n を truncate / sed 等でトリム
    # (coreutils のみで安全に最後の 1 バイトを削る)
    last_byte=$(tail -c 1 "$TMP_FILE")
    if [[ "$last_byte" == "" ]]; then
      # コマンド置換で空になる ＝ 最後のバイトが改行コード
      truncate -s -1 "$TMP_FILE"
      echo "neet-secret-edit: 単一行シークレットのため、末尾の不要な改行を自動除去しました。"
    fi
  fi
fi

# 4. 保存・暗号化
mkdir -p "$(dirname "$TARGET_FILE")"
age "${DEFAULT_RECIPIENTS[@]}" ${EXTRA_RECIPIENTS[@]+"${EXTRA_RECIPIENTS[@]}"} -o "$TARGET_FILE" "$TMP_FILE"

echo "正常に暗号化されました: $TARGET_FILE"
