# Arch 安全工作站配置文档

目标：把 Arch 配置成可以独立承担日常安全分析、测试与实验的主力系统，所需工具直接安装在 Arch 上按需使用。

对应脚本：本目录下的 [`cybersetup.sh`](../scripts/cybersetup.sh)（仓库原始位置为 `scripts/cybersetup.sh`）。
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
- 引导：共享 swap 上的休眠配置冲突需要人工决定；`/etc/systemd/system` 里有几个异常命名的 `.service` 文件需要人工确认。

## 1. 执行方式

先把包含本文档和脚本的提交同步到 Arch 上的仓库副本（`/home/virtualguard/.local/share/chezmoi`），然后：

```bash
cd ~

# 1) root 阶段：先预览，再执行
sudo ./scripts/cybersetup.sh --dry-run
sudo ./scripts/cybersetup.sh          # base + harden + virt + tools

# 2) 重新登录或重启（让用户组、sysctl、AppArmor、服务生效）

# 3) 普通用户阶段（不需要 sudo，paru 会自行提权）
./scripts/cybersetup.sh --only aur
```

脚本默认阶段：

| 运行身份 | 默认阶段 | 可选阶段 |
|---|---|---|
| root（`sudo` / chroot） | `base harden virt tools` | 仅上述四个 |
| 普通用户 | `aur` | `aur` |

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

### 2.4 安全工具

