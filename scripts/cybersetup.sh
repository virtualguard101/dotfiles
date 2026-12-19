#!/usr/bin/env bash
# Provision the Arch security workstation (see docs/cyber.md).
#
# Root stages (run on the booted Arch system with sudo, or inside arch-chroot):
#   base, harden, virt, tools
# User stages (run on the booted Arch system as the desktop user, no sudo):
#   aur
#
# Always preview first: --dry-run

set -euo pipefail

DRY_RUN=0
SYNC=1
ONLY=""
SKIP=""
TARGET_USER=""

SYSTEM_STAGES="base harden virt tools"
USER_STAGES="aur"
DEFAULT_SYSTEM_STAGES="base harden virt tools"
DEFAULT_USER_STAGES="aur"

info() { printf '[info] %s\n' "$*"; }
ok() { printf '[ ok ] %s\n' "$*"; }
warn() { printf '[warn] %s\n' "$*" >&2; }
die() { printf '[error] %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: arch-security-setup.sh [options]

Options:
  -n, --dry-run       只打印将要执行的命令，不做修改
      --only STAGES   只运行指定阶段（逗号分隔）
      --skip STAGES   跳过指定阶段（逗号分隔）
      --user NAME     指定要加入 libvirt/kvm/docker 组的用户名
                       （默认 SUDO_USER，否则取 uid 1000 的用户）
      --no-sync       跳过 `pacman -Syu`
  -h, --help          显示帮助
      --list          列出阶段并按当前 euid 显示默认阶段

阶段:
  root  (需要 root/arch-chroot): base harden virt tools
  user  (Arch 已启动, 普通用户):  aur
EOF
}

parse_list() { printf '%s' "$1" | tr ',' ' '; }

list_stages() {
    if [[ $EUID -eq 0 ]]; then
        echo "root 阶段（默认）: $DEFAULT_SYSTEM_STAGES"
        echo "user 阶段（需普通用户运行）: $USER_STAGES"
    else
        echo "user 阶段（默认）: $DEFAULT_USER_STAGES"
        echo "root 阶段（需 sudo/arch-chroot）: $SYSTEM_STAGES"
    fi
}

while (($#)); do
    case "$1" in
    -n | --dry-run)
        DRY_RUN=1
        shift
        ;;
    --only)
        (($# >= 2)) || die "--only 需要一个参数"
        ONLY="$2"
        shift 2
        ;;
    --only=*)
        ONLY="${1#*=}"
        shift
        ;;
    --skip)
        (($# >= 2)) || die "--skip 需要一个参数"
        SKIP="$2"
        shift 2
        ;;
    --skip=*)
        SKIP="${1#*=}"
        shift
        ;;
    --user)
        (($# >= 2)) || die "--user 需要一个参数"
        TARGET_USER="$2"
        shift 2
        ;;
    --user=*)
        TARGET_USER="${1#*=}"
        shift
        ;;
    --no-sync)
        SYNC=0
        shift
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    --list)
        list_stages
        exit 0
        ;;
    *)
        die "未知参数: $1（--help 查看用法）"
        ;;
    esac
done

# ---------------------------------------------------------------------------
# 环境检查
# ---------------------------------------------------------------------------

if [[ ! -r /etc/os-release ]] || ! grep -q '^ID=arch$' /etc/os-release; then
    die "当前不是 Arch 环境。请在已启动的 Arch 上运行，或挂载 Arch 后用 arch-chroot 进入（见 docs/cyber.md）"
fi

if [[ $EUID -eq 0 ]]; then
    ROLE="root"
    VALID_STAGES="$SYSTEM_STAGES"
    OTHER_STAGES="$USER_STAGES"
    DEFAULT_STAGES="$DEFAULT_SYSTEM_STAGES"
else
    ROLE="user"
    VALID_STAGES="$USER_STAGES"
    OTHER_STAGES="$SYSTEM_STAGES"
    DEFAULT_STAGES="$DEFAULT_USER_STAGES"
