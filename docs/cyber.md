# Arch 安全工作站配置文档

目标：把 Arch 配置成可以独立承担日常安全分析、测试与实验的主力系统；Kali 物理系统保留为后备及无线硬件层实验用途，日常 Kali 工具改为 distrobox 容器按需提供。

对应脚本：本目录下的 [`arch-security-setup.sh`](./arch-security-setup.sh)（仓库原始位置为 `scripts/arch-security-setup.sh`）。
本副本放在 Arch 用户主目录 `~` 下，可直接在 Arch 上运行 `./arch-security-setup.sh`。  
本文档按 2026-12-17 本机核对结果编写。

## 0. 当前状态与缺口

已具备（脚本会自动跳过）：

| 类别 | 已有 |
|---|---|
| 系统 | Arch Linux，`linux-zen` 7.3.8，`amd-ucode`，btrfs（compress=zstd），15G swap |
| 图形/网络 | KDE Plasma 6 + SDDM，NetworkManager，PipeWire，蓝牙，TLP |
| 安全基础 | `ufw`（默认入站 DROP，已有 syncthing 局域网规则），`nftables`，`audit`，timeshift（btrfs 每日/每周快照，见 `timeshift.json`），keepassxc，gocryptfs，tpm2-tss |
| 虚拟化/容器 | docker（用户 `virtualguard` 已在 docker 组）、podman、distrobox、qemu、virtualbox、nix、wine |
| 逆向/二进制 | IDA Pro 9.5、gdb、pwndbg、`python-pwntools`、`ropgadget`、capstone、rust/go/jdk21/python |
| 网络 | nmap、tcpdump、socat、proxychains-ng |
| 其他 | 官方源 + archlinuxcn 源、paru/yay、chezmoi、os-prober + grub 双系统 |

待补：

- 加固：`apparmor` 及其 service、`auditd` 未启用、sysctl 加固未配置；ufw 已在用，只需确认默认策略与开机启用。
- 虚拟化：libvirt / virt-manager / OVMF / swtpm 未装，`kvm`、`libvirt` 组未加入。
- 工具：Wireshark/tshark、Metasploit、hashcat/john/hydra、Web 扫描、Ghidra/radare2/rizin、取证工具、隧道/匿名工具等未装。
- 容器：distrobox 里没有 Kali 容器。
- 引导：共享 swap 上的休眠配置冲突需要人工决定；`/etc/systemd/system` 里有几个异常命名的 `.service` 文件需要人工确认。

## 1. 执行方式

### 方式 A：在已启动的 Arch 上执行（推荐，能覆盖全部阶段）

先把包含本文档和脚本的提交同步到 Arch 上的仓库副本（`/home/virtualguard/.local/share/chezmoi`），然后：

```bash
cd ~

# 1) root 阶段：先预览，再执行
sudo ./arch-security-setup.sh --dry-run
sudo ./arch-security-setup.sh          # base + harden + virt + tools

# 2) 重新登录或重启（让用户组、sysctl、AppArmor、服务生效）

# 3) 普通用户阶段（不需要 sudo，paru 会自行提权）
./arch-security-setup.sh --only aur
./arch-security-setup.sh --only kali
```

脚本默认阶段：

| 运行身份 | 默认阶段 | 可选阶段 |
|---|---|---|
| root（`sudo` / chroot） | `base harden virt tools` | 仅上述四个 |
| 普通用户 | `aur` | `aur`、`kali` |

### 方式 B：在 Kali 中挂载 Arch 后用 arch-chroot 执行（仅 root 阶段）

适用于不想先重启进 Arch 的情况。Kali 没有安装 `arch-chroot`，直接调用 Arch 分区里自带的脚本（`/mnt/arch/usr/bin/arch-chroot` 是自包含 bash 脚本）。