| 类别 | 官方仓库工具（`tools` 阶段） | AUR 工具（`aur` 阶段） | 使用场景 |
|---|---|---|---|
| 抓包与协议分析 | `wireshark-qt`（图形化抓包与协议解析）、`wireshark-cli`（提供 `tshark`/`dumpcap` 命令行抓包）、`termshark`（终端 Wireshark UI）、`tcpdump`（命令行抓包）、`ngrep`（按正则匹配报文）、`python-scapy`/`scapy`（构造/发送/解析自定义网络包） | — | 抓取并分析网络流量、定位协议交互、提取明文/证书/异常报文、构造测试数据包 |
| 网络发现与端口扫描 | `nmap`（主机/端口/服务与 NSE 脚本扫描）、`masscan`（高速端口扫描）、`zmap`（大网段扫描）、`rustscan`（快速端口发现）、`arp-scan`（局域网 ARP 扫描）、`hping`（构造 TCP/UDP/ICMP 探测包） | `naabu-bin`（快速端口扫描）、`netdiscover`（局域网主机发现/ARP 扫描） | 资产发现、端口与服务枚举、内网存活探测 |
| DNS / 路由 / 流量监控 | `bind`（提供 `dig` 查询）、`whois`（域名注册信息）、`dog`（`dig` 替代）、`mtr`（路由追踪与丢包诊断）、`iftop`/`nethogs`/`bandwhich`（实时带宽/进程流量监控）、`tcpreplay`（重放 pcap）、`macchanger`（修改 MAC 地址）、`socat`（网络转发/调试） | `dnsx-bin`（DNS 批量解析与探测）、`massdns`（高速批量 DNS 解析）、`tlsx-bin`（TLS 证书与握手信息采集） | DNS/域名/证书枚举、路由与链路诊断、流量监控与重放、网络转发调试 |
| 子域 / 攻击面信息收集 | — | `subfinder-bin`（被动子域发现）、`assetfinder`（域名/子域查找）、`amass-bin`（攻击面测绘与子域枚举）、`gau`（从 OTX/Wayback/Common Crawl 获取历史 URL）、`waybackurls-bin`（Wayback 历史 URL）、`katana-bin`（Web 爬虫/URL 抓取） | 被动侦察、子域/URL/攻击面收集，为后续扫描提供目标清单 |
| MITM / 中间人 | `bettercap`（网络/HTTP/蓝牙等 MITM 框架）、`ettercap`（经典 MITM/嗅探）、`dsniff`（嗅探与中间人工具集）、`mitmproxy`（交互式 HTTP/HTTPS 代理、抓包与改写） | — | 内网 ARP/DNS 欺骗、流量拦截与分析、HTTP/HTTPS 代理调试与改包 |
| 隧道 / 代理 / 匿名 | `openvpn`/`wireguard-tools`（VPN）、`tor`/`torsocks`/`torbrowser-launcher`（Tor 匿名网络）、`sshuttle`（SSH 透明代理）、`iodine`（DNS 隧道）、`openconnect`（AnyConnect/SSL VPN）、`cloudflared`（Cloudflare Tunnel）、`tailscale`/`zerotier-one`（组网 VPN） | `chisel`（HTTP 隧道，手动下载预编译二进制）、`ligolo-ng`（TUN 接口跳板/隧道） | 远程接入、内网穿透与跳板、流量代理、匿名访问 |
| Web 扫描 / 目录与参数枚举 | `sqlmap`（SQL 注入检测与利用）、`nikto`（Web 服务器扫描）、`gobuster`（目录/DNS/VHost 爆破）、`wpscan`（WordPress 扫描）、`zaproxy`（ZAP 代理与动态扫描）、`sslscan`/`testssl.sh`（TLS/SSL 配置检测）、`exploitdb`（漏洞库/exp 查询）、`metasploit`（渗透利用框架） | `ffuf-bin`（Web fuzz/目录/参数/虚拟主机）、`feroxbuster-bin`（递归目录发现）、`dirsearch`（路径扫描）、`wfuzz`（Web fuzz）、`arjun`（HTTP 参数发现）、`whatweb`（Web 指纹识别）、`nuclei-bin`（模板化漏洞扫描）、`dalfox-bin`（XSS 扫描）、`burpsuite`（Web 渗透测试平台：代理/重放/Intruder 等） | 信息泄露/目录枚举、漏洞扫描、SQLi/XSS/配置检测、手工 Web 渗透与抓包改包 |
| 口令攻击 / 哈希 | `hashcat`（GPU 哈希破解）、`john`（John the Ripper 口令破解）、`hydra`/`medusa`/`ncrack`（在线服务口令爆破） | — | 离线哈希破解、登录服务口令审计 |
| 漏洞利用 / 内网协议 | `impacket`（SMB/Kerberos/LDAP 等协议库与工具） | — | 内网协议利用、凭证与横向测试、域环境审计 |
| 二进制逆向 / 调试 / Pwn | `gdb`/`pwndbg`（调试器与增强）、`radare2`/`rizin`/`iaito`（反汇编/逆向分析，`iaito` 为 GUI）、`ghidra`（逆向与反编译套件）、`patchelf`（修改 ELF）、`checksec`（二进制缓解措施检查）、`ropgadget`/`ropper`/`one_gadget`（ROP/gadget 查找）、`python-pwntools`（CTF/漏洞利用开发）、`strace`/`ltrace`（系统调用/库调用跟踪）、`binwalk`（固件/二进制特征分析）、`capstone`/`unicorn`/`keystone`（反汇编/CPU 模拟/汇编器）、`python-pefile`（PE 解析）、`upx`（加壳/脱壳） | — | 二进制分析、漏洞复现与利用开发、调试跟踪、程序保护/脱壳分析 |
| 移动安全 / 动态插桩 | `jadx`（APK 反编译）、`android-tools`（adb/fastboot 等设备工具） | `frida-tools`（通过 PyPI 预编译 wheel 安装的 Frida CLI：`frida`、`frida-ps`、`frida-trace` 等） | Android APK 逆向、设备调试、App 运行时行为分析与绕过检测 |
| 恶意代码 / 取证 / 应急响应 | `volatility3`（内存取证）、`sleuthkit`（磁盘取证）、`libewf`（EWF 镜像）、`testdisk`（分区/文件恢复）、`foremost`（文件雕刻恢复）、`ssdeep`（相似哈希）、`perl-image-exiftool`（图片/文件元数据）、`clamav`（病毒扫描）、`rkhunter`（rootkit 检测）、`lynis`（安全审计）、`yara`/`python-yara`（规则匹配与扫描） | `dcfldd`（DoD 取证用 dd 替代，支持哈希/校验）；`autopsy`（图形化取证平台，按需手动安装） | 磁盘/内存/镜像取证、恶意样本分析、系统安全审计、数据恢复 |
| 虚拟化 / 容器 / 云原生 | `qemu-desktop`/`libvirt`/`virt-manager`/`edk2-ovmf`/`swtpm`/`libvirt-dbus`/`dnsmasq`（KVM/QEMU 虚拟机与虚拟网络、UEFI/TPM）、`distrobox`/`docker`/`docker-buildx`/`docker-compose`/`bubblewrap`（容器与沙箱）、`kubectl`/`k9s`（Kubernetes 管理） | — | 搭建隔离实验环境、运行容器化工具与靶场、云原生测试 |
| GPU 计算 | `opencl-mesa`（OpenCL 运行时）、`clinfo`（OpenCL 能力查看） | — | 为 hashcat 等工具提供 GPU/OpenCL 加速，确认设备能力 |
| 字典 / 数据 | — | `seclists`（常用爆破字典、用户名、路径、payload 集合） | 为目录扫描、口令爆破、Web fuzz 等提供词表 |

