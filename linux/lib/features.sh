#!/usr/bin/env bash
# =============================================================================
# game_filter.enabled / youtube_ws.enabled, режимы IPSet,
# пользовательские списки, hosts, фейки, обновления, диагностика, тесты
# =============================================================================

[[ -n "${_ZAPRET_LINUX_FEATURES_LOADED:-}" ]] && return 0
_ZAPRET_LINUX_FEATURES_LOADED=1

# -----------------------------------------------------------------------------
# Пользовательские списки (аналог service.bat load_user_lists)
# -----------------------------------------------------------------------------

ensure_user_lists() {
    mkdir -p "$LISTS_DIR"

    if [[ ! -f "$LISTS_DIR/ipset-exclude-user.txt" ]]; then
        printf '203.0.113.113/32\n' > "$LISTS_DIR/ipset-exclude-user.txt"
    fi
    if [[ ! -f "$LISTS_DIR/list-general-user.txt" ]]; then
        {
            printf '# Never leave this file empty\n'
            printf 'domain.example.abc\n'
        } > "$LISTS_DIR/list-general-user.txt"
    fi
    if [[ ! -f "$LISTS_DIR/list-exclude-user.txt" ]]; then
        printf 'domain.example.abc\n' > "$LISTS_DIR/list-exclude-user.txt"
    fi
    fix_owner "$LISTS_DIR/ipset-exclude-user.txt" \
              "$LISTS_DIR/list-general-user.txt" \
              "$LISTS_DIR/list-exclude-user.txt" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# Game Filter (utils/game_filter.enabled, совместим с Windows-версией)
# -----------------------------------------------------------------------------

validate_port_range() {
    local input="${1// /}"
    input="${input%$'\r'}"
    [[ -n "$input" ]] || return 1

    local item start end
    local IFS=','
    read -ra items <<< "$input"
    [[ ${#items[@]} -gt 0 ]] || return 1

    for item in "${items[@]}"; do
        [[ "$item" =~ ^[1-9][0-9]*(-[1-9][0-9]*)?$ ]] || return 1
        start="${item%%-*}"
        if [[ "$item" == *-* ]]; then
            end="${item#*-}"
        else
            end="$start"
        fi
        (( start <= 65535 && end <= 65535 && start <= end )) || return 1
    done

    printf '%s' "$input"
    return 0
}

load_game_filter_state() {
    GF_MODE="disabled"
    GF_TCP_RANGE="1024-65535"
    GF_UDP_RANGE="1024-65535"

    local file="$UTILS_DIR/game_filter.enabled"
    if [[ -f "$file" ]]; then
        local line key value lower
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            [[ "$line" == *=* ]] || continue
            key="${line%%=*}"
            value="${line#*=}"
            key="${key//[[:space:]]/}"
            value="${value//[[:space:]]/}"
            lower="${key,,}"
            case "$lower" in
                mode) GF_MODE="${value,,}" ;;
                all)  GF_MODE="all" ;;
                tcp)  [[ -n "$value" ]] && GF_TCP_RANGE="$value" ;;
                udp)  [[ -n "$value" ]] && GF_UDP_RANGE="$value" ;;
            esac
        done < "$file"
    fi

    local normalized
    if normalized="$(validate_port_range "$GF_TCP_RANGE")"; then
        GF_TCP_RANGE="$normalized"
    else
        GF_TCP_RANGE="1024-65535"
    fi
    if normalized="$(validate_port_range "$GF_UDP_RANGE")"; then
        GF_UDP_RANGE="$normalized"
    else
        GF_UDP_RANGE="1024-65535"
    fi

    case "$GF_MODE" in
        all|tcp|udp|disabled) ;;
        *) GF_MODE="disabled" ;;
    esac

    case "$GF_MODE" in
        all)
            GF_TCP_PORTS="$GF_TCP_RANGE"
            GF_UDP_PORTS="$GF_UDP_RANGE"
            GF_PORTS="$GF_TCP_RANGE"
            GF_STATUS="enabled (TCP and UDP)"
            ;;
        tcp)
            GF_TCP_PORTS="$GF_TCP_RANGE"
            GF_UDP_PORTS="12"
            GF_PORTS="$GF_TCP_RANGE"
            GF_STATUS="enabled (TCP)"
            ;;
        udp)
            GF_TCP_PORTS="12"
            GF_UDP_PORTS="$GF_UDP_RANGE"
            GF_PORTS="$GF_UDP_RANGE"
            GF_STATUS="enabled (UDP)"
            ;;
        *)
            GF_TCP_PORTS="12"
            GF_UDP_PORTS="12"
            GF_PORTS="12"
            GF_STATUS="disabled"
            ;;
    esac
}

save_game_filter_state() {
    local file="$UTILS_DIR/game_filter.enabled"
    load_game_filter_state
    {
        printf 'mode=%s\n' "$GF_MODE"
        printf 'tcp=%s\n' "$GF_TCP_RANGE"
        printf 'udp=%s\n' "$GF_UDP_RANGE"
    } > "$file"
    fix_owner "$file"
}

