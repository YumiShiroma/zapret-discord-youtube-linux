#!/usr/bin/env bash
# =============================================================================
# Поиск, нормализация, парсинг и валидация .bat-стратегий Flowseal (winws2)
# =============================================================================

[[ -n "${_ZAPRET_LINUX_STRATEGIES_LOADED:-}" ]] && return 0
_ZAPRET_LINUX_STRATEGIES_LOADED=1

get_strategies() {
    {
        if [[ -d "$CUSTOM_STRATEGIES_DIR" ]]; then
            local f
            for f in "$CUSTOM_STRATEGIES_DIR"/*.bat; do
                [[ -f "$f" ]] && basename "$f"
            done
        fi
        local f
        for f in "$ROOT_DIR"/*.bat; do
            [[ -f "$f" ]] || continue
            local base
            base="$(basename "$f")"
            [[ "$base" == "service.bat" ]] && continue
            printf '%s\n' "$base"
        done
    } | LC_ALL=C sort -uV
}

strategy_file_path() {
    local name="$1"
    if [[ -f "$CUSTOM_STRATEGIES_DIR/$name" ]]; then
        printf '%s\n' "$CUSTOM_STRATEGIES_DIR/$name"
        return 0
    fi
    if [[ -f "$ROOT_DIR/$name" ]]; then
        printf '%s\n' "$ROOT_DIR/$name"
        return 0
    fi
    return 1
}

_strategy_slug() {
    local s="${1,,}"
    s="${s%.bat}"
    s="${s#general}"
    s="${s//[^a-z0-9]/}"
    printf '%s' "$s"
}

# Печатает нормализованное имя стратегии или возвращает 1.
normalize_strategy() {
    local s="$1"
    local base="${s%.bat}"
    local -a strategies=()
    mapfile -t strategies < <(get_strategies)
    [[ ${#strategies[@]} -gt 0 ]] || return 1

    local -a candidates=("$s" "$base" "${base}.bat" "general_${base}" "general_${base}.bat")
    local cand item cand_lc item_lc

    for cand in "${candidates[@]}"; do
        for item in "${strategies[@]}"; do
            [[ "$item" == "$cand" ]] && { printf '%s\n' "$item"; return 0; }
        done
    done

    for cand in "${candidates[@]}"; do
        cand_lc="${cand,,}"
        for item in "${strategies[@]}"; do
            item_lc="${item,,}"
            [[ "$item_lc" == "$cand_lc" ]] && { printf '%s\n' "$item"; return 0; }
        done
    done

    local slug_cand
    slug_cand="$(_strategy_slug "$base")"
    if [[ -n "$slug_cand" ]]; then
        for item in "${strategies[@]}"; do
            if [[ "$(_strategy_slug "${item%.bat}")" == "$slug_cand" ]]; then
                printf '%s\n' "$item"
                return 0
            fi
        done
    fi

    return 1
}

# Разбивает строку на аргументы, сохраняя пробелы внутри двойных кавычек.
split_bat_args() {
    local s="$1"
    PARSED_ARGS=()
    local cur="" instr=0 c i n=${#s}

    for ((i = 0; i < n; i++)); do
        c="${s:i:1}"
        if [[ "$c" == '"' ]]; then
            instr=$((1 - instr))
        elif [[ ( "$c" == ' ' || "$c" == $'\t' || "$c" == $'\n' ) && $instr -eq 0 ]]; then
            if [[ -n "$cur" ]]; then
                PARSED_ARGS+=("$cur")
                cur=""
            fi
        else
            cur+="$c"
        fi
    done
    [[ -n "$cur" ]] && PARSED_ARGS+=("$cur")
}

_strip_port_entry() {
    local list="$1" target="$2" out=() p
    local -a parts=()
    IFS=',' read -ra parts <<< "$list"
    for p in "${parts[@]}"; do
        [[ -z "$p" || "$p" == "$target" ]] && continue
        out+=("$p")
    done
    local IFS=','
    printf '%s' "${out[*]}"
}

# Парсит .bat стратегии. Устанавливает глобальные:
#   tcp_ports, udp_ports, nfqws_params[]
# Использует префиксы PF_* (репозиторий или runtime-каталог).
parse_bat_file() {
    local file="$1"
    [[ -f "$file" ]] || { err "Файл стратегии не найден: $file"; return 1; }
    ensure_user_lists
    load_game_filter_state
    load_youtube_ws_state

    local content
    content="$(tr -d '\r' < "$file")"

    if [[ "$content" != *winws2.exe* ]]; then
        if [[ "$content" == *winws.exe* ]]; then
            err "'$(basename "$file")' использует устаревший winws (zapret 1.x). Нужен winws2/zapret2."
        else
            err "В '$(basename "$file")' не найдена команда winws2.exe"
        fi
        return 1
    fi

    local tail="${content#*winws2.exe}"
    tail="${tail#\"}"

    local cmd="" line trimmed
    while IFS= read -r line; do
        line="${line%$'\r'}"
        trimmed="$line"
        trimmed="${trimmed#"${trimmed%%[![:space:]]*}"}"
        trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
        [[ -z "$trimmed" ]] && continue
        if [[ "$trimmed" != --* && "$trimmed" != %* && "$trimmed" != \"--* ]]; then
            break
        fi
        line="${line%"${line##*[![:space:]]}"}"
        if [[ "$line" == *"^" ]]; then
            line="${line%^}"
        fi
        line="${line%"${line##*[![:space:]]}"}"
        line="${line#"${line%%[![:space:]]*}"}"
        cmd+="${cmd:+ }$line"
    done <<< "$tail"

    local yws_opts yws_prof
    yws_opts="$(youtube_ws_options)"
    yws_prof="$(youtube_ws_profile)"

    cmd="${cmd//%YoutubeWSOptions%/$yws_opts}"
    cmd="${cmd//%YoutubeWSProfile%/$yws_prof}"
    cmd="${cmd//%GameFilterTCP%/$GF_TCP_PORTS}"
    cmd="${cmd//%GameFilterUDP%/$GF_UDP_PORTS}"
    cmd="${cmd//%GameFilter%/$GF_PORTS}"
    cmd="${cmd//%BIN%/$PF_BIN_PREFIX}"
    cmd="${cmd//%LISTS%/$PF_LISTS_PREFIX}"
    cmd="${cmd//%LUA%/$PF_LUA_PREFIX}"
    # Относительные Windows-пути из пользовательских/устаревших стратегий
    cmd="${cmd//'..\lua\'/$PF_LUA_PREFIX}"
    cmd="${cmd//'..\lists\'/$PF_LISTS_PREFIX}"
    cmd="${cmd//'..\bin\'/$PF_BIN_PREFIX}"
    cmd="${cmd//'.\'/$ROOT_DIR/}"

    split_bat_args "$cmd"

    tcp_ports=""
    udp_ports=""
    nfqws_params=()

    local tok
    for tok in "${PARSED_ARGS[@]}"; do
        case "$tok" in
            --wf-tcp-out=*) tcp_ports="${tok#*=}" ;;
            --wf-udp-out=*) udp_ports="${tok#*=}" ;;
            --wf-tcp=*)     tcp_ports="${tok#*=}" ;;
            --wf-udp=*)     udp_ports="${tok#*=}" ;;
            --wf-*)         : ;;
            --chdir|--chdir=*) : ;;
            *) nfqws_params+=("$tok") ;;
        esac
    done

    tcp_ports="${tcp_ports#,}"; tcp_ports="${tcp_ports%,}"
    udp_ports="${udp_ports#,}"; udp_ports="${udp_ports%,}"
    # Порт 12 — служебная заглушка Flowseal для выключенного GameFilter.
    tcp_ports="$(_strip_port_entry "$tcp_ports" "12")"
    udp_ports="$(_strip_port_entry "$udp_ports" "12")"

    if [[ -z "$tcp_ports" && -z "$udp_ports" ]]; then
        err "В '$(basename "$file")' не найдены --wf-tcp-out/--wf-udp-out"
        return 1
    fi
    if [[ ${#nfqws_params[@]} -eq 0 ]]; then
        err "В '$(basename "$file")' не извлечены параметры для nfqws2"
        return 1
    fi
    return 0
}

# Проверка стратегии через nfqws2 --dry-run (root не требуется).
validate_strategy_file() {
    local file="$1"
    [[ -x "$NFQWS_BIN" ]] || { err "nfqws2 не найден: $NFQWS_BIN. Сначала: ./service.sh download-deps --default"; return 1; }

    local saved_bin="$PF_BIN_PREFIX" saved_lists="$PF_LISTS_PREFIX" saved_lua="$PF_LUA_PREFIX"
    PF_BIN_PREFIX="$BIN_DIR/"
    PF_LISTS_PREFIX="$LISTS_DIR/"
    PF_LUA_PREFIX="$LUA_DIR/"

    if ! parse_bat_file "$file"; then
        PF_BIN_PREFIX="$saved_bin"; PF_LISTS_PREFIX="$saved_lists"; PF_LUA_PREFIX="$saved_lua"
        return 1
    fi

    local output rc=0
    output="$(cd "$ROOT_DIR" && "$NFQWS_BIN" --dry-run --chdir="$ROOT_DIR" \
        --fwmark="$FWMARK" --qnum="$QUEUE_NUM" "${nfqws_params[@]}" 2>&1)" || rc=$?

    PF_BIN_PREFIX="$saved_bin"; PF_LISTS_PREFIX="$saved_lists"; PF_LUA_PREFIX="$saved_lua"

    if [[ $rc -ne 0 ]]; then
        err "Валидация '$(basename "$file")' не пройдена (код $rc):"
        printf '%s\n' "$output" | tail -n 20 >&2
        return 1
    fi
    return 0
}

validate_strategies() {
    local target="${1:-}"
    local -a files=()
    if [[ -n "$target" ]]; then
        local normalized path
        normalized="$(normalize_strategy "$target")" || { err "Стратегия не найдена: $target"; return 1; }
        path="$(strategy_file_path "$normalized")"
        files+=("$path")
    else
        local name path
        while IFS= read -r name; do
            path="$(strategy_file_path "$name")" && files+=("$path")
        done < <(get_strategies)
    fi

    local failed=0 f
    for f in "${files[@]}"; do
        if validate_strategy_file "$f"; then
            ok "$(basename "$f")"
        else
            failed=$((failed + 1))
        fi
    done
    if (( failed > 0 )); then
        err "Не прошли проверку: ${failed} из ${#files[@]}"
        return 1
    fi
    ok "Все стратегии (${#files[@]}) корректны для nfqws2"
    return 0
}
