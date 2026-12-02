#!/bin/sh
set -eu

export PATH=/bin

# 失敗したら理由を表示してレスキューシェルに入る（PID 1 を死なせない）
die() {
    echo "NEET OS Stage 1: FATAL: $*"
    exec /bin/sh
}

mkdir -p /proc /sys /dev /mnt /tmp /run /etc
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev

# /dev/fd, /dev/stdin 等の作成 (Bash のプロセス置換 <(...) のために必須)
ln -snf /proc/self/fd   /dev/fd
ln -snf /proc/self/fd/0 /dev/stdin
ln -snf /proc/self/fd/1 /dev/stdout
ln -snf /proc/self/fd/2 /dev/stderr

# ルートマウントを private に変更する (switch_root や mount --move の EINVAL 防止)
mount --make-rprivate /

echo "NEET OS Stage 1: Starting mdevd..."
/bin/mdevd -f /etc/mdev.conf &
MDEVD_PID=$!

echo "NEET OS Stage 1: Loading drivers..."
echo /bin/modprobe > /proc/sys/kernel/modprobe
for mod in @kernelModules@; do
    if command -v modprobe >/dev/null 2>&1; then
        modprobe $mod || echo "NEET OS Stage 1: warning: modprobe $mod failed"
    else
        find "/lib/modules/@kernelVersion@" -name "$mod.ko*" -exec insmod {} \; 2>/dev/null || true
    fi
done

echo "NEET OS Stage 1: Triggering coldplug..."
mdevd-coldplug

if [ -f /etc/bkeymap ] && [ -c /dev/tty0 ]; then
    loadkmap < /etc/bkeymap 2>/dev/null || true
fi

@luksUnlockCommands@

echo "NEET OS Stage 1: Mounting root filesystems..."
/bin/stage1-mount /mount-plan.json /mnt || die "stage1-mount failed to mount filesystems"

# /mnt が本当にマウントされているかチェック
if ! mountpoint -q /mnt; then
    cat /proc/mounts
    die "/mnt is not a mountpoint after stage1-mount"
fi

echo "NEET OS Stage 1: Ensuring machine-id..."
# 1. 保存先の実体パスを決定（Impermanence 有効なら /persist 側、そうでなければ /mnt 側）
if [ -d /mnt/persist ]; then
    MACHINE_ID_REAL="/mnt/persist/etc/machine-id"
else
    MACHINE_ID_REAL="/mnt/etc/machine-id"
fi

# 2. まだ存在しない（または空の）場合のみ、カーネルの boot_id から生成
if [ ! -s "$MACHINE_ID_REAL" ]; then
    echo "NEET OS Stage 1: Generating new machine-id..."
    mkdir -p "$(dirname "$MACHINE_ID_REAL")"
    tr -d '-' < /proc/sys/kernel/random/boot_id > "$MACHINE_ID_REAL"
    chmod 0644 "$MACHINE_ID_REAL"
fi

echo "NEET OS Stage 1: Preparing Stage 2 minimal mountpoints..."
# ★ 改善: switch_root に必要な最小限（マウント移動先と bin 置場）だけに絞る
# (/var/log や /root 等の状態ディレクトリ作成は Stage 2 の neet-activate に任せる)
mkdir -p /mnt/proc /mnt/sys /mnt/dev /mnt/run /mnt/bin /mnt/usr/bin /mnt/etc /mnt/tmp /mnt/root /mnt/var/log \
    || die "failed to prepare /mnt (read-only root?)"

# ★ 改善: Nix 側から注入された確実な実体へリンクを張る
ln -sf "@shBin@" /mnt/bin/sh || die "failed to link /mnt/bin/sh"
ln -sf "@envBin@" /mnt/usr/bin/env || die "failed to link /mnt/usr/bin/env"

# プロパゲーションが private になったので、正常に move できる
mount --move /proc /mnt/proc || die "failed to move /proc"
mount --move /sys /mnt/sys || die "failed to move /sys"
mount --move /dev /mnt/dev || die "failed to move /dev"

TARGET_INIT="@stage2Init@"

if [ -f /proc/cmdline ]; then
    for param in $(cat /proc/cmdline); do
        case "$param" in
            init=*)
                TARGET_INIT="${param#init=}"
                echo "NEET OS Stage 1: Overriding init with $TARGET_INIT"
                ;;
        esac
    done
fi

echo "NEET OS Stage 1: Linking stage2 init..."
ln -sf "$TARGET_INIT" /mnt/init || die "failed to link /mnt/init"
echo "NEET OS Stage 1: switch_root!"
kill $MDEVD_PID

exec < "/mnt/dev/@console@" > "/mnt/dev/@console@" 2>&1
exec switch_root /mnt /init
