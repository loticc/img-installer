#!/bin/bash
# patch-image.sh —— wukongdaily 系 x86 固件镜像预处理器
#
# 做三件事（都可单独关闭）：
#   [1] 幂等化 /etc/uci-defaults/99-custom.sh
#       —— 已有配置（含升级后恢复的配置）时不再覆盖用户设置
#       标记文件 /etc/config/.99_custom_done 会随 sysupgrade 配置备份一起保存/恢复
#   [2] 烘焙 /etc/config/fstab 的 extroot 项
#       —— 让固件启动时优先把「独立数据分区」挂成 /overlay
#          标签固定为 IMMO_OVERLAY / ext4；分区不存在时自动回落到内部 overlay（安全）
#   [3] 给 /lib/upgrade/platform.sh 打补丁（x86 整盘升级时保住数据分区）
#       —— 固件自带的 sysupgrade 在分区布局和镜像不一致时会拿镜像整盘覆盖，
#          镜像里只有 p1/p2，安装器建的数据分区 p3（IMMO_OVERLAY）会从分区表里
#          消失 → 重启后 fstab 按 label 挂 /overlay 匹配不到 → 看起来像恢复出厂。
#          补丁会在整盘写之前记下多出来的分区、写完后用 util-linux fdisk 按原
#          起止扇区加回 GPT，数据块本来就还在盘上，所以插件都还在。
#
# 不改分区表、不改 p1(kernel/FAT)、不改镜像 UUID；只重写 p2 里的 squashfs 内容。
#
# 用法：
#   patch-image.sh <img> [out.img]           # 原地或另存
#   BAKE_EXTROOT=0 patch-image.sh <img>      # 只做 [1] 和 [3]，不烘焙 extroot
#   EXTROOT_LABEL=MY_LABEL patch-image.sh …  # 换标签
#
# 需要 root（unsquashfs 要还原 /dev 节点）与 parted / squashfs-tools。

set -Eeuo pipefail

IN="${1:?用法: patch-image.sh <img> [out.img]}"
OUT="${2:-$IN}"
BAKE_EXTROOT="${BAKE_EXTROOT:-1}"
EXTROOT_LABEL="${EXTROOT_LABEL:-IMMO_OVERLAY}"

WORK="$(mktemp -d /tmp/patchimg.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

CHANGED=0

echo "[1/6] 读取 p2 几何信息 ..."
LINE="$(parted -ms "$IN" unit s print 2>/dev/null | awk -F: '$1==2 {print; exit}' || true)"
if [ -z "$LINE" ]; then
	echo "[跳过] 没有 GPT/MBR 第 2 分区（例如 ISO 载荷），原样输出。"
	if [ "$IN" != "$OUT" ]; then cp -f "$IN" "$OUT"; fi
	exit 0
fi
P2START="$(echo "$LINE" | cut -d: -f2 | tr -d 's')"
P2END="$(echo "$LINE" | cut -d: -f3 | tr -d 's')"
P2SEC=$((P2END - P2START + 1))
echo "    p2 起始扇区=$P2START 结束扇区=$P2END 共 $((P2SEC * 512 / 1024 / 1024)) MB"

echo "[2/6] 取出 squashfs ..."
dd if="$IN" of="$WORK/root.sq" bs=512 skip="$P2START" count="$P2SEC" status=none
if ! unsquashfs -s "$WORK/root.sq" >/dev/null 2>&1; then
	echo "[跳过] p2 不是 squashfs（可能是 ext4 等），原样输出。"
	if [ "$IN" != "$OUT" ]; then cp -f "$IN" "$OUT"; fi
	exit 0
fi

echo "[3/6] 解包 rootfs ..."
unsquashfs -no-progress -d "$WORK/root" "$WORK/root.sq" >/dev/null

# ---------------------------------------------------------------- 补丁 1：99-custom.sh 幂等
TARGET="$WORK/root/etc/uci-defaults/99-custom.sh"
if [ ! -f "$TARGET" ]; then
	echo "[1/3] 镜像内没有 /etc/uci-defaults/99-custom.sh，跳过幂等补丁。"
