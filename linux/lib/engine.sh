#!/usr/bin/env bash
# =============================================================================
# Движок: подготовка runtime, запуск/остановка nfqws2, systemd-служба, тесты
# =============================================================================

[[ -n "${_ZAPRET_LINUX_ENGINE_LOADED:-}" ]] && return 0
_ZAPRET_LINUX_ENGINE_LOADED=1

# Копирует всё необходимое в /tmp с правами на чтение для всех: nfqws2 после
# сброса привилегий не может читать файлы в домашнем каталоге с правами 700.
prepare_runtime() {
    load_game_filter_state
    load_youtube_ws_state
    ensure_user_lists

    [[ -x "$NFQWS_BIN" ]] || { err "nfqws2 не найден: $NFQWS_BIN (./service.sh download-deps --default)"; return 1; }
    [[ -d "$LUA_DIR" ]] || { err "Каталог lua не найден: $LUA_DIR"; return 1; }
    [[ -d "$LISTS_DIR" ]] || { err "Каталог lists не найден: $LISTS_DIR"; return 1; }

    if [[ -e "$RUNTIME_DIR" && ! -w "$RUNTIME_DIR" ]]; then
        as_root rm -rf "$RUNTIME_DIR" 2>/dev/null || true
    else
        rm -rf "$RUNTIME_DIR" 2>/dev/null || true
    fi
    mkdir -p "$RUNTIME_DIR/bin" "$RUNTIME_DIR/lists" "$RUNTIME_DIR/lua" || {
        as_root mkdir -p "$RUNTIME_DIR/bin" "$RUNTIME_DIR/lists" "$RUNTIME_DIR/lua" || {
            err "Не удалось создать runtime-каталог $RUNTIME_DIR"
            return 1
        }
    }

    cp -f "$NFQWS_BIN" "$RUNTIME_DIR/bin/nfqws2" || return 1
    local f
    for f in "$BIN_DIR"/*.bin; do
        [[ -f "$f" ]] && cp -f "$f" "$RUNTIME_DIR/bin/" || return 1
    done
    for f in "$LISTS_DIR"/*; do
        [[ -f "$f" ]] && cp -f "$f" "$RUNTIME_DIR/lists/" || return 1
    done
    for f in "$LUA_DIR"/*.lua; do
        [[ -f "$f" ]] && cp -f "$f" "$RUNTIME_DIR/lua/" || return 1
    done

    chmod -R a+rX "$RUNTIME_DIR" 2>/dev/null || true
    chmod 755 "$RUNTIME_DIR/bin/nfqws2" 2>/dev/null || true
    if is_root && [[ -n "${SUDO_UID:-}" && -n "${SUDO_GID:-}" ]]; then
        chown -R "$SUDO_UID:$SUDO_GID" "$RUNTIME_DIR" 2>/dev/null || true
    fi

    RUN_NFQWS="$RUNTIME_DIR/bin/nfqws2"
    PF_BIN_PREFIX="$RUNTIME_DIR/bin/"
    PF_LISTS_PREFIX="$RUNTIME_DIR/lists/"
    PF_LUA_PREFIX="$RUNTIME_DIR/lua/"
    return 0
}

pid_alive() {
    local pid="$1"
    [[ -n "$pid" && "$pid" =~ ^[0-9]+$ ]] || return 1
    # /proc виден и для чужих процессов (nfqws2 по умолчанию сбрасывает UID)
    [[ -d "/proc/$pid" ]] && return 0
    kill -0 "$pid" 2>/dev/null
}

stop_nfqws2() {
    local pid=""
    if [[ -f "$PIDFILE" ]]; then
        pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    fi

    if pid_alive "$pid"; then
        as_root kill "$pid" 2>/dev/null || true
        local i
        for i in 1 2 3 4 5 6 7 8 9 10; do
            pid_alive "$pid" || break
            sleep 0.2
        done
        if pid_alive "$pid"; then
            as_root kill -9 "$pid" 2>/dev/null || true
        fi
    fi

    # Добиваем процесс именно из нашего runtime-каталога (если pidfile потерян)
    if have_cmd pgrep; then
        local p
        for p in $(pgrep -f '/tmp/zapret-discord-youtube-[0-9]*/bin/nfqws2' 2>/dev/null || true); do
            as_root kill "$p" 2>/dev/null || true
        done
    fi

    as_root rm -f "$PIDFILE" 2>/dev/null || true
}

engine_running() {
    [[ -f "$PIDFILE" ]] || return 1
    local pid
    pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    pid_alive "$pid"
}

stop_engine() {
    stop_nfqws2
    firewall_clear "${FIREWALL_BACKEND:-auto}"
}