#### 2.4.1 `tools` — 官方仓库安全工具

`tools` 阶段按类别分批安装官方仓库安全工具，单组失败不会阻塞其他组（但最终退出码为 1 并列出提示）。

说明：

- 不安装 `openbsd-netcat`：本机 `nc` 已由 `gnu-netcat` 提供，两者冲突；`ncat` 随 `nmap` 提供。
- 不安装官方源里的 `cutter`：Arch 官方的 `cutter` 是“切断 TCP 连接”的工具，不是 rizin 的逆向 GUI；逆向 GUI 用 `iaito`（r2）或 `ghidra`。
- `tshark` 由 `wireshark-cli` 提供，没有单独的 `tshark` 包。
- Wireshark 抓包权限：Arch 的 `wireshark-cli` 会为 `/usr/bin/dumpcap` 设置 `cap_net_raw,cap_net_admin`；若普通用户仍无法抓包，执行 `sudo setcap cap_net_raw,cap_net_admin+eip /usr/bin/dumpcap`。

### 2.4.2 `aur` — AUR 工具（普通用户）

通过 `paru`（找不到时用 `yay`）逐包安装，失败项会汇总并在最后报告，可单独重试：

```bash
paru -S --needed ffuf-bin nuclei-bin subfinder-bin feroxbuster-bin whatweb dalfox-bin seclists \
  ligolo-ng burpsuite netdiscover dcfldd \
  wfuzz arjun dirsearch waybackurls-bin assetfinder katana-bin gau \
  naabu-bin dnsx-bin tlsx-bin massdns amass-bin
```

AUR 工具按类别分类：

| 类别 | 包 |
|---|---|
| Web 扫描 / Fuzz / 目录枚举 | `ffuf-bin` `feroxbuster-bin` `dirsearch` `wfuzz` `arjun` `whatweb` `nuclei-bin` `dalfox-bin` `burpsuite` |
| 子域 / DNS / 攻击面收集 | `subfinder-bin` `assetfinder` `amass-bin` `dnsx-bin` `massdns` `tlsx-bin` `waybackurls-bin` `katana-bin` `gau` |
| 端口 / 局域网发现 | `naabu-bin` `netdiscover` |
| 隧道 / 跳板 | `ligolo-ng` |
| 字典 / 数据 | `seclists` |
| 取证 | `dcfldd` |

说明：