elif grep -q 'loticc-custom-guard' "$TARGET" 2>/dev/null; then
	echo "[1/3] 99-custom.sh 已幂等，跳过。"
else
	echo "[1/3] 给 99-custom.sh 插守卫 + 打标记 ..."
	awk '
	{ lines[++n] = $0 }
	END {
		for (i = 1; i <= n; i++) {
			if (i == 1 && lines[1] ~ /^#!/) {
				print lines[1]
				print ""
				print "# loticc-custom-guard: 已有配置（含升级后恢复的配置）时不再覆盖用户设置"
				print "[ -f /etc/config/.99_custom_done ] && exit 0"
			} else if (i == n && lines[i] ~ /^[[:space:]]*exit[[:space:]]+0[[:space:]]*$/) {
				print "mkdir -p /etc/config"
				print "touch /etc/config/.99_custom_done"
				print "exit 0"
			} else {
				print lines[i]
			}
		}
	}' "$TARGET" > "$WORK/99-custom.sh.new"
	if ! grep -q '.99_custom_done' "$WORK/99-custom.sh.new"; then
		{
			echo ""
			echo "# loticc-custom-guard: 打标记，下次升级/恢复配置后不再覆盖"
			echo "mkdir -p /etc/config"
			echo "touch /etc/config/.99_custom_done"
		} >> "$WORK/99-custom.sh.new"
	fi
	chmod 755 "$WORK/99-custom.sh.new"
	mv -f "$WORK/99-custom.sh.new" "$TARGET"
	CHANGED=1
fi

# ---------------------------------------------------------------- 补丁 2：烘焙 extroot fstab
FSTAB="$WORK/root/etc/config/fstab"
if [ "$BAKE_EXTROOT" != "1" ]; then
	echo "[2/3] 按 BAKE_EXTROOT=$BAKE_EXTROOT 跳过 extroot 烘焙。"
elif [ -f "$FSTAB" ] && grep -q "option target '/overlay'" "$FSTAB"; then
	echo "[2/3] fstab 里已有 /overlay extroot 项，跳过。"
else
	echo "[2/3] 烘焙 /etc/config/fstab：label=$EXTROOT_LABEL 的分区挂为 /overlay ..."
	mkdir -p "$WORK/root/etc/config"
	if [ -f "$FSTAB" ]; then
		# 原文件末尾若无换行，补一个，避免新 section 粘在上一行
		[ -n "$(tail -c 1 "$FSTAB")" ] && echo >> "$FSTAB"
		echo >> "$FSTAB"
	fi
	cat >> "$FSTAB" <<EOF
config mount 'auto_overlay'
	option target '/overlay'
	option label '$EXTROOT_LABEL'
	option fstype 'ext4'
	option options 'rw,noatime'
	option enabled '1'
EOF
	chmod 644 "$FSTAB"
	CHANGED=1
fi

# ------------------------------------------------ 补丁 3：sysupgrade 整盘写后保住数据分区
PLATFORM="$WORK/root/lib/upgrade/platform.sh"
if [ ! -f "$PLATFORM" ]; then
	echo "[3/3] 镜像内没有 /lib/upgrade/platform.sh，跳过升级保护补丁。"
elif grep -q 'loticc-overlay-rescue' "$PLATFORM" 2>/dev/null; then
	echo "[3/3] platform.sh 已有升级保护补丁，跳过。"
elif ! grep -qF 'get_image_dd "$1" of="/dev/$diskdev" bs=4096 conv=fsync' "$PLATFORM"; then
	echo "[3/3] platform.sh 不是预期的 x86 整盘升级逻辑，跳过升级保护补丁。"
else
	echo "[3/3] 给 platform.sh 打补丁：整盘重写时保住 p3 等数据分区 ..."
	cat > "$WORK/rescue.func" <<'LOTICC_RESCUE_FUNC'