# Запуск nfqws2 + правил файрвола в фоне. Глобальные: ENGINE_PID, ENGINE_STRATEGY
engine_start() {
    local requested_strategy="$1"
    local iface="${2:-${interface:-any}}"
    local backend="${3:-${firewall_backend:-auto}}"
    FIREWALL_BACKEND="$backend"

    check_old_adapter_service || return 1

    local normalized path
    normalized="$(normalize_strategy "$requested_strategy")" || {
        err "Стратегия не найдена: $requested_strategy"
        return 1
    }
    path="$(strategy_file_path "$normalized")" || return 1

    if engine_running; then
        info "Остановка предыдущего процесса nfqws2..."
        stop_engine
    elif have_cmd pgrep && pgrep -x nfqws2 >/dev/null 2>&1; then
        err "Уже запущен другой процесс nfqws2. Остановите его (./service.sh kill или вручную) и повторите."
        return 1
    fi

    if ! prepare_runtime; then
        return 1
    fi

    if ! parse_bat_file "$path"; then
        return 1
    fi

    local tcp_ports_local="$tcp_ports" udp_ports_local="$udp_ports"
    local -a nfqws_args=( "${nfqws_params[@]}" )

    detect_firewall_backend "$backend" || return 1

    # Авторизация sudo до фонового запуска (чтобы пароль спросился в терминале)
    if ! is_root; then
        as_root true || { err "Не удалось получить права root"; return 1; }
    fi

    local -a full_args=(
        "$RUN_NFQWS"
        --chdir="$RUNTIME_DIR"
        --fwmark="$FWMARK"
        --qnum="$QUEUE_NUM"
        --pidfile="$PIDFILE"
        "${nfqws_args[@]}"
    )

    log "Запуск стратегии: $normalized (интерфейс: $iface, файрвол: $FIREWALL_BACKEND_RESOLVED)"
    if [[ -n "${ZAPRET_ENGINE_LOG:-}" ]]; then
        if is_root; then
            "${full_args[@]}" >>"$ZAPRET_ENGINE_LOG" 2>&1 &
        else
            sudo "${full_args[@]}" >>"$ZAPRET_ENGINE_LOG" 2>&1 &
        fi
    elif is_root; then
        "${full_args[@]}" &
    else
        sudo "${full_args[@]}" &
    fi
    ENGINE_PID=$!
    ENGINE_STRATEGY="$normalized"

    # Даём nfqws2 время создать NFQUEUE-сокет / завершиться с ошибкой
    sleep 0.7
    if ! pid_alive "$ENGINE_PID" && [[ -n "${ZAPRET_ENGINE_LOG:-}" ]] && ! engine_running; then
        err "nfqws2 завершился сразу после запуска. Проверьте параметры/логи."
        tail -n 20 "$ZAPRET_ENGINE_LOG" >&2 2>/dev/null || true
        wait "$ENGINE_PID" 2>/dev/null || true
        return 1
    fi
    if ! pid_alive "$ENGINE_PID" && [[ -z "${ZAPRET_ENGINE_LOG:-}" ]]; then
        err "nfqws2 завершился сразу после запуска. Проверьте параметры/логи."
        wait "$ENGINE_PID" 2>/dev/null || true
        return 1
    fi

    if ! firewall_apply "$tcp_ports_local" "$udp_ports_local" "$iface" "$FIREWALL_BACKEND_RESOLVED"; then
        err "Не удалось применить правила файрвола (${FIREWALL_BACKEND_RESOLVED})"
        stop_engine
        return 1
    fi

    ok "zapret запущен: ${normalized}"
    info "Перехват: TCP=${tcp_ports_local:-нет}, UDP=${udp_ports_local:-нет}"
    return 0
}

wait_engine() {
    local rc=0
    wait "${ENGINE_PID:-0}" 2>/dev/null || rc=$?
    return 0
}

cleanup_trap() {
    stop_engine
}

run_foreground() {
    local requested_strategy="$1"
    local iface="$2"
    local backend="$3"

    if have_cmd systemctl && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        err "Служба ${SERVICE_NAME} активна. Для разового запуска сначала остановите её: ./service.sh service stop"
        return 1
    fi

    engine_start "$requested_strategy" "$iface" "$backend" || return 1

    trap 'cleanup_trap; exit 130' INT
    trap 'cleanup_trap; exit 143' TERM
    trap 'cleanup_trap' EXIT

    info "Нажмите Ctrl+C для остановки..."
    wait_engine
    trap - EXIT INT TERM
    stop_engine
    return 0
}

daemon_main() {
    load_config || { err "Не найден конфигурационный файл $CONF_FILE"; return 1; }
    [[ -n "$strategy" ]] || { err "В $CONF_FILE не указана strategy"; return 1; }

    engine_start "$strategy" "$interface" "$firewall_backend" || return 1

    trap 'cleanup_trap; exit 0' TERM INT
    trap 'cleanup_trap' EXIT

    wait "$ENGINE_PID" 2>/dev/null || true
    cleanup_trap
    return 0
}