- **`frida` 不通过 AUR 安装**：AUR 的 `frida` 包会依赖 `frida-v8` 并从源码编译整个 V8 引擎（且 PKGBUILD 默认 `ninja -j1`，耗时很长）。改用 PyPI 预编译 wheel：
  ```bash
  uv tool install --upgrade frida-tools
  # 或 pipx install frida-tools
  ```
  几秒即可安装，提供 `frida`、`frida-ps`、`frida-trace` 等命令；需要在 Python 中 `import frida` 时用 `uv run --with frida python ...` 或在项目 venv 中 `uv pip install frida`。如果之前装过 AUR 源码版，先执行 `sudo pacman -Rns frida python-frida`。
- 优先使用 AUR 的 `-bin` 预编译包（`ffuf-bin`、`nuclei-bin`、`subfinder-bin`、`feroxbuster-bin`、`dalfox-bin`、`waybackurls-bin`、`katana-bin`、`naabu-bin`、`dnsx-bin`、`tlsx-bin`、`amass-bin`），避免本地编译 Go/Rust 工具拖慢安装和后续更新。其中 AUR 的无后缀 `katana`（VFX 工具）不是这里需要的 ProjectDiscovery 爬虫，所以必须用 `katana-bin`；`chisel` 见下方单独说明。
- 包名已于 2026-12-19 在 AUR RPC 核对存在；个别 `-bin` 包版本可能落后于源码包（例如 `naabu-bin` 2.6.1 vs `naabu` 2.8.0），需要最新功能时可再手动切换。AUR 随上游更新，个别包构建失败时看输出后单独重试或跳过。
- 脚本在 AUR 阶段默认导出 `MAKEFLAGS="-j$(nproc)"`，避免本地 make/cmake/ninja 构建退化为单线程；手动运行 `paru` 时也可以先 `export MAKEFLAGS="-j$(nproc)"`。
- **`chisel` 不通过 AUR 安装**：AUR 的 `chisel-bin` 声明 `conflicts/provides=chisel`，而系统里已安装的 `foundryup-git` 提供了同名虚拟包 `chisel`，导致 pacman 直接拒绝安装（`foundryup-git` 实际只装了 `foundryup`，没有 `/usr/bin/chisel`）。改为手动下载官方预编译二进制到 `~/.local/bin`：
  ```bash
  mkdir -p ~/.local/bin
  curl -fsSL https://github.com/jpillora/chisel/releases/download/v1.13.0/chisel_1.13.0_linux_amd64.gz \
    | gzip -dc > ~/.local/bin/chisel
  chmod +x ~/.local/bin/chisel
  echo "902a38e824bfb4d4e428faa45607a9b71fc74ff28bf1392cf8121650061c6971  $HOME/.local/bin/chisel" | sha256sum -c -
  ```
- `dc3dd` 7.3.1（AUR）的旧源码在 GCC 16 默认 C23 标准下编译失败（`argmatch.c: too many arguments to function 'usage'; expected 0, have 1`，旧 gnulib 的 `void usage ()` 与 `usage(1)` 冲突）；AUR 暂未修复，默认改用功能相近且可正常编译的 `dcfldd`（也是 DoD 取证用 dd 替代，带哈希/校验）。如果确实需要 dc3dd，可等待 AUR 更新，或用 `-std=gnu17` 重新构建。
- 剩余需要本地编译的 AUR 包中：`ligolo-ng` 的 PKGBUILD 会编译 proxy 和多个平台/架构的 agent（且在校验前 `go clean -modcache` 重新拉取模块），`gau` 也是 Go 编译；时间通常在几分钟级，若网络/编译慢可以从 GitHub Release 直接下载官方预编译二进制（`ligolo-ng_proxy_*` / `ligolo-ng_agent_*`、`gau_*_linux_amd64.tar.gz`），或设置 `GOPROXY` 加速模块下载。`whatweb`、`wfuzz`、`arjun`、`dirsearch`、`massdns`、`netdiscover`、`dcfldd` 都是小项目，编译很快；`assetfinder` 的 AUR 包本身已直接下载 GitHub Release 二进制，无需编译。
- `seclists`（大量字典，下载/解压体积很大）和 `burpsuite`（单个大 JAR）没有本地编译，耗时主要来自网络下载。
- `autopsy` 不再放进默认列表：它体积较大，且当前 AUR 的 `autopsy`/`sleuthkit-java` 依赖 `java-openjfx=17`，而 AUR 现有 `java-openjfx` 为 28.x、`java-openjfx-bin` 为 27.x，直接安装会卡在依赖解析；如确实需要，先手动处理 JavaFX 17 依赖再安装。
- **`httpx` 不加进 AUR 批量安装**：ProjectDiscovery 的 `httpx-bin` 与已安装的 Python `python-httpx` 都可能提供 `/usr/bin/httpx`，有文件冲突风险。需要时用 `go install github.com/projectdiscovery/httpx/cmd/httpx@latest`（装到 `~/go/bin/httpx`）。
- `apktool`、`capa` 这次没有在 AUR 按原名查到可靠包：前者需要另行安装，后者用 `uv tool install flare-capa`。`angr` 同理用 `uv tool install angr`。
- 字典：`seclists` 安装到 `/usr/share/seclists`。如需 `rockyou.txt`，自行获取后放到 `~/wordlists/rockyou.txt`。