fi

if [[ -z $ONLY ]]; then
    STAGES="$DEFAULT_STAGES"
else
    STAGES="$(parse_list "$ONLY")"
fi

for s in $STAGES; do
    if ! printf ' %s ' "$VALID_STAGES" | grep -q " $s "; then
        if printf ' %s ' "$OTHER_STAGES" | grep -q " $s "; then
            if [[ $ROLE == root ]]; then
                die "阶段 '$s' 需要以普通用户（非 root）在已启动的 Arch 上运行，不要加 sudo"
            else
                die "阶段 '$s' 需要 root 权限（sudo 或 arch-chroot）"
            fi
        fi
        die "未知阶段: $s"
    fi
done

if [[ -n $SKIP ]]; then
    FILTERED=""
    for s in $STAGES; do
        if ! printf ' %s ' "$(parse_list "$SKIP")" | grep -q " $s "; then
            FILTERED+=" $s"
        fi
    done
    STAGES="$FILTERED"
fi

info "角色: $ROLE; dry-run: $DRY_RUN; 阶段:$STAGES"

has_systemd() { [[ -d /run/systemd/system ]]; }

run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '  [dry-run]'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

section() { printf '\n== %s ==\n' "$*"; }

# 已安装的包会被跳过；退出码非 0 表示安装失败
pacman_install() {
    local p missing=()
    for p in "$@"; do
        pacman -Q "$p" >/dev/null 2>&1 || missing+=("$p")
    done
    if ((${#missing[@]} == 0)); then
        info "已安装: $*"
        return 0
    fi
    info "安装: ${missing[*]}"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '  [dry-run] pacman -S --needed --noconfirm'
        printf ' %q' "${missing[@]}"
        printf '\n'
        return 0
    fi
    pacman -S --needed --noconfirm "${missing[@]}"
}

enable_unit() {
    local unit="$1"
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '  [dry-run] systemctl enable %s\n' "$unit"
        return 0
    fi
    if systemctl enable "$unit" >/dev/null 2>&1; then
        ok "已 enable $unit"
    else
        warn "systemctl enable $unit 失败"
    fi
}

resolve_target_user() {
    if [[ -z $TARGET_USER ]]; then
        if [[ -n ${SUDO_USER:-} && ${SUDO_USER} != root ]]; then
            TARGET_USER="$SUDO_USER"
        else
            TARGET_USER="$(getent passwd 1000 | cut -d: -f1 || true)"
        fi
    fi
    if [[ -n $TARGET_USER ]] && ! id "$TARGET_USER" >/dev/null 2>&1; then
        warn "用户 '$TARGET_USER' 不存在，跳过用户组配置"
        TARGET_USER=""
    fi
}

ensure_group() {
    local group="$1"
    if getent group "$group" >/dev/null 2>&1; then
        return 0
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '  [dry-run] groupadd -r %s\n' "$group"
        return 0
    fi
    groupadd -r "$group" || warn "创建组 $group 失败"
}

add_user_to_group() {
    local user="$1" group="$2"
    [[ -z $user ]] && return 0
    ensure_group "$group"
    if id -nG "$user" 2>/dev/null | tr ' ' '\n' | grep -Fxq "$group"; then
        info "$user 已在 $group 组"
        return 0
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '  [dry-run] usermod -aG %s %s\n' "$group" "$user"
        return 0
    fi
    if usermod -aG "$group" "$user"; then
        ok "已将 $user 加入 $group 组（重新登录/重启后生效）"
    else
        warn "将 $user 加入 $group 组失败"
    fi
}

# ---------------------------------------------------------------------------
# root 阶段
# ---------------------------------------------------------------------------

stage_base() {
    section "base: 系统更新与基础维护"

    if [[ $SYNC -eq 1 ]]; then
        info "更新系统: pacman -Syu"
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "  [dry-run] pacman -Syu --noconfirm"
        else
            pacman -Syu --noconfirm || die "pacman -Syu 失败；请检查网络、镜像源或 keyring"
        fi
    else
        info "按 --no-sync 跳过 pacman -Syu"
    fi

    pacman_install reflector pacman-contrib
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "  [dry-run] pacman -S --needed --noconfirm base-devel"
    else
        pacman -S --needed --noconfirm base-devel >/dev/null || warn "base-devel 安装失败"
    fi

    enable_unit fstrim.timer
    enable_unit paccache.timer

    if pacman -Q archlinuxcn-keyring >/dev/null 2>&1; then
        ok "archlinuxcn-keyring 已安装"
    else
        warn "archlinuxcn-keyring 未安装；archlinuxcn 源可能报签名错误，可执行: sudo pacman -S archlinuxcn-keyring"
    fi

    info "镜像源不会自动改写；需要时手动运行 reflector（见文档）"
}

write_hardening_sysctl() {
    local file="/etc/sysctl.d/99-hardening.conf"
    local content
    content='# Managed by scripts/arch-security-setup.sh (Arch security workstation)
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
fs.suid_dumpable = 0
fs.protected_hardlinks = 1
fs.protected_symlinks = 1'

    if [[ -f $file ]] && [[ "$(cat "$file")" == "$content" ]]; then
        ok "$file 已是最新"
        return 0
    fi

    if [[ $DRY_RUN -eq 1 ]]; then
        if [[ -f $file ]]; then
            info "将更新 $file（当前内容不同）:"
            diff -u "$file" <(printf '%s\n' "$content") || true
        else
            info "将创建 $file:"
            printf '%s\n' "$content"
        fi
        return 0
    fi

    if [[ -f $file ]]; then
        cp -a "$file" "${file}.bak.$(date +%Y%m%d-%H%M%S)"
    fi
    mkdir -p /etc/sysctl.d
    printf '%s\n' "$content" >"$file"
    chmod 0644 "$file"
    ok "已写入 $file"
}

stage_harden() {
    section "harden: 防火墙 / AppArmor / auditd / sysctl"

    pacman_install ufw apparmor audit || warn "部分加固软件包安装失败"

    # ufw: 默认拒绝入站，允许出站。已存在规则（例如 syncthing）不会被动。
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "  [dry-run] ufw default deny incoming"
        echo "  [dry-run] ufw default allow outgoing"
    else
        if command -v ufw >/dev/null 2>&1; then
            ufw default deny incoming >/dev/null 2>&1 || warn "ufw default deny incoming 失败"
            ufw default allow outgoing >/dev/null 2>&1 || warn "ufw default allow outgoing 失败"
            ok "ufw 默认策略: 入站 deny / 出站 allow"
        fi
    fi
    enable_unit ufw.service
    if has_systemd; then
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "  [dry-run] ufw --force enable"
        else
            ufw --force enable >/dev/null 2>&1 || warn "ufw --force enable 失败；启动 Arch 后执行 sudo ufw enable"
        fi
    else
        info "chroot 模式: 跳过立即启用 ufw（/etc/ufw/ufw.conf 已由 ufw 设为 ENABLED=yes）"
    fi

    write_hardening_sysctl

    if has_systemd; then
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "  [dry-run] sysctl --system"
        else
            sysctl --system >/dev/null 2>&1 || warn "sysctl --system 失败"
        fi
    else
        info "chroot 模式: 跳过 sysctl --system，配置将在下次启动 Arch 时生效"
    fi

    enable_unit apparmor.service
    enable_unit auditd.service

    if has_systemd && [[ $DRY_RUN -eq 0 ]]; then
        if [[ -r /sys/kernel/security/lsm ]] && grep -qw apparmor /sys/kernel/security/lsm; then
            ok "内核 LSM 已启用 apparmor"
        elif command -v aa-enabled >/dev/null 2>&1 && aa-enabled >/dev/null 2>&1; then
            ok "AppArmor 已启用"
        else
            warn "内核启动参数未启用 AppArmor。请检查 /etc/default/grub 的 GRUB_CMDLINE_LINUX_DEFAULT，必要时追加 lsm=landlock,lockdown,yama,integrity,apparmor,bpf，然后重新生成 grub.cfg（见文档）"
        fi
    fi
}

stage_virt() {
    section "virt: KVM/QEMU + libvirt + 用户组"

    pacman_install qemu-desktop libvirt virt-manager edk2-ovmf swtpm libvirt-dbus dnsmasq ||
        warn "部分虚拟化软件包安装失败"

    enable_unit libvirtd.socket
    if has_systemd; then
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "  [dry-run] systemctl start libvirtd.socket"
        else
            systemctl start libvirtd.socket >/dev/null 2>&1 || warn "启动 libvirtd.socket 失败"
        fi
    fi

    resolve_target_user
    if [[ -n $TARGET_USER ]]; then
        info "将把用户 $TARGET_USER 加入 libvirt / kvm / docker 组"
        add_user_to_group "$TARGET_USER" libvirt
        add_user_to_group "$TARGET_USER" kvm
        add_user_to_group "$TARGET_USER" docker
    fi
}

stage_tools() {
    section "tools: 官方仓库安全工具"

    local failed=0

    local tools_net=(
        wireshark-qt wireshark-cli termshark tcpdump ngrep nmap masscan zmap rustscan
        arp-scan bind whois mtr iftop nethogs bandwhich hping tcpreplay macchanger
        socat dog
    )
    pacman_install "${tools_net[@]}" || failed=1

    local tools_mitm=(bettercap ettercap dsniff mitmproxy)
    pacman_install "${tools_mitm[@]}" || failed=1

    local tools_tunnel=(
        openvpn wireguard-tools tor torsocks torbrowser-launcher
        sshuttle iodine openconnect cloudflared tailscale zerotier-one
    )
    pacman_install "${tools_tunnel[@]}" || failed=1

    local tools_web=(
        sqlmap nikto gobuster wpscan zaproxy sslscan testssl.sh
        exploitdb metasploit
    )
    pacman_install "${tools_web[@]}" || failed=1

    local tools_pass=(hashcat john hydra medusa ncrack)
    pacman_install "${tools_pass[@]}" || failed=1

    local tools_re=(
        gdb radare2 rizin iaito ghidra jadx android-tools patchelf checksec
        ropgadget ropper one_gadget pwndbg python-pwntools strace ltrace
        binwalk yara python-yara capstone unicorn keystone python-pefile upx
        impacket python-scapy scapy
    )
    pacman_install "${tools_re[@]}" || failed=1

    local tools_forensic=(
        volatility3 sleuthkit libewf testdisk foremost ssdeep
        perl-image-exiftool clamav rkhunter lynis
    )
    pacman_install "${tools_forensic[@]}" || failed=1

    local tools_virt=(
        qemu-desktop libvirt virt-manager edk2-ovmf swtpm libvirt-dbus dnsmasq
        distrobox docker docker-buildx docker-compose bubblewrap kubectl k9s
    )
    pacman_install "${tools_virt[@]}" || failed=1

    local tools_gpu=(opencl-mesa clinfo)
    pacman_install "${tools_gpu[@]}" || failed=1

    if ((failed)); then
        warn "有软件包组安装失败，请查看上方 pacman 输出后手动重试"
        return 1
    fi
    ok "官方仓库工具安装完成"
}

# ---------------------------------------------------------------------------
# user 阶段（必须是普通用户、已启动的 Arch）
# ---------------------------------------------------------------------------

stage_aur() {
    section "aur: 通过 paru/yay 安装 AUR 安全工具"

    if [[ $EUID -eq 0 ]]; then
        die "AUR 阶段必须以普通用户运行（不要加 sudo）"
    fi

    local helper
    if command -v paru >/dev/null 2>&1; then
        helper="paru"
    elif command -v yay >/dev/null 2>&1; then
        helper="yay"
    else
        die "未找到 paru 或 yay；请先安装 AUR helper"
    fi
    info "使用 AUR helper: $helper"

    # 让本地 make/cmake/ninja 构建并行使用全部核心（不少 PKGBUILD 默认 -j1）。
    export MAKEFLAGS="${MAKEFLAGS:--j$(nproc)}"

    # 注：
    # - autopsy 依赖 java-openjfx=17（当前 AUR 只有 28.x/27.x）且体积很大，未列入默认安装；
    # - chisel-bin 声明 conflicts/provides=chisel，与已安装的 foundryup-git（提供虚拟包 chisel）
    #   冲突，改用手动下载 GitHub 预编译二进制（见 docs/cyber.md）；
    # - dc3dd 7.3.1 的旧源码在 GCC 16（C23）下编译失败，改用功能相近且可编译的 dcfldd。
    local aur_pkgs=(
        ffuf-bin nuclei-bin subfinder-bin feroxbuster-bin whatweb dalfox-bin seclists
        ligolo-ng burpsuite netdiscover dcfldd
        wfuzz arjun dirsearch waybackurls-bin assetfinder katana-bin gau
        naabu-bin dnsx-bin tlsx-bin massdns amass-bin
    )

    local failed=()
    local p args
    local -a helper_args=(-S --needed --noconfirm)
    if [[ $helper == paru ]]; then
        helper_args+=(--skipreview)
    fi

    for p in "${aur_pkgs[@]}"; do
        if pacman -Q "$p" >/dev/null 2>&1; then
            info "已安装 $p"
            continue
        fi
        if [[ $DRY_RUN -eq 1 ]]; then
            printf '  [dry-run] %s' "$helper"
            printf ' %q' "${helper_args[@]}" "$p"
            printf '\n'
            continue
        fi
        info "安装 $p"
        if "$helper" "${helper_args[@]}" "$p"; then
            ok "$p 安装完成"
        else
            warn "$p 安装失败（可稍后单独重试: $helper -S --needed $p）"
            failed+=("$p")
        fi
    done

    # AUR 的 frida 包会从源码编译 frida-v8（整个 V8 引擎），耗时很长；改用 PyPI 预编译 wheel。
    info "安装 frida-tools（PyPI 预编译 wheel，避免 AUR frida 本地编译 V8）"
    if command -v uv >/dev/null 2>&1; then
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "  [dry-run] uv tool install --upgrade frida-tools"
        elif uv tool install --upgrade frida-tools; then
            ok "frida-tools 安装完成"
        else
            warn "frida-tools 安装失败（可稍后重试: uv tool install --upgrade frida-tools）"
            failed+=("frida-tools")
        fi
    elif command -v pipx >/dev/null 2>&1; then
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "  [dry-run] pipx install frida-tools"
        elif pipx install frida-tools 2>/dev/null || pipx upgrade frida-tools; then
            ok "frida-tools 安装完成"
        else
            warn "frida-tools 安装失败（可稍后重试: pipx install frida-tools）"
            failed+=("frida-tools")
        fi
    else
        warn "未找到 uv 或 pipx，跳过 frida-tools；可手动安装（见 docs/cyber.md）"
    fi

    if ((${#failed[@]})); then
        warn "以下软件包未安装成功: ${failed[*]}"
        return 1
    fi
    ok "AUR 工具安装完成"
}

# ---------------------------------------------------------------------------
# 执行
# ---------------------------------------------------------------------------

STATUS=0
for stage in $STAGES; do
    case "$stage" in
    base) stage_base || STATUS=1 ;;
    harden) stage_harden || STATUS=1 ;;
    virt) stage_virt || STATUS=1 ;;
    tools) stage_tools || STATUS=1 ;;
    aur) stage_aur || STATUS=1 ;;
    esac
done

if [[ $STATUS -eq 0 ]]; then
    printf '\n完成。\n'
else
    printf '\n部分阶段有失败项，请查看上方 [warn] 信息。\n' >&2
fi
exit $STATUS
