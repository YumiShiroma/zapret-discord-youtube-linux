#!/usr/bin/env bash
# =============================================================================
# zapret-discord-youtube — общие функции Linux-порта
# =============================================================================

[[ -n "${_ZAPRET_LINUX_COMMON_LOADED:-}" ]] && return 0
_ZAPRET_LINUX_COMMON_LOADED=1

# В bash 5.2+ '&' в строке замены ${var//pat/repl} трактуется специально.
shopt -u patsub_replacement 2>/dev/null || true

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN_DIR="$ROOT_DIR/bin"
LISTS_DIR="$ROOT_DIR/lists"
LUA_DIR="$ROOT_DIR/lua"
UTILS_DIR="$ROOT_DIR/utils"
SERVICE_DATA_DIR="$ROOT_DIR/.service"
CONF_FILE="$ROOT_DIR/conf.env"
CUSTOM_STRATEGIES_DIR="$ROOT_DIR/custom-strategies"
NFQWS_BIN="$BIN_DIR/nfqws2"

SERVICE_NAME="zapret-discord-youtube"
OLD_ADAPTER_SERVICE="zapret_discord_youtube.service"
NFT_TABLE="zapret_discord_youtube"
NFT_CHAIN_POST="post"
NFT_CHAIN_PRE="pre"
IPT_CHAIN_POST="ZAPRET_POST"
IPT_CHAIN_PRE="ZAPRET_PRE"
QUEUE_NUM="${QUEUE_NUM:-220}"
FWMARK="${FWMARK:-0x40000000}"
PIDFILE="/run/zapret-discord-youtube.pid"
SYSTEMD_UNIT_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

INVOKER_UID="${SUDO_UID:-$(id -u)}"
RUNTIME_DIR="/tmp/zapret-discord-youtube-${INVOKER_UID}"

ZAPRET_DEFAULT_VERSION="v1.0.9"
ZAPRET_REPO="bol-van/zapret2"
FLOWSEAL_REPO="Flowseal/zapret-discord-youtube"
FLOWSEAL_VERSION_URL="https://raw.githubusercontent.com/${FLOWSEAL_REPO}/main/.service/version.txt"
FLOWSEAL_IPSET_URL="https://raw.githubusercontent.com/${FLOWSEAL_REPO}/main/.service/ipset-service.txt"
FLOWSEAL_HOSTS_URL="https://raw.githubusercontent.com/${FLOWSEAL_REPO}/main/.service/hosts"

# Префиксы путей для парсера .bat. При обычной валидации указывают на репозиторий;
# перед реальным запуском подменяются на runtime-каталог в /tmp (см. prepare_runtime).
PF_BIN_PREFIX="${BIN_DIR}/"
PF_LISTS_PREFIX="${LISTS_DIR}/"
PF_LUA_PREFIX="${LUA_DIR}/"

if [[ -t 1 ]]; then
    RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; BLUE=$'\e[34m'; NC=$'\e[0m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; NC=""
fi

log()  { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
info() { printf '%s\n' "$*"; }
ok()   { printf '%s[OK]%s %s\n' "$GREEN" "$NC" "$*"; }
warn() { printf '%s[!]%s %s\n' "$YELLOW" "$NC" "$*"; }
err()  { printf '%s[x]%s %s\n' "$RED" "$NC" "$*" >&2; }
die()  { err "$*"; exit 1; }

pause_enter() {
    [[ -t 0 ]] || return 0
    read -r -p "Нажмите Enter для продолжения..." _ || true
}

have_cmd() { command -v "$1" >/dev/null 2>&1; }

is_root() { [[ "${EUID:-$(id -u)}" -eq 0 ]]; }

as_root() {
    if is_root; then
        "$@"
    else
        have_cmd sudo || die "Нужны права root, а sudo не найден"
        sudo "$@"
    fi
}

# При запуске через sudo файлы в репозитории не должны становиться root-овыми.
fix_owner() {
    if is_root && [[ -n "${SUDO_UID:-}" && -n "${SUDO_GID:-}" ]]; then
        chown "$SUDO_UID:$SUDO_GID" "$@" 2>/dev/null || true
    fi
}

local_version() {
    local v=""
    [[ -f "$SERVICE_DATA_DIR/version.txt" ]] && v="$(tr -d '[:space:]' < "$SERVICE_DATA_DIR/version.txt")"
    printf '%s-linux' "${v:-unknown}"
}

check_linux_platform() {
    [[ "$(uname -s)" == "Linux" ]] || die "Поддерживается только Linux (сейчас: $(uname -s))"
}

check_base_dependencies() {
    local missing=()
    local dep
    for dep in grep sed awk tr sort find curl; do
        have_cmd "$dep" || missing+=("$dep")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        die "Не установлены обязательные утилиты: ${missing[*]}"
    fi

    if ! have_cmd nft && ! have_cmd iptables; then
        die "Не установлены nftables или iptables. Установите один из них."
    fi
}

# -----------------------------------------------------------------------------
# Конфигурация (conf.env)
# -----------------------------------------------------------------------------

load_config() {
    local file="${1:-$CONF_FILE}"
    interface="any"
    firewall_backend="auto"
    strategy=""

    [[ -f "$file" ]] || { FIREWALL_BACKEND="auto"; return 1; }

    local line key value
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"
            value="${BASH_REMATCH[2]}"
            if [[ ${#value} -ge 2 && "${value:0:1}" == '"' && "${value: -1}" == '"' ]]; then
                value="${value:1:${#value}-2}"
            elif [[ ${#value} -ge 2 && "${value:0:1}" == "'" && "${value: -1}" == "'" ]]; then
                value="${value:1:${#value}-2}"
            fi
            case "$key" in
                interface|firewall_backend|strategy)
                    printf -v "$key" '%s' "$value"
                    ;;
            esac
        fi
    done < "$file"

    FIREWALL_BACKEND="${firewall_backend:-auto}"
    return 0
}

save_config() {
    local file="${1:-$CONF_FILE}"
    local tmp
    tmp="$(mktemp "$ROOT_DIR/.conf.env.XXXXXX")" || die "Не удалось создать временный файл конфигурации"
    {
        printf 'interface=%s\n' "${interface:-any}"
        printf 'firewall_backend=%s\n' "${firewall_backend:-auto}"
        printf 'strategy=%s\n' "${strategy:-}"
    } > "$tmp"
    mv "$tmp" "$file"
    fix_owner "$file"
}

# -----------------------------------------------------------------------------
# Проверка конфликтов с другими установками
# -----------------------------------------------------------------------------

check_old_adapter_service() {
    if have_cmd systemctl && systemctl is-active --quiet "$OLD_ADAPTER_SERVICE" 2>/dev/null; then
        err "Обнаружена активная служба старого адаптера: ${OLD_ADAPTER_SERVICE}"
        err "Остановите/удалите её перед запуском Linux-порта:"
        err "  cd ~/Apps/zapret-discord-youtube-linux && ./service.sh service remove"
        return 1
    fi
    return 0
}

check_other_nfqws2() {
    local pid=""
    [[ -f "$PIDFILE" ]] && pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null && command -v pgrep >/dev/null 2>&1; then
        if pgrep -x nfqws2 >/dev/null 2>&1; then
            return 0
        fi
    fi
    if pgrep -x nfqws2 >/dev/null 2>&1; then
        warn "Обнаружен уже запущенный процесс nfqws2 (возможно, от другой установки)"
        return 1
    fi
    return 0
}