# ---------------------------------------------------------------------------
# [loticc-overlay-rescue] 整盘重写时保住「镜像里没有、盘上却有」的分区
#
# 原版 platform_do_upgrade 在分区布局与镜像不一致时会拿镜像整盘覆盖，镜像里
# 只有 p1/p2 —— 安装器建的数据分区 p3（IMMO_OVERLAY）会从分区表里消失。它的
# ext4 数据块其实没被写到（p3 起点在镜像结尾之后），但分区表里没它了，开机
# 后 fstab 按 label 挂 /overlay 匹配不到，落回内部 1G overlay，看起来像恢复出厂。
#
# 这里：整盘写之前把多出来的分区记到 /tmp/partmap.extra，写完用 util-linux
# fdisk 脚本化按原起止扇区加回 GPT（fdisk 写盘时会顺手把备份 GPT 挪到盘尾）。
# 依赖 util-linux fdisk：stage2 的 ramfs 通过 RAMFS_COPY_BIN 带进来；认不出
# util-linux fdisk 就只告警，不动盘，不影响升级本身。
# ---------------------------------------------------------------------------
platform_save_extra_partitions() {
	local diskdev="$1"
	local num start size maxend=0

	rm -f /tmp/partmap.extra /tmp/partmap.extra.keep
	[ -s /tmp/partmap.bootdisk ] && [ -s /tmp/partmap.image ] || return 0

	awk 'NR==FNR { img[$1]=1; next } !($1 in img) { print $1, $2, $3 }' \
		/tmp/partmap.image /tmp/partmap.bootdisk > /tmp/partmap.extra
	[ -s /tmp/partmap.extra ] || { rm -f /tmp/partmap.extra; return 0; }

	# 新镜像实际占用的结尾（扇区）：镜像分区表里 start+size 的最大值 + 备份 GPT 余量
	while read -r num start size; do
		[ $((start + size)) -gt "$maxend" ] && maxend=$((start + size))
	done < /tmp/partmap.image
	maxend=$((maxend + 64))

	: > /tmp/partmap.extra.keep
	while read -r num start size; do
		if [ "$start" -lt "$maxend" ]; then
			v "WARNING: partition $num (start $start) lies inside the new image, cannot be preserved"
			continue
		fi
		echo "$num $start $size" >> /tmp/partmap.extra.keep
		v "rc: preserving partition $num: start $start, size $size sectors"
	done < /tmp/partmap.extra

	mv -f /tmp/partmap.extra.keep /tmp/partmap.extra 2>/dev/null || : > /tmp/partmap.extra
	[ -s /tmp/partmap.extra ] || rm -f /tmp/partmap.extra
	return 0
}