set_game_filter_mode() {
    local requested="${1,,}"
    local new_mode
    case "$requested" in
        disabled|off|0) new_mode="disabled" ;;
        all|both)       new_mode="all" ;;
        tcp)            new_mode="tcp" ;;
        udp)            new_mode="udp" ;;
        *) die "Неверный режим Game Filter: $1 (ожидается disabled|all|tcp|udp)" ;;
    esac

    local file="$UTILS_DIR/game_filter.enabled"
    local tcp_range="1024-65535" udp_range="1024-65535"
    if [[ -f "$file" ]]; then
        tcp_range="$(sed -n 's/^tcp=//p' "$file" | tr -d '\r' | tail -n1)"
        udp_range="$(sed -n 's/^udp=//p' "$file" | tr -d '\r' | tail -n1)"
        [[ -n "$tcp_range" ]] || tcp_range="1024-65535"
        [[ -n "$udp_range" ]] || udp_range="1024-65535"
    fi
    {
        printf 'mode=%s\n' "$new_mode"
        printf 'tcp=%s\n' "$tcp_range"
        printf 'udp=%s\n' "$udp_range"
    } > "$file"
    fix_owner "$file"
    load_game_filter_state
}

set_game_filter_range() {
    local proto="${1,,}" raw="${2:-}"
    local normalized
    normalized="$(validate_port_range "$raw")" || die "Неверный диапазон портов: $raw"
    local file="$UTILS_DIR/game_filter.enabled"
    local mode="disabled" tcp_range="1024-65535" udp_range="1024-65535"
    if [[ -f "$file" ]]; then
        mode="$(sed -n 's/^mode=//p' "$file" | tail -n1)"; [[ -n "$mode" ]] || mode="disabled"
        tcp_range="$(sed -n 's/^tcp=//p' "$file" | tail -n1)"; [[ -n "$tcp_range" ]] || tcp_range="1024-65535"
        udp_range="$(sed -n 's/^udp=//p' "$file" | tail -n1)"; [[ -n "$udp_range" ]] || udp_range="1024-65535"
    fi
    case "$proto" in
        tcp) tcp_range="$normalized" ;;
        udp) udp_range="$normalized" ;;
        all) tcp_range="$normalized"; udp_range="$normalized" ;;
        *) die "Протокол должен быть tcp, udp или all" ;;
    esac
    {
        printf 'mode=%s\n' "$mode"
        printf 'tcp=%s\n' "$tcp_range"
        printf 'udp=%s\n' "$udp_range"
    } > "$file"
    fix_owner "$file"
    load_game_filter_state
}

game_filter_menu() {
    while true; do
        load_game_filter_state
        clear 2>/dev/null || true
        info "Выберите режим Game Filter (сейчас: $GF_STATUS):"
        [[ "$GF_MODE" == "disabled" ]] && info "  1. * Отключить" || info "  1.   Отключить"
        [[ "$GF_MODE" == "all" ]] && info "  2. * TCP и UDP" || info "  2.   TCP и UDP"
        [[ "$GF_MODE" == "tcp" ]] && info "  3. * TCP" || info "  3.   TCP"
        [[ "$GF_MODE" == "udp" ]] && info "  4. * UDP" || info "  4.   UDP"
        info "  5. Изменить диапазон TCP (сейчас: $GF_TCP_RANGE)"
        info "  6. Изменить диапазон UDP (сейчас: $GF_UDP_RANGE)"
        info "  7. Изменить оба диапазона"
        info "  0. Назад"
        echo
        read -r -p "Выберите действие (0-7): " choice || return 0
        case "$choice" in
            1) set_game_filter_mode disabled ;;
            2) set_game_filter_mode all ;;
            3) set_game_filter_mode tcp ;;
            4) set_game_filter_mode udp ;;
            5)
                read -r -p "Порты/диапазоны TCP (например 1024-1934,1936-65535): " raw
                if validate_port_range "$raw" >/dev/null; then set_game_filter_range tcp "$raw"; else warn "Неверный ввод"; pause_enter; fi
                continue
                ;;
            6)
                read -r -p "Порты/диапазоны UDP: " raw
                if validate_port_range "$raw" >/dev/null; then set_game_filter_range udp "$raw"; else warn "Неверный ввод"; pause_enter; fi
                continue
                ;;
            7)
                read -r -p "Порты/диапазоны TCP и UDP: " raw
                if validate_port_range "$raw" >/dev/null; then set_game_filter_range all "$raw"; else warn "Неверный ввод"; pause_enter; fi
                continue
                ;;
            0) return 0 ;;
            *) continue ;;
        esac
        warn "Перезапустите zapret/service, чтобы применить изменения."
        pause_enter
    done
}

# -----------------------------------------------------------------------------
# YouTube WS (utils/youtube_ws.enabled)
# -----------------------------------------------------------------------------

YWS_FILE="$UTILS_DIR/youtube_ws.enabled"
YWS_MODES=("disabled" "ws-fake" "ws-disorder" "ws-disorder2")
YWS_DEFAULT_MODE="ws-disorder"

