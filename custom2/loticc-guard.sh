#!/bin/sh
# ===========================================================================
# loticc-guard.sh —— 给 OpenWrt / ImmortalWrt x86 的 /lib/upgrade/platform.sh
#                    打「升级不掉盘」补丁
#
# 用法：
#   loticc-guard.sh /path/to/rootfs   给解包后的 rootfs 目录打（patch-image.sh 调用）
#   loticc-guard.sh                   给正在运行的系统打（默认 /）
#
# 它改四件事：
#   1) RAMFS_COPY_BIN 里加入 e2fsck / resize2fs（stage2 的 ramfs 需要它们）
#   2) 分区表比较只认「镜像里出现的分区的起始扇区」：
#      盘上多出来的数据分区（p3）不算布局变化；p2 被扩容过也不算
#      → 从此不会再走「整盘 dd」那条路，分区表和数据分区都不会被抹
#   3) 按分区写时把长度 clamp 到盘上该分区大小，绝不越过 p2 边界写进 p3
#   4) 写完 p2 后（此时 root 已由 stage2 卸载）离线 e2fsck + resize2fs，
#      把被写回的镜像 rootfs 立刻扩回整个 p2
#
# 幂等：文件里已有 loticc-guard 标记就直接跳过。
# 安全：改完先 sh -n 语法校验，不通过就不落盘。
# ===========================================================================

set -u

ROOT="${1:-/}"
PLATFORM="$ROOT/lib/upgrade/platform.sh"
MARK="loticc-guard"

if [ ! -f "$PLATFORM" ]; then
	echo "跳过：$PLATFORM 不存在"
	exit 0
fi

if grep -q "$MARK" "$PLATFORM" 2>/dev/null; then
	echo "跳过：已打过补丁（$PLATFORM）"
	exit 0
fi

TMPDIR="$(mktemp -d /tmp/loticc-guard.XXXXXX)" || exit 1
trap 'rm -rf "$TMPDIR"' EXIT

# ---------------------------------------------------------------- 函数块
cat > "$TMPDIR/funcs.sh" <<'LOTICC_FUNCS'
# ---------------------------------------------------------------------------
# [loticc-guard] 升级时的 rootfs 自动扩满
#
# sysupgrade 的 stage2 会先 pivot_root 到 ramfs，再把旧 root 置只读并 umount
# （见 /lib/upgrade/stage2 的 switch_to_ramfs），所以 platform_do_upgrade 里
# 此时 /dev/vda2 是「未挂载」状态 —— 正好是 resize2fs 唯一可靠的离线环境。
# ext4 合并镜像被写回原厂固件后（rootfs 退回 300MB 左右），在这里一次性扩回
# 整个分区，不需要人工再跑扩容教程，也不会踩在线扩容的保留 GDT 报错。
# ---------------------------------------------------------------------------
loticc_is_ext4() {
	[ "$(dd if="$1" bs=1 skip=1080 count=2 2>/dev/null |
		hexdump -v -n 2 -e '1/1 "%02x"')" = "53ef" ]
}

loticc_is_squashfs() {
	[ "$(dd if="$1" bs=4 count=1 2>/dev/null |
		hexdump -v -n 4 -e '1/1 "%02x"')" = "68737173" ]
}

platform_grow_rootfs() {
	local diskdev="$1" rootpart rc

	# x86 的 rootfs 固定在 p2
	export_partdevice rootpart 2 || return 0

	loticc_is_squashfs "/dev/$rootpart" && return 0
	loticc_is_ext4 "/dev/$rootpart" || return 0

	if ! command -v e2fsck >/dev/null 2>&1 || ! command -v resize2fs >/dev/null 2>&1; then
		v "WARNING: e2fsck/resize2fs not available in ramfs, rootfs stays at image size"
		return 0
	fi

	v "rc: offline fsck + resize on /dev/$rootpart (root is unmounted at this stage)"
	e2fsck -f -y "/dev/$rootpart" >/dev/null 2>&1
	rc=$?
	if [ "$rc" -ge 4 ]; then
		v "WARNING: e2fsck rc=$rc, resize skipped, rootfs stays at image size"
		return 0
	fi

	if resize2fs "/dev/$rootpart" >/dev/null 2>&1; then
		sync
		v "rc: rootfs grown to full partition size"
	else
		v "WARNING: resize2fs failed, rootfs stays at image size"
	fi
	return 0
}
LOTICC_FUNCS