platform_restore_extra_partitions() {
	local diskdev="$1"
	local dev num start size last out

	[ -s /tmp/partmap.extra ] || return 0

	case "$diskdev" in
		/dev/*) dev="$diskdev" ;;
		*)      dev="/dev/$diskdev" ;;
	esac

	if ! fdisk --version 2>/dev/null | grep -qi 'util-linux'; then
		v "WARNING: util-linux fdisk not available, extra partitions were NOT restored"
		return 0
	fi

	while read -r num start size; do
		last=$((start + size - 1))
		v "rc: restoring partition $num ($start-$last) ..."
		# n 新建 / 分区号 / 起始 / 结束；
		# N 是给「是否移除旧文件系统签名」这类提问留的「否」（util-linux 2.41
		#   只提示不提问，N 会被当成无效命令忽略，不影响后续）；
		# w 写入（同时把备份 GPT 修正到盘尾）
		out="$(printf 'n\n%s\n%s\n%s\nN\nw\n' "$num" "$start" "$last" |
			fdisk "$dev" 2>&1)" || true
		if echo "$out" | grep -q 'altered'; then
			v "rc: partition $num restored"
		else
			v "WARNING: failed to restore partition $num"
		fi
	done < /tmp/partmap.extra

	sync
	sleep 1
	partx -a - "$dev" >/dev/null 2>&1 || true
	rm -f /tmp/partmap.extra
	return 0
}
LOTICC_RESCUE_FUNC

	cat > "$WORK/patch-platform.awk" <<'LOTICC_AWK'
BEGIN {
	while ((getline line < FUNCS) > 0)
		funcs = funcs line "\n"
	close(FUNCS)
	done_insert = 0
}
{
	if (!done_insert && $0 ~ /^platform_do_upgrade\(\)/) {
		printf "%s\n", funcs
		done_insert = 1
	}
	if ($0 ~ /get_image_dd "\$1" of="\/dev\/\$diskdev" bs=4096 conv=fsync/) {
		print "\t\t# [loticc-overlay-rescue] 先记下盘上多出来的分区，整盘写完加回"
		print "\t\tplatform_save_extra_partitions \"$diskdev\""
		print $0
		next
	}
	if ($0 ~ /partx -a - "\/dev\/\$diskdev"/) {
		print $0
		print "\t\t# [loticc-overlay-rescue] 把整盘写丢掉的数据分区加回分区表"
		print "\t\tplatform_restore_extra_partitions \"$diskdev\""
		next
	}
	if ($0 ~ /v "Partition layout has changed\. Full image will be written\."/) {
		print $0
		print "\t\tv \"Extra data partitions on the disk (e.g. the overlay partition) will be restored after writing.\""
		next
	}
	print
}
LOTICC_AWK

	# 1) RAMFS_COPY_BIN 里补上 fdisk（stage2 的 ramfs 需要它）
	if ! grep -q 'RAMFS_COPY_BIN' "$PLATFORM"; then
		sed -i "1a\\
RAMFS_COPY_BIN='fdisk'" "$PLATFORM"
	fi
	sed -i "s/^RAMFS_COPY_BIN='\\([^']*\\)'\$/RAMFS_COPY_BIN='\\1 fdisk'/" "$PLATFORM"
	if ! grep -q "RAMFS_COPY_BIN=.*fdisk" "$PLATFORM"; then
		sed -i "/^RAMFS_COPY_BIN=/a\\
RAMFS_COPY_BIN=\"\\\$RAMFS_COPY_BIN fdisk\"" "$PLATFORM"
	fi

	# 2) 插入两个函数 + 在整盘写分支里挂上调用
	awk -v FUNCS="$WORK/rescue.func" -f "$WORK/patch-platform.awk" \
		"$PLATFORM" > "$WORK/platform.sh.new"

	# 3) 语法检查通过才落盘
	if [ -s "$WORK/platform.sh.new" ] && sh -n "$WORK/platform.sh.new" 2>/dev/null; then
		PERM="$(stat -c %a "$PLATFORM")"
		mv -f "$WORK/platform.sh.new" "$PLATFORM"
		chmod "$PERM" "$PLATFORM"
		CHANGED=1
		echo "    platform.sh 已打补丁（整盘写后自动恢复数据分区）"
	else
		echo "    [警告] 打补丁后的 platform.sh 语法检查未通过，保持原样。"
	fi
fi

if [ "$CHANGED" = "0" ]; then
	echo "没有需要修改的内容，原样输出。"
	if [ "$IN" != "$OUT" ]; then cp -f "$IN" "$OUT"; fi
	exit 0
fi

echo "[4/6] 重新打包 squashfs（xz / 256K，与原镜像一致）..."
mksquashfs "$WORK/root" "$WORK/new.sq" -comp xz -b 256K -noappend -no-progress -processors "$(nproc)" >/dev/null
NEWBYTES=$(stat -c %s "$WORK/new.sq")
echo "    新 squashfs: $((NEWBYTES / 1024 / 1024)) MB / p2 可用 $((P2SEC * 512 / 1024 / 1024)) MB"
if [ "$NEWBYTES" -gt $((P2SEC * 512)) ]; then
	echo "错误：新 squashfs 超过 p2 容量，放弃修改"
	exit 1
fi

echo "[5/6] 回写镜像 ..."
cp -f "$IN" "$WORK/out.img"
dd if="$WORK/new.sq" of="$WORK/out.img" bs=512 seek="$P2START" conv=notrunc status=none
sync
mv -f "$WORK/out.img" "$OUT"

echo "[6/6] 完成：$(stat -c %s "$OUT") 字节 → $OUT"
echo "    p1/GPT 未变；rootfs 内已应用：99-custom 幂等 + extroot fstab + sysupgrade 数据分区保护"