load_youtube_ws_state() {
    YWS_MODE=""
    if [[ -f "$YWS_FILE" ]]; then
        local line key value lower
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            if [[ "$line" =~ ^[[:space:]]*mode=([a-z][a-z0-9-]*)[[:space:]]*$ ]]; then
                YWS_MODE="${BASH_REMATCH[1]}"
            fi
        done < "$YWS_FILE"
    else
        YWS_MODE="$YWS_DEFAULT_MODE"
        printf 'mode=%s\n' "$YWS_MODE" > "$YWS_FILE"
        fix_owner "$YWS_FILE"
    fi

    local m valid="false"
    for m in "${YWS_MODES[@]}"; do
        [[ "$YWS_MODE" == "$m" ]] && valid="true"
    done
    if [[ "$valid" != "true" ]]; then
        YWS_MODE="$YWS_DEFAULT_MODE"
    fi
}

save_youtube_ws_mode() {
    local mode="$1" m valid="false"
    for m in "${YWS_MODES[@]}"; do
        [[ "$mode" == "$m" ]] && valid="true"
    done
    [[ "$valid" == "true" ]] || die "Неверный режим YouTube WS: $mode (доступно: ${YWS_MODES[*]})"
    printf 'mode=%s\n' "$mode" > "$YWS_FILE"
    fix_owner "$YWS_FILE"
    YWS_MODE="$mode"
}

# Аналог %YoutubeWSOptions% из service.bat (без WinDivert-опции --wf-tcp-empty).
youtube_ws_options() {
    [[ -n "${YWS_MODE:-}" ]] || load_youtube_ws_state
    [[ "$YWS_MODE" == "disabled" ]] && return 0

    local opts="--ipcache-hostname=1 --lua-init=@\"${PF_LUA_PREFIX}wssize-retry.lua\""
    if [[ "$YWS_MODE" == "ws-fake" ]]; then
        opts+=" --blob=gz:0x00000000"
    fi
    printf '%s' "$opts"
}

# Аналог %YoutubeWSProfile% из service.bat.
youtube_ws_profile() {
    [[ -n "${YWS_MODE:-}" ]] || load_youtube_ws_state
    local actions=""
    case "$YWS_MODE" in
        disabled)
            return 0
            ;;
        ws-fake)
            actions="--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5 --lua-desync=multidisorder:pos=1,midsld:ip_id=zero"
            ;;
        ws-disorder)
            actions="--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero"
            ;;
        ws-disorder2)
            actions="--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero"
            ;;
    esac
    printf '%s' "--name=GooglevideoWS --filter-tcp=443 --hostlist-domains=googlevideo.com --payload=all --lua-desync=wssize_first_retry --lua-desync=wssize_fixer:wsize=1:scale=1 --payload=tls_client_hello ${actions} --new"
}

youtube_ws_menu() {
    while true; do
        load_youtube_ws_state
        clear 2>/dev/null || true
        info "YouTube WS (сейчас: $YWS_MODE)"
        echo
        local i=1 m
        for m in "${YWS_MODES[@]}"; do
            info "  ${i}. ${m}"
            i=$((i + 1))
        done
        info "  0. Назад"
        echo
        read -r -p "Выберите режим (0-${#YWS_MODES[@]}): " choice || return 0
        [[ "$choice" == "0" ]] && return 0
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#YWS_MODES[@]} )); then
            save_youtube_ws_mode "${YWS_MODES[$((choice - 1))]}"
            warn "Перезапустите стратегию или службу, чтобы применить изменения."
            pause_enter
        fi
    done
}

# -----------------------------------------------------------------------------
# IPSet Filter (списки lists/ipset-all.txt и .backup — совместимо с Windows)
# -----------------------------------------------------------------------------

IPSET_MARKER="203.0.113.113/32"

ipset_mode() {
    local list="$LISTS_DIR/ipset-all.txt"
    if [[ ! -f "$list" ]]; then
        echo "any"
        return 0
    fi
    if [[ ! -s "$list" ]]; then
        echo "any"
        return 0
    fi
    local nonempty
    nonempty="$(grep -cve '^[[:space:]]*$' "$list" 2>/dev/null || true)"
    nonempty="${nonempty:-0}"
    if [[ "$nonempty" -eq 1 ]] && grep -qE "^${IPSET_MARKER//./\\.}[[:space:]]*$" "$list" 2>/dev/null; then
        echo "none"
    else
        echo "loaded"
    fi
}

set_ipset_mode() {
    local target="${1,,}"
    local list="$LISTS_DIR/ipset-all.txt"
    local backup="$list.backup"
    local current
    current="$(ipset_mode)"

    case "$target" in
        none)
            if [[ "$current" == "loaded" ]]; then
                rm -f "$backup"
                mv "$list" "$backup"
            elif [[ "$current" == "any" ]]; then
                # бэкап не нужен/не существует — просто включаем marker
                :
            fi
            printf '%s\n' "$IPSET_MARKER" > "$list"
            ;;
        any)
            : > "$list"
            ;;
        loaded)
            if [[ "$current" == "loaded" ]]; then
                return 0
            fi
            if [[ ! -f "$backup" ]]; then
                die "Нет резервной копии ${backup}. Сначала обновите IPSet-список."
            fi
            rm -f "$list"
            mv "$backup" "$list"
            ;;
        *)
            die "Неизвестный режим IPSet: $1 (доступно: loaded|none|any)"
            ;;
    esac
    fix_owner "$list" "$backup" 2>/dev/null || true
}