kill_command() {
    if [[ -f "$CONF_FILE" ]]; then
        load_config "$CONF_FILE" 2>/dev/null || true
    fi
    stop_engine
    ok "zapret остановлен, правила файрвола очищены"
}

# -----------------------------------------------------------------------------
# systemd-служба
# -----------------------------------------------------------------------------

service_is_installed() {
    [[ -f "$SYSTEMD_UNIT_FILE" ]]
}

service_install() {
    check_old_adapter_service || return 1
    have_cmd systemctl || die "systemctl не найден — systemd-служба недоступна"

    local chosen="${1:-}"
    if [[ -f "$CONF_FILE" ]]; then
        load_config "$CONF_FILE" || true
    fi
    if [[ -n "$chosen" ]]; then
        local normalized
        normalized="$(normalize_strategy "$chosen")" || die "Стратегия не найдена: $chosen"
        strategy="$normalized"
    else
        [[ -n "${strategy:-}" ]] || die "Стратегия не задана. Выполните: ./service.sh service install '<имя>.bat' или ./service.sh config set strategy '<имя>.bat'"
        local normalized
        normalized="$(normalize_strategy "$strategy")" || die "Стратегия из conf.env не найдена: $strategy"
        strategy="$normalized"
    fi
    interface="${interface:-any}"
    firewall_backend="${firewall_backend:-auto}"

    [[ -x "$NFQWS_BIN" ]] || die "nfqws2 не найден. Сначала: ./service.sh download-deps --default"
    [[ -x "$ROOT_DIR/service.sh" ]] || chmod +x "$ROOT_DIR/service.sh"

    save_config

    local tmp
    tmp="$(mktemp /tmp/zapret-unit.XXXXXX)" || die "mktemp failed"
    cat > "$tmp" <<EOF
[Unit]
Description=Zapret Discord YouTube (Linux port, nfqws2)
Documentation=https://github.com/Flowseal/zapret-discord-youtube
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$ROOT_DIR
ExecStart=$ROOT_DIR/service.sh daemon
ExecStop=$ROOT_DIR/service.sh kill
TimeoutStopSec=10
Restart=no

[Install]
WantedBy=multi-user.target
EOF
    as_root install -m 644 "$tmp" "$SYSTEMD_UNIT_FILE" || { rm -f "$tmp"; die "Не удалось записать unit-файл"; }
    rm -f "$tmp"

    as_root systemctl daemon-reload
    as_root systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
    as_root systemctl restart "$SERVICE_NAME"
    sleep 1
    if assert_service_active; then
        ok "Служба ${SERVICE_NAME} установлена и запущена (${strategy})"
    else
        err "Служба установлена, но не активна. Смотрите: journalctl -u ${SERVICE_NAME} -n 50"
        return 1
    fi
}

assert_service_active() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            return 0
        fi
        sleep 0.5
    done
    return 1
}

service_remove() {
    if [[ -f "$CONF_FILE" ]]; then
        load_config "$CONF_FILE" 2>/dev/null || true
    fi
    if have_cmd systemctl; then
        as_root systemctl stop "$SERVICE_NAME" 2>/dev/null || true
        as_root systemctl disable "$SERVICE_NAME" 2>/dev/null || true
    fi
    as_root rm -f "$SYSTEMD_UNIT_FILE" 2>/dev/null || true
    if have_cmd systemctl; then
        as_root systemctl daemon-reload 2>/dev/null || true
    fi
    stop_engine
    ok "Служба ${SERVICE_NAME} удалена, правила файрвола очищены"
}

service_start() {
    service_is_installed || { err "Служба не установлена"; return 1; }
    check_old_adapter_service || return 1
    as_root systemctl start "$SERVICE_NAME"
    sleep 1
    if assert_service_active; then
        ok "Служба ${SERVICE_NAME} запущена"
    else
        err "Служба не запустилась. Смотрите: journalctl -u ${SERVICE_NAME} -n 50"
        return 1
    fi
}

service_stop() {
    service_is_installed || { err "Служба не установлена"; return 1; }
    if [[ -f "$CONF_FILE" ]]; then
        load_config "$CONF_FILE" 2>/dev/null || true
    fi
    as_root systemctl stop "$SERVICE_NAME"
    stop_engine
    ok "Служба ${SERVICE_NAME} остановлена"
}

service_restart() {
    service_is_installed || { err "Служба не установлена"; return 1; }
    check_old_adapter_service || return 1
    as_root systemctl restart "$SERVICE_NAME"
    sleep 1
    if assert_service_active; then
        ok "Служба ${SERVICE_NAME} перезапущена"
    else
        err "Служба не запустилась. Смотрите: journalctl -u ${SERVICE_NAME} -n 50"
        return 1
    fi
}