```bash
# 挂载 Arch 的 btrfs 子卷（当前已挂载可跳过）
bash ~/.local/share/chezmoi/scripts/mountarch.sh

# 挂载共享 ESP（grub-mkconfig 需要；确认 /mnt/arch/boot 当前为空时才挂）
sudo mount /dev/nvme0n1p1 /mnt/arch/boot

# 把脚本复制进 chroot 可见的路径（Kali 的 /home 不在 chroot 内）
sudo cp ~/.local/share/chezmoi/scripts/arch-security-setup.sh /mnt/arch/tmp/

# 预览并执行 root 阶段
sudo /mnt/arch/usr/bin/arch-chroot /mnt/arch bash /tmp/arch-security-setup.sh --dry-run
sudo /mnt/arch/usr/bin/arch-chroot /mnt/arch bash /tmp/arch-security-setup.sh

# 清理
sudo rm /mnt/arch/tmp/arch-security-setup.sh
```

chroot 内脚本会自动降级以下动作（并在输出中说明）：

- `sysctl --system` 不执行（避免改到当前 Kali 内核），配置写入文件，下次启动 Arch 生效；
- `ufw --force enable`、`systemctl start` 等跳过，仅 `systemctl enable` 建立开机符号链接；
- `aur`、`kali` 阶段必须在已启动的 Arch 上以普通用户运行，chroot 中会报错退出。

### 脚本参数

```text
-n, --dry-run        只打印将要执行的命令，不修改系统
    --only STAGES    只运行指定阶段（逗号分隔，如 --only base,tools）
    --skip STAGES    跳过指定阶段（如 --skip tools）
    --user NAME      指定加入 libvirt/kvm/docker 组的用户名
                     （默认 SUDO_USER，否则取 uid 1000 用户）
    --no-sync        跳过 pacman -Syu
-h, --help           帮助
    --list           列出阶段
```

## 2. 各阶段说明

### 2.1 `base` — 更新与维护

- 执行 `pacman -Syu --noconfirm`（`--no-sync` 可跳过；失败会中止并提示检查网络/镜像/keyring）。
- 安装 `reflector`、`pacman-contrib`、`base-devel`（已装会跳过）。
- 启用 `fstrim.timer`、`paccache.timer`。
- 检查 `archlinuxcn-keyring`（已在 Arch 上安装）。

镜像源**不会**被脚本自动改写（避免在 chroot 断网或覆盖现有可用源）。需要时手动执行：

```bash
sudo cp /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.bak.$(date +%Y%m%d)
sudo reflector --country China --protocol https --latest 20 --sort rate \
  --save /etc/pacman.d/mirrorlist
```

注意 `/etc/pacman.d/mirrorlist` 在 chezmoi 中由 `system/arch/etc/pacman.d/mirrorlist` 管理，如需长期保留请在 Arch 里运行 `dotfiles backup` 后提交，或同步修改仓库副本。

### 2.2 `harden` — 安全基线

- 安装 `ufw`、`apparmor`、`audit`。
- `ufw`：`default deny incoming`、`default allow outgoing`；启用 `ufw.service`；已启动系统上执行 `ufw --force enable`。已有 syncthing 规则保留不动。
- 写入 `/etc/sysctl.d/99-hardening.conf`：

  ```ini
  kernel.kptr_restrict = 2
  kernel.dmesg_restrict = 1
  kernel.yama.ptrace_scope = 1
  fs.suid_dumpable = 0
  fs.protected_hardlinks = 1
  fs.protected_symlinks = 1
  ```

  已启动系统上立即执行 `sysctl --system`。`ptrace_scope=1` 不影响 gdb/pwndbg 调试自己启动的子进程。  
  `/etc/sysctl.d` 已在 `dotfiles.toml` 的 `etc.extra` 中，之后 `dotfiles backup` 会自动收入该文件。
- 启用 `apparmor.service` 和 `auditd.service`。
- AppArmor 检查：已启动系统上脚本会查看 `/sys/kernel/security/lsm` / `aa-enabled`。如提示未启用，检查 `/etc/default/grub` 的 `GRUB_CMDLINE_LINUX_DEFAULT`，必要时加入：

  ```text
  lsm=landlock,lockdown,yama,integrity,apparmor,bpf
  ```

  然后确保 ESP 挂在 `/boot` 再执行 `grub-mkconfig -o /boot/grub/grub.cfg`。该文件由 chezmoi 管理（`system/arch/etc/default/grub`），长期修改应先改仓库再 `dotfiles apply`，避免下次 backup 覆盖。