update_ipset_list() {
    local list="$LISTS_DIR/ipset-all.txt"
    local tmp
    tmp="$(mktemp /tmp/zapret-ipset.XXXXXX)" || die "mktemp failed"
    info "Обновление lists/ipset-all.txt..."
    if ! curl -fsSL --connect-timeout 10 --max-time 60 "$FLOWSEAL_IPSET_URL" -o "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        err "Получен пустой список IPSet"
        return 1
    fi
    local current
    current="$(ipset_mode)"
    if [[ "$current" != "loaded" ]]; then
        warn "Режим IPSet был '$current' — после обновления он станет 'loaded'."
    fi
    # Если текущий список был в режиме loaded, сохраним его как backup не нужно:
    # новый список сразу становится рабочим.
    mv "$tmp" "$list"
    chmod 644 "$list" 2>/dev/null || true
    fix_owner "$list"
    ok "Список IPSet обновлён: ${list} ($(wc -l < "$list") строк)"
    if have_cmd systemctl && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        warn "Служба ${SERVICE_NAME} уже загрузила старый список — перезапустите её: ./service.sh service restart"
    elif [[ -f "$PIDFILE" ]]; then
        warn "Запущенный nfqws2 использует старую копию — перезапустите: ./service.sh service restart или ./service.sh kill"
    fi
}

# -----------------------------------------------------------------------------
# Проверка обновлений / автообновления
# -----------------------------------------------------------------------------

updates_enabled() {
    [[ -f "$UTILS_DIR/check_updates.enabled" ]]
}

toggle_updates_check() {
    local flag="$UTILS_DIR/check_updates.enabled"
    if [[ -f "$flag" ]]; then
        rm -f "$flag"
        info "Авто-проверка обновлений отключена."
    else
        printf 'ENABLED\n' > "$flag"
        fix_owner "$flag"
        info "Авто-проверка обновлений включена."
    fi
}

check_for_updates() {
    local soft="${1:-}"
    local local_ver remote_ver
    local_ver="$(tr -d '[:space:]' < "$SERVICE_DATA_DIR/version.txt" 2>/dev/null || true)"
    remote_ver="$(curl -fsSL --connect-timeout 5 --max-time 8 -H 'Cache-Control: no-cache' "$FLOWSEAL_VERSION_URL" 2>/dev/null || true)"
    remote_ver="${remote_ver//[[:space:]]/}"
    if [[ -z "$remote_ver" ]]; then
        if [[ "$soft" != "soft" ]]; then
            warn "Не удалось получить последнюю версию с GitHub. Это не влияет на работу zapret."
        fi
        return 0
    fi

    if [[ "$local_ver" == "$remote_ver" ]]; then
        [[ "$soft" == "soft" ]] || ok "Установлена последняя версия Flowseal: ${local_ver} (Linux-порт: $(local_version))"
        return 0
    fi

    if [[ "$soft" == "soft" ]]; then
        warn "Доступна новая версия стратегий Flowseal: ${remote_ver} (сейчас: ${local_ver:-unknown})"
        warn "Обновить можно командой: ./service.sh download-deps -s main"
    else
        warn "Доступна новая версия Flowseal: ${remote_ver} (установлена: ${local_ver:-unknown})"
        info "Страница релиза: https://github.com/${FLOWSEAL_REPO}/releases/latest"
        info "Обновление стратегий: ./service.sh download-deps -s main"
    fi
    return 0
}

maybe_check_updates() {
    [[ "${ZAPRET_NO_UPDATE_CHECK:-0}" == "1" ]] && return 0
    updates_enabled || return 0

    local cache="/tmp/zapret-discord-youtube-update-check"
    local now
    now="$(date +%s)"
    if [[ -f "$cache" ]]; then
        local ts
        ts="$(cat "$cache" 2>/dev/null || echo 0)"
        if [[ "$ts" =~ ^[0-9]+$ ]] && (( now - ts < 86400 )); then
            return 0
        fi
    fi
    printf '%s\n' "$now" > "$cache" 2>/dev/null || true
    ( check_for_updates soft ) &
}

# -----------------------------------------------------------------------------
# Загрузка зависимостей: nfqws2 (bol-van/zapret2) и стратегии Flowseal
# -----------------------------------------------------------------------------

platform_asset() {
    case "$(uname -m)" in
        x86_64|amd64) echo "linux-x86_64" ;;
        aarch64|arm64) echo "linux-arm64" ;;
        armv7l|armv6l|arm) echo "linux-arm" ;;
        i686|i386) echo "linux-x86" ;;
        mips64) echo "linux-mips64" ;;
        mipsel) echo "linux-mipsel" ;;
        mips) echo "linux-mips" ;;
        *) return 1 ;;
    esac
}