## 3. 需要人工处理的事项

### 3.1 共享 swap 与休眠冲突（重要）

Arch 与其他系统共用 `/dev/nvme0n1p1`（ESP）和同一个 swap 分区（`UUID=4d146932-2693-481f-b6f2-b5b260a2d716`）。Arch 的 GRUB 命令行含 `resume=UUID=...`。

- 在任一侧休眠后启动另一系统，另一系统会使用/改写该 swap，导致休眠镜像损坏。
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
- BlackArch 源不建议全量启用，和官方包/Python 包易冲突；缺的工具优先用官方源 / AUR / `uv tool`。
- 无线监听/注入（monitor mode）依赖宿主机驱动：内置 MediaTek MT7922（`0b48:7922`，mt76）支持 monitor mode 但注入支持有限；需要这类测试时用**外置 USB 无线网卡 + KVM 中的隔离 VM（USB 直通）**，或直接在 Arch 宿主机上配合外置网卡使用 `aircrack-ng`/`hcxdumptool`/`kismet`。
- 需要 PCI/USB 直通时，在 Arch 内核参数加 `amd_iommu=on iommu=pt`（同样先改 chezmoi 管理的 `system/arch/etc/default/grub`，再 `grub-mkconfig`）。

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
```

## 5. 回滚

- 软件包：`sudo pacman -Rns <pkg...>`（只卸载本次新增的包；脚本不会删除已有包）。
- 服务/组：
  - `sudo systemctl disable --now apparmor.service auditd.service libvirtd.socket ufw.service`
  - `sudo gpasswd -d virtualguard libvirt`（`kvm`、`docker` 同理）
- sysctl：删除 `/etc/sysctl.d/99-hardening.conf`（如脚本覆盖过旧文件，同目录有 `.bak.<时间>` 备份），`sudo sysctl --system`。
- 防火墙：`sudo ufw disable`（不会删除既有规则）。
- AUR：`paru -Rns <pkg...>`。

## 6. 与仓库/备份流程的关系

- 本次新增的是仓库根目录的脚本与文档，不是 chezmoi 管理的家目录文件；按 `docs/workflows_zh-CN.md` 的分支/提交流程同步即可。
- 脚本在 Arch 上产生的 `/etc` 改动（例如 `/etc/sysctl.d/99-hardening.conf`、`ufw.conf` 等）可以在 Arch 上以 sudo 运行 `dotfiles backup` 纳入 `system/arch/etc`；其中 `/etc/sysctl.d` 已在 `etc.extra` 列表里。
- 需要长期保留的 `/etc/default/grub`、`mkinitcpio.conf`、`pacman.d/mirrorlist` 改动，请按 `docs/arch.md` 的约定在 Arch 上通过 `dotfiles backup` 回写仓库。