### 2.3 `virt` — KVM/QEMU + libvirt

- 安装 `qemu-desktop`、`libvirt`、`virt-manager`、`edk2-ovmf`、`swtpm`、`libvirt-dbus`、`dnsmasq`。
- `systemctl enable libvirtd.socket`（已启动系统上同时 start）。
- 将桌面用户（默认 uid 1000，即 `virtualguard`）加入 `libvirt`、`kvm`、`docker` 组。
- 组变更需要重新登录/重启才生效。
- 16G 内存下建议同时只开一台 4–8G 的 VM；容器优先。VirtualBox 保留仅作兼容用途。

### 2.4 `tools` — 官方仓库安全工具

按类别分批安装，单组失败不会阻塞其他组（但最终退出码为 1 并列出提示）：

| 类别 | 包 |
|---|---|
| 抓包/网络 | `wireshark-qt` `wireshark-cli`（提供 `tshark`）`termshark` `tcpdump` `ngrep` `nmap` `masscan` `zmap` `rustscan` `arp-scan` `bind`（dig）`whois` `mtr` `iftop` `nethogs` `bandwhich` `hping` `tcpreplay` `macchanger` `socat` `dog` |
| MITM | `bettercap` `ettercap` `dsniff` `mitmproxy` |
| 隧道/匿名 | `openvpn` `wireguard-tools` `tor` `torsocks` `torbrowser-launcher` `sshuttle` `iodine` `openconnect` `cloudflared` `tailscale` `zerotier-one` |
| Web | `sqlmap` `nikto` `gobuster` `wpscan` `zaproxy` `sslscan` `testssl.sh` `exploitdb` `metasploit` |
| 口令 | `hashcat` `john` `hydra` `medusa` `ncrack` |
| 二进制/逆向 | `gdb` `radare2` `rizin` `iaito` `ghidra` `jadx` `android-tools` `patchelf` `checksec` `ropgadget` `ropper` `one_gadget` `pwndbg` `python-pwntools` `strace` `ltrace` `binwalk` `yara` `python-yara` `capstone` `unicorn` `keystone` `python-pefile` `upx` `impacket` `python-scapy` `scapy` |
| 取证/IR | `volatility3` `sleuthkit` `libewf` `testdisk` `foremost` `ssdeep` `perl-image-exiftool` `clamav` `rkhunter` `lynis` |
| 虚拟化/容器 | `qemu-desktop` `libvirt` `virt-manager` `edk2-ovmf` `swtpm` `libvirt-dbus` `dnsmasq` `distrobox` `docker` `docker-buildx` `docker-compose` `bubblewrap` `kubectl` `k9s` |
| GPU 口令 | `opencl-mesa` `clinfo` |

说明：

- 不安装 `openbsd-netcat`：本机 `nc` 已由 `gnu-netcat` 提供，两者冲突；`ncat` 随 `nmap` 提供。
- 不安装官方源里的 `cutter`：Arch 官方的 `cutter` 是“切断 TCP 连接”的工具，不是 rizin 的逆向 GUI；逆向 GUI 用 `iaito`（r2）或 `ghidra`。
- `tshark` 由 `wireshark-cli` 提供，没有单独的 `tshark` 包。
- Wireshark 抓包权限：Arch 的 `wireshark-cli` 会为 `/usr/bin/dumpcap` 设置 `cap_net_raw,cap_net_admin`；若普通用户仍无法抓包，执行 `sudo setcap cap_net_raw,cap_net_admin+eip /usr/bin/dumpcap`。

### 2.5 `aur` — AUR 工具（普通用户）

通过 `paru`（找不到时用 `yay`）逐包安装，失败项会汇总并在最后报告，可单独重试：