download_nfqws2() {
    local version="$1"
    have_cmd tar || die "Не установлен tar (нужен для распаковки nfqws2)"
    have_cmd sha256sum || die "Не установлена утилита sha256sum"
    if [[ "$version" == "latest" || -z "$version" ]]; then
        version="$(curl -fsSL --connect-timeout 10 "https://api.github.com/repos/${ZAPRET_REPO}/releases/latest" 2>/dev/null | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
        [[ -n "$version" ]] || die "Не удалось определить последнюю версию zapret2"
    fi
    local plat
    plat="$(platform_asset)" || die "Архитектура $(uname -m) не поддерживается готовыми сборками zapret2"

    local tmp
    tmp="$(mktemp -d /tmp/zapret2-dl.XXXXXX)" || die "mktemp failed"
    local archive="$tmp/zapret2-$version.tar.gz"
    local sha_file="$tmp/sha256sum.txt"
    local url="https://github.com/${ZAPRET_REPO}/releases/download/${version}/zapret2-${version}.tar.gz"
    local sha_url="https://github.com/${ZAPRET_REPO}/releases/download/${version}/sha256sum.txt"

    info "Скачивание nfqws2 ${version} (${plat})..."
    if ! curl -fsSL --connect-timeout 15 --max-time 180 "$url" -o "$archive"; then
        rm -rf "$tmp"
        die "Не удалось скачать $url"
    fi
    curl -fsSL --connect-timeout 10 --max-time 30 "$sha_url" -o "$sha_file" 2>/dev/null || true

    local member="zapret2-${version}/binaries/${plat}/nfqws2"
    if ! tar -xzf "$archive" -C "$tmp" "$member" 2>/dev/null; then
        rm -rf "$tmp"
        die "В архиве не найден $member"
    fi

    local extracted="$tmp/$member"
    if [[ -s "$sha_file" ]]; then
        local expected actual
        expected="$(awk -v m="$member" '$2==m {print $1}' "$sha_file" | head -n1)"
        if [[ -n "$expected" ]]; then
            actual="$(sha256sum "$extracted" | awk '{print $1}')"
            if [[ "$expected" != "$actual" ]]; then
                rm -rf "$tmp"
                die "Несовпадение SHA256 для nfqws2! Ожидалось $expected, получено $actual"
            fi
            ok "SHA256 проверен"
        fi
    fi

    mkdir -p "$BIN_DIR"
    install -m 755 "$extracted" "$NFQWS_BIN" 2>/dev/null || {
        cp -f "$extracted" "$NFQWS_BIN" && chmod 755 "$NFQWS_BIN"
    }
    fix_owner "$NFQWS_BIN"
    rm -rf "$tmp"
    ok "nfqws2 установлен: $NFQWS_BIN ($("$NFQWS_BIN" --version 2>&1 | head -n1))"
}

