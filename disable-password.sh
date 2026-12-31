#!/bin/bash

set -euo pipefail

# 1. 必须以 root 权限运行
if [ "$(id -u)" -ne 0 ]; then
    echo "Error: 请使用 root 或 sudo 运行此脚本，例如：" >&2
    echo "  curl -fsSL https://raw.githubusercontent.com/maker857/ezssh/main/disable-password.sh | sudo bash" >&2
    exit 1
fi

# 2. 查找 sshd 可执行文件（部分系统 su 后的 PATH 不含 /usr/sbin）
SSHD_BIN="$(command -v sshd 2>/dev/null || true)"
if [ -z "$SSHD_BIN" ] && [ -x /usr/sbin/sshd ]; then
    SSHD_BIN="/usr/sbin/sshd"
elif [ -z "$SSHD_BIN" ] && [ -x /sbin/sshd ]; then
    SSHD_BIN="/sbin/sshd"
fi
if [ -z "$SSHD_BIN" ]; then
    echo "Error: 未找到 sshd，请确认已安装 OpenSSH Server。" >&2
    exit 1
fi

# 3. 安全前置检查：确保至少存在一条有效的 SSH 公钥，防止关闭密码后被锁在服务器外
KEY_REGEX='(^|[[:space:]])(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]+'
FOUND_KEYS=()

check_auth_keys() {
    local user_name="$1"
    local home_dir="$2"
    local auth_file="${home_dir}/.ssh/authorized_keys"
    if [ -f "$auth_file" ] && grep -vE '^[[:space:]]*(#|$)' "$auth_file" 2>/dev/null | grep -Eq "$KEY_REGEX"; then
        FOUND_KEYS+=("${user_name} (${auth_file})")
    fi
}

check_auth_keys "root" "/root"
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    SUDO_HOME="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || true)"
    if [ -n "$SUDO_HOME" ]; then
        check_auth_keys "$SUDO_USER" "$SUDO_HOME"
    fi
fi

if [ "${#FOUND_KEYS[@]}" -eq 0 ]; then
    echo "Error: 未在 authorized_keys 中检测到有效的 SSH 公钥，已中止操作以防锁死服务器！" >&2
    echo "请先运行公钥部署脚本并验证密钥登录成功后，再执行此脚本。" >&2
    exit 1
fi

echo "已检测到可用公钥：${FOUND_KEYS[*]}"

SSHD_CONFIG="/etc/ssh/sshd_config"
SSHD_CONFIG_D="/etc/ssh/sshd_config.d"
DROPIN_FILE="${SSHD_CONFIG_D}/000-disable-password.conf"
TEST_USER="${SUDO_USER:-root}"

if [ ! -f "$SSHD_CONFIG" ]; then
    echo "Error: 未找到 ${SSHD_CONFIG}。" >&2
    exit 1
fi

# 4. 修改前先确认原配置语法正常
if ! "$SSHD_BIN" -t >/dev/null 2>&1; then
    echo "Error: 当前 sshd 配置存在语法错误，请先手动修复（可运行 $SSHD_BIN -t 查看）。" >&2
    exit 1
fi

get_effective_config() {
    "$SSHD_BIN" -T -C "user=${TEST_USER},host=localhost,addr=127.0.0.1" 2>/dev/null \
        || "$SSHD_BIN" -T 2>/dev/null \
        || true
}

EFFECTIVE_BEFORE="$(get_effective_config)"

# 兼容不同 OpenSSH 版本（8.7+ 使用 KbdInteractiveAuthentication，旧版使用 ChallengeResponseAuthentication）
if printf '%s\n' "$EFFECTIVE_BEFORE" | grep -qi '^kbdinteractiveauthentication '; then
    KBD_LINE="KbdInteractiveAuthentication no"
else
    KBD_LINE="ChallengeResponseAuthentication no"
fi

# 仅在当前 PermitRootLogin 为 yes 时收紧为 prohibit-password；若原本为 no 则保持不变
ROOT_LOGIN_LINE=""
if printf '%s\n' "$EFFECTIVE_BEFORE" | grep -qi '^permitrootlogin yes$'; then
    ROOT_LOGIN_LINE="PermitRootLogin prohibit-password"
fi

# 5. 备份原配置，便于异常时自动回滚
BACKUP_DIR="/etc/ssh/.ezssh-backup-$(date +%Y%m%d%H%M%S)"
mkdir -p "$BACKUP_DIR"
cp -a "$SSHD_CONFIG" "${BACKUP_DIR}/sshd_config"
if [ -d "$SSHD_CONFIG_D" ]; then
    cp -a "$SSHD_CONFIG_D" "${BACKUP_DIR}/sshd_config.d"
fi