# ---------------------------------------------------------------- 分区表比较
cat > "$TMPDIR/newdiff.txt" <<'LOTICC_DIFF'
	# [loticc-guard] 只比较「镜像里出现的分区」：
	#   · 盘上多出来的数据分区（p3 IMMO_OVERLAY）不算布局变化，不会再整盘重写
	#   · p2 被扩容过（大小变了、起点没变）也不算布局变化
	#   · 但镜像分区比盘上同号分区还大 → 装不下，必须回退整盘写
	diff="$(awk 'FNR == NR { ds[$1] = $2; dz[$1] = $3; next }
		(!($1 in ds) || ds[$1] != $2 || $3 > dz[$1]) { print $0 }' \
		/tmp/partmap.bootdisk /tmp/partmap.image)"
LOTICC_DIFF

# ---------------------------------------------------------------- 写入长度 clamp
cat > "$TMPDIR/clamp.txt" <<'LOTICC_CLAMP'
		# [loticc-guard] 写入长度不超过盘上该分区大小，绝不越过 p2 边界写进数据分区
		dsize="$(awk -v p="$part" '$1 == p { print $3 }' /tmp/partmap.bootdisk)"
		if [ -n "$dsize" ] && [ "$size" -gt "$dsize" ]; then
			v "rc: clamp partition $part from $size to $dsize sectors"
			size="$dsize"
		fi
LOTICC_CLAMP

# ---------------------------------------------------------------- 写完后扩满
cat > "$TMPDIR/grow.txt" <<'LOTICC_GROW'
	# [loticc-guard] ext4 合并镜像：此刻 root 已被 stage2 卸载，可安全离线扩回整个 p2
	platform_grow_rootfs "$diskdev"

LOTICC_GROW

# ---------------------------------------------------------------- 打补丁
awk -v FUNCS="$TMPDIR/funcs.sh" -v ND="$TMPDIR/newdiff.txt" \
	-v CLAMP="$TMPDIR/clamp.txt" -v GROW="$TMPDIR/grow.txt" '
BEGIN {
	while ((getline l < FUNCS) > 0) fn = fn l "\n"
	while ((getline l < ND) > 0) nd = nd l "\n"
	while ((getline l < CLAMP) > 0) cl = cl l "\n"
	while ((getline l < GROW) > 0) gr = gr l "\n"
}
{
	if (index($0, "RAMFS_COPY_BIN=") == 1 && !r) {
		# 保留原有工具（例如 patch-image 的 rescue 补丁加的 fdisk），只补缺的
		v = $0
		sub(/^[^=]*=/, "", v)
		gsub(/["\047]/, "", v)
		gsub(/^[ \t]+|[ \t]+$/, "", v)
		add = ""
		if (v !~ /(^|[ \t])e2fsck([ \t]|$)/) add = add " e2fsck"
		if (v !~ /(^|[ \t])resize2fs([ \t]|$)/) add = add " resize2fs"
		print "RAMFS_COPY_BIN=\047" v add "\047"
		r = 1
		next
	}
	if (index($0, "grep -F -x -v -f /tmp/partmap.bootdisk") > 0) {
		printf "%s", nd
		next
	}
	if (index($0, "platform_do_upgrade() {") == 1 && !f) {
		printf "%s\n", fn
		f = 1
	}
	if (index($0, "if export_partdevice partdev $part; then") > 0 && !c) {
		printf "%s", cl
		c = 1
	}
	if (index($0, "Writing new UUID to /dev/$diskdev") > 0 && !g) {
		printf "%s", gr
		g = 1
	}
	print
}
' "$PLATFORM" > "$TMPDIR/platform.sh.new"

if ! sh -n "$TMPDIR/platform.sh.new" 2>/dev/null; then
	echo "失败：补丁后语法检查不通过，原文件保持不动"
	exit 1
fi

if ! grep -q "$MARK" "$TMPDIR/platform.sh.new"; then
	echo "失败：补丁没有真正落到文件里，原文件保持不动"
	exit 1
fi

# 用 cat 覆盖以保留原 inode 与权限位
cat "$TMPDIR/platform.sh.new" > "$PLATFORM"
echo "已打补丁：$PLATFORM"