download_strategies() {
    local ref="${1:-main}"
    have_cmd tar || die "Не установлен tar (нужен для распаковки стратегий)"
    local tmp
    tmp="$(mktemp -d /tmp/flowseal-src.XXXXXX)" || die "mktemp failed"
    local url="https://github.com/${FLOWSEAL_REPO}/archive/${ref}.tar.gz"

    info "Скачивание стратегий Flowseal (${ref})..."
    if ! curl -fsSL --connect-timeout 15 --max-time 180 "$url" -o "$tmp/src.tar.gz"; then
        rm -rf "$tmp"
        die "Не удалось скачать стратегии из $url"
    fi
    if ! tar -xzf "$tmp/src.tar.gz" -C "$tmp" 2>/dev/null; then
        rm -rf "$tmp"
        die "Не удалось распаковать архив стратегий"
    fi

    local src_dir
    src_dir="$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n1)"
    [[ -n "$src_dir" ]] || { rm -rf "$tmp"; die "Пустой архив стратегий"; }

    local count=0 f base
    for f in "$src_dir"/*.bat; do
        [[ -f "$f" ]] || continue
        base="$(basename "$f")"
        cp -f "$f" "$ROOT_DIR/$base"
        count=$((count + 1))
    done
    if [[ -d "$src_dir/lua" ]]; then
        mkdir -p "$LUA_DIR"
        for f in "$src_dir"/lua/*.lua; do
            [[ -f "$f" ]] && cp -f "$f" "$LUA_DIR/"
        done
    fi
    if [[ -d "$src_dir/bin" ]]; then
        for f in "$src_dir"/bin/*.bin; do
            [[ -f "$f" ]] && cp -f "$f" "$BIN_DIR/"
        done
    fi
    # Базовые списки обновляем, но не трогаем ipset-all.txt и *-user.txt
    for f in list-general.txt list-google.txt list-exclude.txt ipset-exclude.txt; do
        [[ -f "$src_dir/lists/$f" ]] && cp -f "$src_dir/lists/$f" "$LISTS_DIR/$f"
    done
    [[ -f "$src_dir/.service/hosts" ]] && cp -f "$src_dir/.service/hosts" "$SERVICE_DATA_DIR/hosts"
    [[ -f "$src_dir/.service/ipset-service.txt" ]] && cp -f "$src_dir/.service/ipset-service.txt" "$SERVICE_DATA_DIR/ipset-service.txt"
    [[ -f "$src_dir/.service/version.txt" ]] && cp -f "$src_dir/.service/version.txt" "$SERVICE_DATA_DIR/version.txt"
    [[ -f "$src_dir/utils/targets.txt" ]] && cp -f "$src_dir/utils/targets.txt" "$UTILS_DIR/targets.txt"

    rm -rf "$tmp"
    ok "Стратегии и Lua-скрипты обновлены из Flowseal ${ref} (файлов .bat: ${count})"
    warn "Пользовательские списки lists/*-user.txt и ipset-all.txt не перезаписывались."
    warn "Перезапустите службу, если она установлена."
}

# -----------------------------------------------------------------------------
# Hosts (управляемый блок в /etc/hosts)
# -----------------------------------------------------------------------------

ZAPRET_HOSTS_BEGIN="# >>> zapret-discord-youtube >>>"
ZAPRET_HOSTS_END="# <<< zapret-discord-youtube <<<"

hosts_managed_block_current() {
    [[ -f /etc/hosts ]] && grep -qF "$ZAPRET_HOSTS_BEGIN" /etc/hosts
}

hosts_update() {
    local tmp
    tmp="$(mktemp /tmp/zapret-hosts.XXXXXX)" || die "mktemp failed"
    if ! curl -fsSL --connect-timeout 10 --max-time 30 "$FLOWSEAL_HOSTS_URL?t=$(date +%s)" -o "$tmp"; then
        rm -f "$tmp"
        err "Не удалось скачать hosts из репозитория Flowseal"
        return 1
    fi
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        err "Получен пустой файл hosts"
        return 1
    fi

    local merged
    merged="$(mktemp /tmp/zapret-hosts-merged.XXXXXX)" || { rm -f "$tmp"; die "mktemp failed"; }
    if [[ -f /etc/hosts ]]; then
        awk -v b="$ZAPRET_HOSTS_BEGIN" -v e="$ZAPRET_HOSTS_END" '
            $0 == b { skip=1; next }
            $0 == e { skip=0; next }
            !skip { print }
        ' /etc/hosts > "$merged"
    fi
    {
        printf '%s\n' "$ZAPRET_HOSTS_BEGIN"
        cat "$tmp"
        [[ -s "$tmp" && "$(tail -c 1 "$tmp")" != $'\n' ]] && printf '\n'
        printf '%s\n' "$ZAPRET_HOSTS_END"
    } >> "$merged"

    if ! is_root; then
        have_cmd sudo || { rm -f "$tmp" "$merged"; die "Нужны права root для изменения /etc/hosts"; }
    fi
    if ! as_root test -f /etc/hosts.zapret.bak; then
        as_root cp -a /etc/hosts /etc/hosts.zapret.bak 2>/dev/null || true
    fi
    as_root cp "$merged" /etc/hosts || { rm -f "$tmp" "$merged"; err "Не удалось обновить /etc/hosts"; return 1; }
    as_root chmod 644 /etc/hosts
    rm -f "$tmp" "$merged"
    ok "Файл /etc/hosts обновлён (резервная копия: /etc/hosts.zapret.bak)"
    info "Изменения в /etc/hosts применяются сразу, перезапуск zapret не нужен."
}

hosts_status() {
    if hosts_managed_block_current; then
        ok "Управляемый блок zapret присутствует в /etc/hosts"
    else
        warn "Управляемый блок zapret в /etc/hosts отсутствует"
    fi
    if [[ -f /etc/hosts.zapret.bak ]]; then
        info "Резервная копия: /etc/hosts.zapret.bak"
    fi
}

# -----------------------------------------------------------------------------
# Replace active fakes (совместимый с Windows-версией функционал)
# -----------------------------------------------------------------------------

list_fake_files() {
    local f
    for f in "$BIN_DIR"/*.bin; do
        [[ -f "$f" ]] || continue
        local base
        base="$(basename "$f")"
        [[ "$base" == ACTIVE_* ]] && continue
        printf '%s\n' "$base"
    done | sort
}

current_active_fake_name() {
    local active="$1" f hash
    [[ -f "$active" ]] || { echo "(not found)"; return; }
    hash="$(sha256sum "$active" | awk '{print $1}')"
    for f in "$BIN_DIR"/*.bin; do
        [[ -f "$f" ]] || continue
        local base
        base="$(basename "$f")"
        [[ "$base" == ACTIVE_* ]] && continue
        if [[ "$(sha256sum "$f" | awk '{print $1}')" == "$hash" ]]; then
            echo "$base"
            return
        fi
    done
    echo "(unknown)"
}

replace_active_fake() {
    local type="$1" source_name="$2"
    local active=""
    case "$type" in
        1|discord|ACTIVE_DISCORD) active="$BIN_DIR/ACTIVE_DISCORD_UDP.bin" ;;
        2|game|ACTIVE_GAME) active="$BIN_DIR/ACTIVE_GAME_UDP.bin" ;;
        *) die "Неверный тип фейка: $type (1=Discord UDP, 2=GameFilter UDP)" ;;
    esac
    [[ "$source_name" == *.bin ]] || source_name="${source_name}.bin"
    local source="$BIN_DIR/$source_name"
    [[ -f "$source" ]] || die "Файл фейка не найден: $source_name"
    [[ "$(basename "$source")" != ACTIVE_* ]] || die "Нельзя использовать ACTIVE_* в качестве источника"
    cp -f "$source" "$active"
    fix_owner "$active"
    ok "Заменён $(basename "$active") -> $source_name"
}

replace_fakes_menu() {
    while true; do
        clear 2>/dev/null || true
        local discord_cur game_cur
        discord_cur="$(current_active_fake_name "$BIN_DIR/ACTIVE_DISCORD_UDP.bin")"
        game_cur="$(current_active_fake_name "$BIN_DIR/ACTIVE_GAME_UDP.bin")"
        info "Fake типы:"
        info "  1. Discord UDP     (сейчас: ${discord_cur})"
        info "  2. GameFilter UDP  (сейчас: ${game_cur})"
        echo
        info "Доступные файлы фейков:"
        local -a files=()
        mapfile -t files < <(list_fake_files)
        local i=1 f
        for f in "${files[@]}"; do
            info "  ${i}. ${f}"
            i=$((i + 1))
        done
        echo
        info "Введите: <тип> <номер файла>, например: 1 4"
        info "0. Назад"
        read -r -p "Выбор: " type num || return 0
        [[ "$type" == "0" || -z "$type" ]] && return 0
        if [[ ! "$type" =~ ^[12]$ || ! "$num" =~ ^[0-9]+$ ]] || (( num < 1 || num > ${#files[@]} )); then
            warn "Неверный выбор"
            pause_enter
            continue
        fi
        replace_active_fake "$type" "${files[$((num - 1))]}"
        pause_enter
    done
}

# -----------------------------------------------------------------------------
# Диагностика
# -----------------------------------------------------------------------------

diagnostics() {
    local failures=0 warnings=0
    local item
    info "=== Диагностика zapret-discord-youtube (Linux-порт) ==="
    info "Версия: $(local_version), архитектура: $(uname -m), ядро: $(uname -r)"
    echo

    if [[ "$(uname -s)" == "Linux" ]]; then
        ok "ОС Linux"
    else
        err "ОС не Linux: $(uname -s)"; failures=$((failures + 1))
    fi

    if [[ -x "$NFQWS_BIN" ]]; then
        ok "nfqws2 найден: $("$NFQWS_BIN" --version 2>&1 | head -n1)"
    else
        err "nfqws2 не найден или не исполняемый: $NFQWS_BIN"
        info "    Запустите: ./service.sh download-deps --default"
        failures=$((failures + 1))
    fi

    if have_cmd nft; then
        ok "nftables доступен ($(nft --version 2>/dev/null | head -n1))"
    else
        warn "nftables не установлен"
        warnings=$((warnings + 1))
    fi
    if have_cmd iptables; then
        ok "iptables доступен"
    else
        warn "iptables не установлен"
        warnings=$((warnings + 1))
    fi

    local f
    for f in "$LUA_DIR/blobs.lua" "$LUA_DIR/zapret-lib.lua" "$LUA_DIR/zapret-antidpi.lua" "$LUA_DIR/wssize-retry.lua"; do
        if [[ -f "$f" ]]; then
            ok "Lua-файл: $(basename "$f")"
        else
            err "Отсутствует Lua-файл: $f"; failures=$((failures + 1))
        fi
    done

    local bin_count=0
    local bin
    for bin in "$BIN_DIR"/*.bin; do [[ -f "$bin" ]] && bin_count=$((bin_count + 1)); done
    if (( bin_count > 0 )); then
        ok "Blob-файлов в bin/: ${bin_count}"
    else
        err "В bin/ нет .bin файлов"; failures=$((failures + 1))
    fi

    for f in "$LISTS_DIR/list-general.txt" "$LISTS_DIR/list-google.txt" "$LISTS_DIR/list-exclude.txt" "$LISTS_DIR/ipset-exclude.txt"; do
        if [[ -f "$f" ]]; then
            ok "Список: $(basename "$f")"
        else
            err "Отсутствует список: $f"; failures=$((failures + 1))
        fi
    done

    if [[ -f "$CONF_FILE" ]]; then
        load_config
        if [[ -n "$strategy" && -f "$(strategy_file_path "$strategy")" ]]; then
            ok "Конфигурация: strategy=${strategy}, interface=${interface}, backend=${firewall_backend}"
        else
            err "В conf.env не указана/не найдена стратегия: '${strategy:-}'"; failures=$((failures + 1))
        fi
    else
        warn "conf.env не создан (для разового запуска не обязателен)"
        warnings=$((warnings + 1))
    fi

    load_game_filter_state
    load_youtube_ws_state
    info "Game Filter: ${GF_STATUS} (TCP=${GF_TCP_RANGE}, UDP=${GF_UDP_RANGE})"
    info "YouTube WS: ${YWS_MODE}"
    info "IPSet режим: $(ipset_mode) ($(wc -l < "$LISTS_DIR/ipset-all.txt" 2>/dev/null || echo 0) строк)"

    if have_cmd systemctl; then
        if [[ -f "$SYSTEMD_UNIT_FILE" ]]; then
            if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
                ok "Служба ${SERVICE_NAME}: активна"
            else
                warn "Служба ${SERVICE_NAME} установлена, но не активна"
                warnings=$((warnings + 1))
            fi
        else
            warn "Служба ${SERVICE_NAME} не установлена"
            warnings=$((warnings + 1))
        fi
        if systemctl is-active --quiet "$OLD_ADAPTER_SERVICE" 2>/dev/null; then
            err "Активна старая служба ${OLD_ADAPTER_SERVICE}! Возможен конфликт."
            failures=$((failures + 1))
        fi
    fi

    if pgrep -x nfqws2 >/dev/null 2>&1; then
        ok "Процесс nfqws2 запущен (PID: $(pgrep -x nfqws2 | tr '\n' ' '))"
    else
        warn "Процесс nfqws2 не запущен"
        warnings=$((warnings + 1))
    fi

    if is_root || sudo -n true 2>/dev/null; then
        if have_cmd nft && as_root nft list table inet "$NFT_TABLE" >/dev/null 2>&1; then
            ok "Таблица nftables inet ${NFT_TABLE} присутствует"
        else
            warn "Таблица nftables inet ${NFT_TABLE} не найдена"
        fi
    else
        info "Проверка таблицы nftables пропущена (нужен root/sudo)"
    fi

    local mod
    for mod in nfnetlink_queue nf_conntrack; do
        if [[ -f /proc/modules ]] && grep -q "^${mod} " /proc/modules; then
            ok "Модуль ядра ${mod} загружен"
        else
            info "Модуль ядра ${mod} не в списке /proc/modules (может быть встроен/автозагружен)"
        fi
    done

    if [[ -r /etc/resolv.conf ]]; then
        info "DNS (/etc/resolv.conf): $(grep -E '^(nameserver|options)' /etc/resolv.conf | tr '\n' ' ')"
        warn "Убедитесь, что в браузере/системе включён Secure DNS (DoH), иначе YouTube/Discord могут не открываться."
    fi

    local env_proxy
    for env_proxy in http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY; do
        if [[ -n "${!env_proxy:-}" ]]; then
            warn "Установлена прокси-переменная ${env_proxy}=${!env_proxy}"
            warnings=$((warnings + 1))
        fi
    done

    if [[ -f /etc/hosts ]] && hosts_managed_block_current; then
        ok "Блок zapret в /etc/hosts присутствует"
    else
        info "Блок zapret в /etc/hosts не установлен (./service.sh hosts update)"
    fi

    echo
    info "Итог: ошибок — ${failures}, предупреждений — ${warnings}"
    return 0
}

# -----------------------------------------------------------------------------
# Тесты стратегий по utils/targets.txt
# -----------------------------------------------------------------------------

parse_targets() {
    local file="$UTILS_DIR/targets.txt"
    [[ -f "$file" ]] || return 1
    local line key value
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        if [[ "$line" =~ ^[[:space:]]*([A-Za-z0-9_]+)[[:space:]]*=[[:space:]]*\"([^\"]+)\" ]]; then
            key="${BASH_REMATCH[1]}"
            value="${BASH_REMATCH[2]}"
            printf '%s\t%s\n' "$key" "$value"
        fi
    done < "$file"
}

run_targets_check() {
    TEST_PASS=0
    TEST_TOTAL=0
    local -a keys=() values=()
    local key value
    while IFS=$'\t' read -r key value; do
        [[ -z "$key" ]] && continue
        keys+=("$key")
        values+=("$value")
    done < <(parse_targets)

    local width="${TEST_TERM_WIDTH:-${COLUMNS:-80}}"
    [[ "$width" =~ ^[0-9]+$ ]] || width=80
    (( width < 40 )) && width=40

    local max_key=0
    local k
    for k in "${keys[@]}"; do
        (( ${#k} > max_key )) && max_key=${#k}
    done
    local key_width="$max_key"
    (( key_width > 24 )) && key_width=24
    # В узком терминале убираем выравнивание колонок, чтобы строки не переносились
    (( width < 78 )) && key_width=0

    local total=${#keys[@]}
    local pass=0 i display code color tag
    local reserve_key=$key_width
    (( reserve_key == 0 )) && reserve_key=$max_key
    (( reserve_key > 24 )) && reserve_key=24
    local avail=$((width - 2 - 6 - 1 - 11 - reserve_key - 1))
    (( avail < 12 )) && avail=12

    for ((i = 0; i < total; i++)); do
        key="${keys[$i]}"
        value="${values[$i]}"
        display="$value"
        if [[ "$display" == PING:* ]]; then
            display="${display#PING:}"
            if have_cmd ping && ping -c 1 -W 2 "$display" >/dev/null 2>&1; then
                pass=$((pass + 1)); color="$GREEN"; tag="PASS"
            else
                color="$RED"; tag="FAIL"
            fi
            printf '  %s[%s]%s ' "$color" "$tag" "$NC"
            if (( key_width > 0 )); then
                printf '%-*s ' "$key_width" "$key"
            else
                printf '%s ' "$key"
            fi
            printf '%s\n' "$display"
        else
            local url="$display"
            code="$(curl -sS -o /dev/null --connect-timeout 3 --max-time 6 -w '%{http_code}' "$url" 2>/dev/null || echo 000)"
            if [[ "$code" =~ ^[23][0-9][0-9]$ ]]; then
                pass=$((pass + 1)); color="$GREEN"; tag="PASS"
            else
                color="$RED"; tag="FAIL"
            fi
            display="$url"
            display="${display#http://}"
            display="${display#https://}"
            if (( ${#display} > avail )); then
                display="${display:0:$((avail - 3))}..."
            fi
            printf '  %s[%s]%s ' "$color" "$tag" "$NC"
            if (( key_width > 0 )); then
                printf '%-*s ' "$key_width" "$key"
            else
                printf '%s ' "$key"
            fi
            printf '%s (HTTP %s)\n' "$display" "$code"
        fi
    done
    TEST_PASS="$pass"
    TEST_TOTAL="$total"
}