rollback() {
    echo "正在回滚 SSH 配置..." >&2
    cp -a "${BACKUP_DIR}/sshd_config" "$SSHD_CONFIG"
    if [ -d "${BACKUP_DIR}/sshd_config.d" ]; then
        rm -rf "$SSHD_CONFIG_D"
        cp -a "${BACKUP_DIR}/sshd_config.d" "$SSHD_CONFIG_D"
    else
        rm -f "$DROPIN_FILE"
    fi
    echo "已恢复原配置（备份位于 ${BACKUP_DIR}）。" >&2
}

BLOCK_BEGIN="# BEGIN ezssh-disable-password"
BLOCK_END="# END ezssh-disable-password"

build_config_block() {
    printf '%s\n' "$BLOCK_BEGIN"
    printf '%s\n' "PubkeyAuthentication yes"
    printf '%s\n' "PasswordAuthentication no"
    printf '%s\n' "PermitEmptyPasswords no"
    printf '%s\n' "$KBD_LINE"
    if [ -n "$ROOT_LOGIN_LINE" ]; then
        printf '%s\n' "$ROOT_LOGIN_LINE"
    fi
    printf '%s\n' "$BLOCK_END"
}

apply_to_main_config() {
    local tmp_file
    tmp_file="$(mktemp)"
    build_config_block > "$tmp_file"
    printf '\n' >> "$tmp_file"
    awk -v b="$BLOCK_BEGIN" -v e="$BLOCK_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; blank = 1; next }
        blank && $0 == "" { blank = 0; next }
        !skip { blank = 0; print }
    ' "$SSHD_CONFIG" >> "$tmp_file"
    chmod --reference="$SSHD_CONFIG" "$tmp_file" 2>/dev/null || chmod 644 "$tmp_file"
    mv "$tmp_file" "$SSHD_CONFIG"
}

# 6. 优先写入 sshd_config.d/000-disable-password.conf（遵循 OpenSSH 首条生效规则，覆盖 cloud-init 等配置）
USE_DROPIN=0
if [ -d "$SSHD_CONFIG_D" ] && grep -Eq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$SSHD_CONFIG"; then
    USE_DROPIN=1
    build_config_block > "$DROPIN_FILE"
    chmod 644 "$DROPIN_FILE"
fi

if [ "$USE_DROPIN" -eq 0 ]; then
    apply_to_main_config
else
    if "$SSHD_BIN" -t >/dev/null 2>&1; then
        EFFECTIVE_CHECK="$(get_effective_config)"
        if ! printf '%s\n' "$EFFECTIVE_CHECK" | grep -qi '^passwordauthentication no$' \
           || ! printf '%s\n' "$EFFECTIVE_CHECK" | grep -qi '^pubkeyauthentication yes$'; then
            rm -f "$DROPIN_FILE"
            apply_to_main_config
        fi
    fi
fi

# 7. 最终校验配置语法与生效结果，失败自动回滚
if ! "$SSHD_BIN" -t; then
    echo "Error: 新 SSH 配置语法校验失败！" >&2
    rollback
    exit 1
fi

EFFECTIVE_AFTER="$(get_effective_config)"
if [ -n "$EFFECTIVE_AFTER" ]; then
    if ! printf '%s\n' "$EFFECTIVE_AFTER" | grep -qi '^passwordauthentication no$' \
       || ! printf '%s\n' "$EFFECTIVE_AFTER" | grep -qi '^pubkeyauthentication yes$'; then
        echo "Error: 生效配置校验未通过，密码登录未能关闭（可能存在 Match 块覆盖）。" >&2
        rollback
        exit 1
    fi
fi

# 8. 重载 SSH 服务（不影响当前已建立的会话）
RELOADED=0
if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet sshd 2>/dev/null; then
        if systemctl reload sshd 2>/dev/null; then RELOADED=1; fi
    elif systemctl is-active --quiet ssh 2>/dev/null; then
        if systemctl reload ssh 2>/dev/null; then RELOADED=1; fi
    elif systemctl is-active --quiet ssh.socket 2>/dev/null || systemctl is-active --quiet sshd.socket 2>/dev/null; then
        RELOADED=1
    else
        if systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null; then RELOADED=1; fi
    fi
elif command -v service >/dev/null 2>&1; then
    if service sshd reload 2>/dev/null || service ssh reload 2>/dev/null; then RELOADED=1; fi
elif command -v rc-service >/dev/null 2>&1; then
    if rc-service sshd reload 2>/dev/null; then RELOADED=1; fi
fi

if [ "$RELOADED" -eq 0 ]; then
    echo "Warning: 配置已写入并校验通过，但未能自动重载 SSH 服务，请手动重载（如 systemctl reload sshd 或 systemctl reload ssh）。" >&2
else
    echo "SSH 密码登录已关闭，公钥登录已保持启用。"
fi

echo "原配置已备份至：${BACKUP_DIR}"
echo "重要提示：请保持当前 SSH 会话不要关闭，另开一个新终端测试密钥登录成功后再退出！"