```bash
paru -S --needed ffuf nuclei subfinder feroxbuster whatweb dalfox seclists \
  frida chisel ligolo-ng burpsuite netdiscover dc3dd \
  wfuzz arjun dirsearch waybackurls assetfinder katana gau \
  naabu dnsx tlsx massdns amass autopsy
```

说明：

- 包名已于 2026-12-17 在 AUR RPC 核对存在；AUR 随上游更新，个别包构建失败时看输出后单独重试或跳过。
- `autopsy` 体积较大，不需要可跳过。
- **`httpx` 不加进 AUR 批量安装**：ProjectDiscovery 的 `httpx-bin` 与已安装的 Python `python-httpx` 都可能提供 `/usr/bin/httpx`，有文件冲突风险。需要时用 `go install github.com/projectdiscovery/httpx/cmd/httpx@latest`（装到 `~/go/bin/httpx`），或直接进 Kali 容器使用。
- `apktool`、`capa` 这次没有在 AUR 按原名查到可靠包：前者用 Kali 容器，后者用 `uv tool install flare-capa`。`angr` 同理用 `uv tool install angr`。
- 字典：`seclists` 安装到 `/usr/share/seclists`。`rockyou.txt` 可从 Kali 复制：

  ```bash
  # 在 Kali 上执行
  sudo cp /usr/share/wordlists/rockyou.txt.gz /mnt/arch/home/virtualguard/wordlists/ 2>/dev/null || true
  ```

  或直接在 Kali 容器里用 `/usr/share/wordlists`。

### 2.6 `kali` — Kali 容器（普通用户，需已启动 Arch）

```bash
./arch-security-setup.sh --only kali
```

脚本行为：

1. 检查 docker 正在运行（否则提示先 `sudo systemctl start docker`）。
2. 若不存在名为 `kali` 的 distrobox 则创建：

   ```bash
   distrobox create --name kali \
     --image docker.io/kalilinux/kali-rolling:latest \
     --yes \
     --additional-flags "--cap-add=NET_RAW --cap-add=NET_ADMIN"
   ```

3. 在容器内执行 `apt-get update` 并安装 `kali-linux-headless`（首次下载量较大）。

之后进入容器：`distrobox enter kali`；临时一次性运行：

```bash
docker run --rm -it --network host --cap-add=NET_RAW --cap-add=NET_ADMIN \
  kalilinux/kali-rolling bash
```

注意：

- 容器内没有 systemd，但命令行工具、Metasploit、sqlmap、Burp、seclists 等可用；GUI 程序通过 distrobox 集成显示。
- 无线监听/注入（monitor mode）依赖宿主机驱动，容器不适合：内置 MediaTek MT7922（`0b48:7922`，mt76）支持 monitor mode 但注入支持有限；需要这类测试时用**外置 USB 无线网卡 + KVM 中的 Kali VM（USB 直通）**，或直接在 Arch 宿主机上配合外置网卡使用 `aircrack-ng`/`hcxdumptool`/`kismet`。
- 需要 PCI/USB 直通时，在 Arch 内核参数加 `amd_iommu=on iommu=pt`（同样先改 chezmoi 管理的 `system/arch/etc/default/grub`，再 `grub-mkconfig`）。

## 3. 需要人工处理的事项

### 3.1 共享 swap 与休眠冲突（重要）

Arch 与 Kali 共用 `/dev/nvme0n1p1`（ESP）和同一个 swap 分区（`UUID=4d146932-2693-481f-b6f2-b5b260a2d716`）。Arch 的 GRUB 命令行含 `resume=UUID=...`。

- 在任一侧休眠后启动另一侧，另一侧会使用/改写该 swap，导致休眠镜像损坏。
- 二选一处理：
  - **推荐**：去掉 Arch 的 `resume=...` 并避免在共享 swap 上休眠——修改 chezmoi 仓库的 `system/arch/etc/default/grub`，移除 `resume=UUID=...`，在 Arch 上 `dotfiles apply`（或直接改 `/etc/default/grub` 后记得 `dotfiles backup`），确认 `/boot` 是 ESP 后运行 `sudo grub-mkconfig -o /boot/grub/grub.cfg`；
  - 或者在两边都关闭休眠，并严格遵守“休眠后不启动另一系统”。

