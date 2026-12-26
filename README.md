# img-installer
它是一个基于Debian Live系统的img镜像安装器。采用github action构建打包。目前实现了在x86-64设备上 快速安装armbian和openwrt的功能。 
![1](https://github.com/user-attachments/assets/6635cb83-6164-4be7-ab1e-fff421b3dc2f)


## 背景解读
- 嵌入式设备的系统通常采用img格式,一般出现在ARM设备中，安装方式通常是线刷、烧录SD卡等方式。
- 但近年来，openwrt 和 armbian 也逐渐兼容适配通用型x86-64设备,随着软路由和NAS虚拟机逐渐普及。
- 显然针对ARM设备的烧录方法 不太适合x86-64设备（含虚拟机）。无论是借助PE还是借助dd 都需要传递固件文件。显得低效和复杂。
- 如何让openwrt/armbian 等小众x86-64的Linux系统 像安装普通系统一样简单呢 希望本项目给你一个满意的答案。

## 使用方式
[图文教学](https://club.fnnas.com/forum.php?mod=viewthread&tid=26293)
1. 虚拟机使用：各种虚拟机直接选择iso即可
2. 物理机使用：建议将iso放入ventoy的U盘中
3. https://www.ventoy.net/cn/download.html
5. 视频教学：[![YouTube](https://img.shields.io/badge/YouTube-123456?logo=youtube&labelColor=ff0000)](https://youtu.be/6FWyACrNQIg)
[![Bilibili](https://img.shields.io/badge/Bilibili-123456?logo=bilibili&logoColor=fff&labelColor=fb7299)](https://www.bilibili.com/video/BV1AyZcBsErt/)
- 【第一集 ESXI虚拟机 和 物理机使用】https://youtu.be/6FWyACrNQIg   【B站】https://www.bilibili.com/video/BV1DQXVYFENr
- 【第二集 飞牛NAS】https://youtu.be/RRBFc58SwXQ  【B站】https://www.bilibili.com/video/BV1gPXCYyEc2
- 【第三集 Hyper-V、绿联NAS虚拟机、飞牛虚拟机使用教程】 https://www.bilibili.com/video/BV1BoZVYsE7b
- 【第四集 PVE虚拟机里如何使用img安装器】https://www.bilibili.com/video/BV1Rx5Qz4EZB
- 【第五集 绿联NAS安装immortalwrt25.12】https://www.bilibili.com/video/BV1AyZcBsErt/

6. 具体的操作方法是:在安装器所在系统里输入 `ddd` 命令 方可调出安装菜单
   ![localhost lan - VMware ESXi 2025-03-20 10-14-45](https://github.com/user-attachments/assets/ddae80a0-9ff5-4d63-83b5-1f49da18b008)


## 项目说明和相关Feature
1. 此项目生成的ISO同时 支持物理机 和 虚拟机的安装
2. 此项目生成的安装器用于各种常见的img格式嵌入式系统:`OpenWrt`、`Armbian`、`HAOS`、`LibreELEC`等
3. 其中OpenWrt分为istoreos、immortalwrt、EzOpWrt、eSirOpenWrt 安装器。实际上安装任意一种即可，因为换固件可在网页里随时换。
4. istoreos 在虚拟机上并没有安装器,因此本项目算是一种补充。（物理机安装istoreos就可以忽略本项目了）
5. armbian 安装器 目前构建2种 一种是minimal 一种是标准版 较低配置的x86-64设备建议使用minimal 比如（wyse3040瘦客户机）
6. HAOS可自定义下载地址,默认构建HAOS 15.0 `haos_generic-x86-64-15.0.img.xz`
7. 支持自定义openwrt镜像生成iso安装器,其中openwrt镜像的压缩包格式是`img.gz` `img.zip` `img.xz`三种

## 自定义镜像安装器（custom2）

配合 `Build Custom2 Image Installer ISO` 工作流使用：填一个镜像下载地址，Action 会把它打成专属安装器 ISO。

- **下载地址支持 `http://` 和 `https://`**，不强制 HTTPS。只对 https 地址保留证书校验，不会为了 http 关掉 TLS 校验。
- **载荷只接受 `.img.gz` / `.img.xz` / `.img.zip`**（三个里必须恰好一个 `.img`）。
  ISO 载荷已移除：把 ISO 当 raw 镜像 dd 进盘不会写引导，装完不可启动，所以干脆不再提供这个选项。
- 写盘后安装器会在磁盘剩余空间自动建一个独立数据分区（默认 p3，ext4，label `IMMO_OVERLAY`），并让固件开机把它挂成 `/overlay`。
  这样插件拿到整盘空间。升级固件时：同布局只写 p1/p2，p3 原样保留；布局变了走整盘写时由镜像里打好的
  **升级保护补丁**把 p3 加回分区表（详见下文「升级保护」一节）。

## extend-disk.sh：交互式「把硬盘没用完的空间用起来」

已经刷好固件、盘没吃满的情况用它。粘贴一条链接就跑，全程中文菜单，会先列磁盘再列分区，动手前要你输入 YES。

> 这个脚本已经拆成独立项目维护：**https://github.com/loticc/openwrt-extend-disk**（README 里有三种动作的完整说明和推荐用法）。

```sh
wget -qO- https://cdn.jsdelivr.net/gh/loticc/openwrt-extend-disk@main/extend-disk.sh | sh -s
```

菜单流程：

1. 列出所有硬盘（型号 / 容量 / GPT 或 MBR）→ 选一块
2. 打印该盘分区表：起始、结束扇区、大小、分区号、文件系统、label、挂载点，并算出**尾部还有多少空间没被占用**
3. 选动作：
   - **1 扩容已有分区** — 只改分区结尾、不动起点；ext4 用 `resize2fs`、xfs 用 `xfs_growfs`、btrfs、f2fs 分别处理，ext4/xfs/btrfs 在线扩不用重启
   - **2 用剩余空间新建分区** — 可选填 label、可选挂到 `/mnt/xxx`（写 fstab）
   - **3 新建分区并接管为 `/overlay`** — 自动把当前 `overlay/upper`（你的插件本体）复制过去，重启后 `/overlay` 就在新分区上

非交互用法：

```sh
sh extend-disk.sh --list                              # 只列全部磁盘
sh extend-disk.sh --disk /dev/sda --info              # 看某块盘的分区表
sh extend-disk.sh --disk /dev/sda --resize 3 --yes    # 扩第 3 个分区（序号见 --info）
sh extend-disk.sh --disk /dev/sda --new --label DATA --mount /mnt/data --yes
sh extend-disk.sh --disk /dev/sda --new --as-overlay --yes
```

两个关键约束（脚本自己会拦住）：

- **squashfs 分区扩不了**。OpenWrt 的 p2 就是 squashfs，选中它时会直接提示「改用 2 或 3 新建分区」——这正是刷完镜像后盘没吃满的正确解法。
- 扩容只允许**往后延伸**：如果目标分区后面还有别的分区，脚本只扩到下一个分区的起点前，绝不覆盖它。

尾部一律预留 34 扇区给 GPT 备份表（MBR 上相当于牺牲 17KB），所以不会把备份 GPT 写坏。

### 三个脚本怎么分工

| 脚本 | 场景 | 是否交互 |
|---|---|---|
| Custom2 安装器（`ddd`） | 全新刷机 | 装的时候自动建 overlay 分区 |
| `extroot.sh` | 已装好的机器，一条命令搞定 | 无交互、可脚本化、带 `verify` 升级体检 |
| `extend-disk.sh` | 已装好的机器，想自己看着选盘选分区 | 全交互、功能最全 |


## extroot.sh：一键独立 overlay（扩容 + 插件持久化）

已经装好系统、不想重装的时候用这个。放到设备的 `/root` 下执行即可，适配任意 OpenWrt 系（ImmortalWrt / OpenWrt / iStoreOS），不写死磁盘名和分区号。

```sh
sh extroot.sh              # 自动：overlay 还在镜像内部就迁移，已经是独立分区就扩容
sh extroot.sh check        # 只体检，不动任何东西
sh extroot.sh migrate      # 把 overlay 的 upper 层搬到独立分区（复制，不删除原数据）
sh extroot.sh grow         # 虚拟磁盘加大后，把数据分区扩到盘尾 + 在线 resize2fs
sh extroot.sh verify /path/to/新固件.img.gz   # 升级前体检：这次会不会全盘重写
```

`verify` 直接调用 `sysupgrade -T` 做只读校验：如果输出里有 `Partition layout has changed`，
说明这次升级会把整块盘重写。此时脚本会检查当前固件的 `/lib/upgrade/platform.sh` 里有没有本仓库打在镜像里的升级保护补丁（特征串 `loticc-overlay-rescue`）：

- 有补丁 → 重写后会自动把独立 overlay 分区加回分区表，数据不丢（前提见下一节）；
- 没补丁 → 脚本明确警告 overlay 会被抹掉并给出处理顺序；
- 没有这条输出 → 升级只写 p1/p2，插件安全。

`migrate` 只在**新分区**上格式化，绝不碰 p1/p2；迁移完成执行 `reboot`，
重启后 `/overlay` 就落在独立分区上，容量等于整盘剩余空间。

### 在线一条命令执行（不用先下载）

```sh
# 只体检
wget -qO- https://cdn.jsdelivr.net/gh/loticc/img-installer@master/extroot.sh | sh -s check

# 迁移到独立 overlay 分区（执行完 reboot）
wget -qO- https://cdn.jsdelivr.net/gh/loticc/img-installer@master/extroot.sh | sh -s migrate

# 磁盘加大后扩容
wget -qO- https://cdn.jsdelivr.net/gh/loticc/img-installer@master/extroot.sh | sh -s grow
```

国内设备访问 `raw.githubusercontent.com` 常不通，上面用 jsdelivr 镜像；换成你自己的 fork 仓库名即可。

### 开机自动扩容（装一次，之后永远不用管）

```sh
wget -qO /etc/init.d/extroot-autogrow \
  https://cdn.jsdelivr.net/gh/loticc/img-installer@master/extroot-autogrow
chmod +x /etc/init.d/extroot-autogrow
/etc/init.d/extroot-autogrow enable
apk add parted e2fsprogs-extra        # opkg 系统：opkg install parted e2fsprogs
```

之后只要把虚拟机/物理机磁盘加大、重启一次，`/overlay` 就自动扩到新容量：
尾部空闲 ≥ 1GiB 才动手，只做「分区变长 + ext4 在线变大」，不移动起点、不格式化。
日志用 `logread -t extroot` 查看。

### 和 Custom2 安装器的关系（重要）

- **Custom2 安装器刷机时**：`ddd` 里的 `grow_data_partition` 会在 dd 完成后自动建数据分区（p3）
  并格式化好，`patch-image.sh` 已把 fstab 烘焙进镜像 —— 刷完开机 `/overlay` 就在整盘剩余空间上，
  **不需要再跑任何扩容命令**。
- **以后升级固件时**：不会、也不应该重建 p3。多数情况升级只重写 p1/p2，p3 原样保留；
  万一新固件分区几何和盘上不一致（换了版本/换了作者打包），会触发整盘重写 —— 这时靠下一节的
  **升级保护补丁**把 p3 找回来。
- **磁盘后来加大了**：安装器那次已经过去，p3 不会自己变大 —— 用 `extroot.sh grow`
  或装上 `extroot-autogrow` 让它开机自动扩。


## 升级保护：扩容之后在线升级不再丢插件

### 问题出在哪

安装器建出来的 p3（`IMMO_OVERLAY`）是镜像里没有的分区。x86 固件的 `sysupgrade`（`/lib/upgrade/platform.sh`）会对比
「镜像分区表」和「盘上分区表」：一致就只分段写 p1/p2，p3 不动；**一旦不一致就走 `dd` 整盘写**，
分区表被镜像覆盖，p3 从分区表里消失 —— 重启后 fstab 按 label 找不到 `IMMO_OVERLAY`，只能回落到固件内部
的小 overlay，看起来就是「插件全没了、像恢复出厂」。但 p3 的数据块其实还在盘上，只是没人认它。

### 补丁做了什么（`supportFiles/custom2/patch-image.sh` 的补丁 3）

`patch-image.sh` 在打包安装器 ISO 时会把镜像 p2 里的 rootfs 解出来打三个补丁再封回去：

| 补丁 | 作用 |
|---|---|
| 1 | `99-custom.sh` 幂等守卫：已有配置时不再覆盖用户设置（避免升级后变出厂） |
| 2 | fstab 烘焙 extroot 项：`label=IMMO_OVERLAY` 的分区挂成 `/overlay`，分区不存在时自动回落内部 overlay |
| 3 | **给 `/lib/upgrade/platform.sh` 打补丁：整盘重写前记下盘上多出来的分区，写完用 `fdisk` 把它们的 GPT 条目加回分区表** |

补丁 3 的细节：

- 在 `platform_do_upgrade` 里 `get_image_dd ... bs=4096 conv=fsync`（整盘写）之前插入 `platform_save_extra_partitions`：
  用 `awk` 找出「盘上有、镜像没有」的分区（就是 p3 这种），把它们写进 `/tmp/partmap.extra`。
- 在 `partx -a - /dev/$diskdev` 之后插入 `platform_restore_extra_partitions`：
  用固件自带的 util-linux `fdisk` 按原来的**起始扇区 / 结束扇区 / 分区号**写 `n / 起点 / 终点 / N / w`，
  把分区表条目加回去（写的同时 fdisk 会把备份 GPT 挪到盘尾），再 `partx -a` 重新扫描。
  **只改分区表，不动数据块**，p3 上的 ext4 和里面的文件原样就在，重启后 fstab 按 label 直接挂上。
- 第 1 行 `RAMFS_COPY_BIN` 追加 `fdisk`，保证 stage2 的 ramfs 里也有 fdisk。
- 全程幂等：已有 `loticc-overlay-rescue` 标记就跳过；`sh -n` 语法检查不过就不改、保留原文件。

### 能保住 / 保不住

- ✅ 盘上 p3 起点在**新镜像末尾之外**（正常扩容都是这样）：整盘写后自动恢复 p3，插件和配置都还在。
- ⚠️ p3 起点落进了新镜像覆盖范围（新镜像比旧磁盘布局还大，或盘上原分区被手工撑大过）：
  数据块已经被新镜像盖掉，补丁只打印 `WARNING: partition N lies inside the new image, cannot be preserved` 并放弃恢复，不会写坏分区表。
- ⚠️ 保护补丁住在**当前固件的 platform.sh** 里，升级时 stage2 从当前系统拷 `/lib/upgrade/*.sh`。
  所以只有「装机/升级用的镜像都是本仓库 custom2 打包的（自带补丁）」才一直受保护；
  中间插一次官方/第三方未打补丁的镜像，新系统的 platform.sh 就没补丁了，再下一次升级需要重新用 custom2 打包。
- 只对 util-linux 的 `fdisk` 生效（OpenWrt 24.10/25.12 x86 官方镜像自带 `/usr/sbin/fdisk`）；
  如果固件里是 busybox fdisk，函数会打印 `WARNING: util-linux fdisk not available` 直接跳过，不会动盘。
- 同几何的普通升级（只写 p1/p2）根本不走这段代码，零影响。

### 怎么确认固件带没带补丁

```sh
grep -c loticc-overlay-rescue /lib/upgrade/platform.sh   # 输出 1 就是带补丁
```

或者升级前用 `extroot.sh verify <新固件>` 体检，带补丁的固件遇到「Partition layout has changed」也会提示安全。


## 和传统的NAS虚拟机导入img有什么区别
许多人会有疑问：现如今NAS虚拟机明明支持直接导入img镜像，为什么还要使用此安装器？
事实并非表面那样，各类NAS、虚拟机自带的img导入功能，本质只是将raw格式的img，自动转换为qcow2等虚拟磁盘格式。转换完成后，磁盘容量会严格锁定为原img的固定体积，无法自由扩容。

该模式会严重限制后续固件升级：在后台网页升级界面刷写新版固件时，只要新固件体积大于原版img固件，**即便关闭保留配置选项，依旧会刷写失败、引导跑码卡死**。核心原因就是虚拟磁盘空间被固化限制，大容量的新固件，无法写入固定小容量的磁盘内。

而我们的ISO安装器逻辑完全不同。
安装过程仅占用目标磁盘的部分空间，不会锁死磁盘上限，后续新版固件可直接覆盖写入。安装时还能自主提前设定虚拟磁盘大小，只要磁盘预留空间充足，后期可以随意更换、升级固件。

整体原理和安装传统 Windows、Linux 原版系统保持一致，解决了传统IMG导入固化容量的硬伤。


## ISO自动制作流程
本项目也是基于开源项目[debian-live](https://github.com/dpowers86/debian-live)制作.因此我的代码也是全程开源 MIT协议不变。
1. 首先构建一个debian live系统 该系统带EFI引导。
2. 在该系统内融入我们需要的img镜像和自己制作的dd写盘脚本。一起打包到filesystem.squashfs文件系统中。该过程包含了压缩,从而保证了最终的体积较小。
3. 最后将新的squashfs文件和相关文件一起打包为ISO

## 项目参考
- https://willhaley.com/blog/custom-debian-live-environment/
- https://github.com/dpowers86/debian-live
- https://github.com/sirpdboy/openwrt/releases
- https://github.com/esirplayground

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=wukongdaily/armbian-installer&type=Date)](https://star-history.com/#wukongdaily/armbian-installer&Date)



## ❤️赞助作者 ⬇️⬇️
#### 项目开发不易 感谢您的支持鼓励。<br>
[![点击这里赞助我](https://img.shields.io/badge/点击这里赞助我-支持作者的项目-orange?logo=github)](https://wkdaily.cpolar.cn/01) <br>