service_status() {
    local strategy_name="—"
    if [[ -f "$CONF_FILE" ]]; then
        load_config || true
        strategy_name="${strategy:-—}"
    fi
    info "Служба: ${SERVICE_NAME}"
    if service_is_installed; then
        info "Unit-файл: ${SYSTEMD_UNIT_FILE}"
        info "Стратегия: ${strategy_name}"
        if have_cmd systemctl; then
            info "systemd: $(systemctl is-active "$SERVICE_NAME" 2>/dev/null || true) / $(systemctl is-enabled "$SERVICE_NAME" 2>/dev/null || true)"
        fi
    else
        info "Служба не установлена"
    fi
    if engine_running; then
        ok "nfqws2 запущен (PID $(cat "$PIDFILE" 2>/dev/null))"
    else
        warn "nfqws2 не запущен"
    fi
    load_youtube_ws_state
    load_game_filter_state
    info "Game Filter: ${GF_STATUS}; YouTube WS: ${YWS_MODE}; IPSet: $(ipset_mode)"
    info "Стратегии: ./service.sh strategy list"
}

# -----------------------------------------------------------------------------
# Тестирование стратегий
# -----------------------------------------------------------------------------

test_strategies() {
    local -a names=("$@")
    have_cmd systemctl >/dev/null 2>&1 || true

    if have_cmd systemctl && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        die "Служба ${SERVICE_NAME} активна. Остановите её перед тестами: ./service.sh service stop"
    fi
    check_old_adapter_service || return 1

    if [[ ${#names[@]} -eq 0 ]]; then
        die "Укажите стратегию или all"
    fi

    local -a targets=()
    local n
    for n in "${names[@]}"; do
        if [[ "$n" == "all" ]]; then
            mapfile -t targets < <(get_strategies)
            break
        fi
        local normalized
        normalized="$(normalize_strategy "$n")" || { err "Стратегия не найдена: $n"; return 1; }
        targets+=("$normalized")
    done

    as_root true || { err "Для тестов нужны права root"; return 1; }

    # Тестируем с теми же interface/firewall_backend, что и служба (из conf.env)
    local test_iface="any" test_backend="auto"
    if [[ -f "$CONF_FILE" ]]; then
        load_config "$CONF_FILE" || true
        test_iface="${interface:-any}"
        test_backend="${firewall_backend:-auto}"
    fi

    local best_name="" best_pass=-1 best_total=0
    local s pass total log_file
    info "Параметры как у службы: interface=${test_iface}, firewall_backend=${test_backend}"
    info "Стратегии, Lua, bin и lists читаются из репозитория и копируются в $RUNTIME_DIR:"
    info "nfqws2 сбрасывает привилегии и не может читать домашний каталог с правами 700."
    info "Копия создаётся заново перед каждой стратегией; путь меняется только на /tmp-префикс."
    for s in "${targets[@]}"; do
        echo
        info "========================================"
        info "Проверка стратегии: ${s}"

        log_file=""
        if [[ "${ZAPRET_TEST_VERBOSE:-0}" == "1" ]]; then
            unset ZAPRET_ENGINE_LOG
        else
            log_file="$(mktemp /tmp/zapret-test-nfqws2.XXXXXX)"
            ZAPRET_ENGINE_LOG="$log_file"
        fi

        if ! engine_start "$s" "$test_iface" "$test_backend"; then
            warn "Не удалось запустить ${s}"
            if [[ -n "$log_file" ]]; then
                tail -n 20 "$log_file" || true
            fi
            stop_engine
            [[ -n "$log_file" ]] && rm -f "$log_file"
            unset ZAPRET_ENGINE_LOG
            continue
        fi
        sleep 1.5

        local tmp_out
        tmp_out="$(mktemp /tmp/zapret-test.XXXXXX)" || die "mktemp failed"
        run_targets_check > "$tmp_out"
        pass="$TEST_PASS"; total="$TEST_TOTAL"
        cat "$tmp_out"
        rm -f "$tmp_out"

        [[ -n "$log_file" ]] && rm -f "$log_file"
        unset ZAPRET_ENGINE_LOG
        stop_engine
        info "Результат ${s}: ${pass}/${total}"
        if (( pass > best_pass )); then
            best_pass="$pass"; best_total="$total"; best_name="$s"
        fi
    done

    echo
    if [[ -n "$best_name" ]]; then
        ok "Лучшая стратегия: ${best_name} (${best_pass}/${best_total})"
        info "Установить её: ./service.sh service install '${best_name}'"
    else
        warn "Ни одна стратегия не была проверена"
    fi
}