### 3.2 `/etc/systemd/system` 异常单元

Arch 的 `/etc/systemd/system` 目录下有：

- `#.service`
- `屏蔽以下服务以避免冲突，确保.service`
- `无线设备的开关选项可以正确运行.service`

脚本不会删除它们。请在 Arch 上确认用途：若是早期笔记/误创建的残留，直接 `sudo rm` 对应文件（注意 unit 名含 `#` 和中文，用引号或 `find -print0`）。

### 3.3 其它建议

- 根分区当前**没有 LUKS 全盘加密**。敏感资料用已安装的 gocryptfs / Plasma Vault 加密，重装时再考虑 LUKS。
- timeshift 已配置 btrfs 每日/每周快照（`timeshift.json`）；可选安装 `grub-btrfs` 在 GRUB 里直接回滚快照。
- 需要固件更新时可装 `fwupd`；需要 Secure Boot 自签可考虑 `sbctl`。
- BlackArch 源不建议全量启用，和官方包/Python 包易冲突；缺的工具优先用官方源 / AUR / `uv tool` / Kali 容器。

## 4. 验证清单

重启并重新登录后，在 Arch 上执行：

```bash
# 系统与加固
cat /sys/kernel/security/lsm          # 应包含 apparmor
aa-enabled                            # 输出 "Yes"
sudo ufw status verbose               # Status: active, Default: deny (incoming), allow (outgoing)
sysctl kernel.kptr_restrict kernel.dmesg_restrict kernel.yama.ptrace_scope
systemctl is-enabled fstrim.timer paccache.timer ufw.service apparmor.service auditd.service libvirtd.socket

# 用户组
id | tr ' ' '\n' | grep -E 'libvirt|kvm|docker'
virsh list --all                      # 能连接 libvirt

# 工具
nmap --version
tshark --version
wireshark --version
msfconsole --version | head -1
hashcat -I                            # 应能看到 Radeon 780M / OpenCL 平台
clinfo | grep -i 'Device Name'
python3 -c 'import pwn, scapy; print("pwn/scapy ok")'
sudo aa-status | head

# 容器
docker info >/dev/null && echo docker-ok
distrobox list
distrobox enter kali -- bash -lc 'command -v msfconsole sqlmap nikto gobuster'
```

## 5. 回滚

- 软件包：`sudo pacman -Rns <pkg...>`（只卸载本次新增的包；脚本不会删除已有包）。
- 服务/组：
  - `sudo systemctl disable --now apparmor.service auditd.service libvirtd.socket ufw.service`
  - `sudo gpasswd -d virtualguard libvirt`（`kvm`、`docker` 同理）
- sysctl：删除 `/etc/sysctl.d/99-hardening.conf`（如脚本覆盖过旧文件，同目录有 `.bak.<时间>` 备份），`sudo sysctl --system`。
- 容器：`distrobox rm -f kali`。
- 防火墙：`sudo ufw disable`（不会删除既有规则）。
- AUR：`paru -Rns <pkg...>`。

## 6. 与仓库/备份流程的关系

- 本次新增的是仓库根目录的脚本与文档，不是 chezmoi 管理的家目录文件；按 `docs/workflows_zh-CN.md` 的分支/提交流程在 Arch 和 Kali 之间同步即可。
- 脚本在 Arch 上产生的 `/etc` 改动（例如 `/etc/sysctl.d/99-hardening.conf`、`ufw.conf` 等）可以在 Arch 上以 sudo 运行 `dotfiles backup` 纳入 `system/arch/etc`；其中 `/etc/sysctl.d` 已在 `etc.extra` 列表里。
- 需要长期保留的 `/etc/default/grub`、`mkinitcpio.conf`、`pacman.d/mirrorlist` 改动，请按 `docs/arch.md` 的约定在 Arch 上通过 `dotfiles backup` 回写仓库。
