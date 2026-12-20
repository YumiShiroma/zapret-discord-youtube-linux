#!/usr/bin/env bash
# =============================================================================
# zapret-discord-youtube — Linux-порт (nfqws2 + nftables/iptables + systemd)
# Запуск без аргументов открывает интерактивное меню (аналог service.bat).
# =============================================================================

ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=linux/lib/common.sh
source "$ROOT_DIR/linux/lib/common.sh"
source "$ROOT_DIR/linux/lib/features.sh"
source "$ROOT_DIR/linux/lib/strategies.sh"
source "$ROOT_DIR/linux/lib/firewall.sh"
source "$ROOT_DIR/linux/lib/engine.sh"

show_usage() {
    cat <<'EOF'
zapret-discord-youtube (Linux-порт, zapret2/nfqws2)

Использование:
  ./service.sh                              Интерактивное меню (аналог service.bat)
  ./service.sh run [параметры]              Разовый запуск в текущем терминале
      -c, --config FILE                     Взять настройки из файла (по умолчанию conf.env)
      -s, --strategy NAME                   Стратегия (например: general (ALT).bat)
      -i, --interface IFACE                 Сетевой интерфейс (по умолчанию any)
      -fb, --firewall-backend B             auto | nftables | iptables
      --no-update-check                     Не проверять обновления при запуске
  ./service.sh kill                         Остановить nfqws2 и очистить файрвол
  ./service.sh daemon                       Внутренняя команда для systemd

  ./service.sh service install [STRATEGY]   Установить/переустановить systemd-службу
  ./service.sh service remove               Удалить службу
  ./service.sh service start|stop|restart|status

  ./service.sh config show|init|edit|set KEY VALUE
  ./service.sh strategy list
  ./service.sh strategy validate [NAME]     Проверка .bat через nfqws2 --dry-run
  ./service.sh game-filter status|disabled|all|tcp|udp|range tcp|udp|all VALUE
  ./service.sh youtube-ws status|disabled|ws-fake|ws-disorder|ws-disorder2
  ./service.sh ipset status|loaded|none|any|update
  ./service.sh hosts status|update
  ./service.sh updates status|check|toggle
  ./service.sh fakes list|replace TYPE NAME
  ./service.sh download-deps [--default] [-z VERSION] [-s FLOWSEAL_REF]
  ./service.sh diagnostics
  ./service.sh test [STRATEGY...|all]       Проверка стратегий по utils/targets.txt
  ./service.sh version
EOF
}

require_binary() {
    [[ -x "$NFQWS_BIN" ]] || die "nfqws2 не найден: $NFQWS_BIN. Выполните: ./service.sh download-deps --default"
}

select_strategy_interactive() {
    local prompt="${1:-Выберите стратегию}"
    local -a arr=()
    mapfile -t arr < <(get_strategies)
    [[ ${#arr[@]} -gt 0 ]] || { err "Стратегии (.bat) не найдены"; return 1; }

    local i choice normalized
    echo "$prompt:" >&2
    for ((i = 0; i < ${#arr[@]}; i++)); do
        printf '  %2d. %s\n' "$((i + 1))" "${arr[$i]}" >&2
    done
    printf '   0. Отмена\n' >&2
    while true; do
        read -r -p "Номер или имя стратегии (0 — отмена): " choice || return 1
        [[ "$choice" == "0" ]] && return 1
        [[ -z "$choice" ]] && continue
        if [[ "$choice" =~ ^[0-9]+$ ]]; then
            if (( choice >= 1 && choice <= ${#arr[@]} )); then
                printf '%s' "${arr[$((choice - 1))]}"
                return 0
            fi
        else
            if normalized="$(normalize_strategy "$choice")"; then
                printf '%s' "$normalized"
                return 0
            fi
        fi
        warn "Неверный выбор: $choice" >&2
    done
}

# -----------------------------------------------------------------------------
# Команды
# -----------------------------------------------------------------------------

cmd_run() {
    local use_config="" use_strategy="" use_interface="" use_backend="" no_update=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -c|--config)   use_config="$2"; shift 2 ;;
            -s|--strategy) use_strategy="$2"; shift 2 ;;
            -i|--interface) use_interface="$2"; shift 2 ;;
            -fb|--firewall-backend) use_backend="$2"; shift 2 ;;
            --no-update-check) no_update=1; shift ;;
            -h|--help) show_usage; return 0 ;;
            *) die "Неизвестный параметр run: $1" ;;
        esac
    done

    require_binary

    local conf_used=""
    if [[ -n "$use_config" ]]; then
        [[ -f "$use_config" ]] || die "Конфиг не найден: $use_config"
        load_config "$use_config"
        conf_used="$use_config"
    elif [[ -f "$CONF_FILE" ]]; then
        load_config "$CONF_FILE"
        conf_used="$CONF_FILE"
    fi

    local chose_strategy="$use_strategy"
    if [[ -z "$chose_strategy" ]]; then
        chose_strategy="${strategy:-}"
    fi
    local normalized
    if [[ -n "$chose_strategy" ]]; then
        normalized="$(normalize_strategy "$chose_strategy")" || die "Стратегия не найдена: $chose_strategy"
    else
        normalized="$(select_strategy_interactive)" || return 1
    fi

    local iface="${use_interface:-${interface:-any}}"
    local backend="${use_backend:-${firewall_backend:-auto}}"

    if have_cmd systemctl && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        die "Служба ${SERVICE_NAME} активна. Для разового запуска сначала остановите её: ./service.sh service stop"
    fi

    if [[ "$no_update" -eq 0 ]]; then
        maybe_check_updates
    fi

    info "Конфигурация: strategy=${normalized} interface=${iface} backend=${backend}${conf_used:+ (${conf_used})}"
    run_foreground "$normalized" "$iface" "$backend"
}

cmd_config() {
    local sub="${1:-show}"
    shift || true
    case "$sub" in
        show)
            if [[ -f "$CONF_FILE" ]]; then
                load_config "$CONF_FILE"
                info "Файл: $CONF_FILE"
                info "strategy=${strategy:-}"
                info "interface=${interface:-any}"
                info "firewall_backend=${firewall_backend:-auto}"
            else
                warn "Файл $CONF_FILE ещё не создан."
                info "Значения по умолчанию: interface=any, firewall_backend=auto, strategy=<не задана>"
            fi
            ;;
        init)
            if [[ -f "$CONF_FILE" ]]; then
                warn "Файл $CONF_FILE уже существует"
            fi
            local chosen="${1:-}"
            if [[ -z "$chosen" ]]; then
                chosen="$(select_strategy_interactive || true)"
            fi
            [[ -n "$chosen" ]] || die "Стратегия не выбрана"
            local normalized
            normalized="$(normalize_strategy "$chosen")" || die "Стратегия не найдена: $chosen"
            [[ -f "$CONF_FILE" ]] && load_config "$CONF_FILE" || true
            interface="${interface:-any}"
            firewall_backend="${firewall_backend:-auto}"
            strategy="$normalized"
            save_config
            ok "Создан $CONF_FILE (strategy=${strategy})"
            ;;
        set)
            local key="${1:-}" value="${2:-}"
            [[ -n "$key" ]] || die "Использование: service.sh config set KEY VALUE"
            [[ -f "$CONF_FILE" ]] && load_config "$CONF_FILE" || true
            interface="${interface:-any}"
            firewall_backend="${firewall_backend:-auto}"
            strategy="${strategy:-}"
            case "$key" in
                strategy)
                    local normalized
                    normalized="$(normalize_strategy "$value")" || die "Стратегия не найдена: $value"
                    strategy="$normalized"
                    ;;
                interface)
                    [[ -n "$value" ]] || die "Пустой интерфейс"
                    interface="$value"
                    ;;
                firewall_backend)
                    case "$value" in auto|nftables|iptables) firewall_backend="$value" ;; *) die "firewall_backend: auto|nftables|iptables" ;; esac
                    ;;
                *) die "Неизвестный ключ конфигурации: $key (interface|firewall_backend|strategy)" ;;
            esac
            save_config
            ok "Сохранено: ${key}=${value}"
            if [[ -f "$SYSTEMD_UNIT_FILE" ]]; then
                warn "Перезапустите службу, чтобы применить изменения: ./service.sh service restart"
            fi
            ;;
        edit)
            [[ -f "$CONF_FILE" ]] || cmd_config init
            "${EDITOR:-nano}" "$CONF_FILE"
            ;;
        *)
            die "Неизвестная подкоманда config: $sub"
            ;;
    esac
}

cmd_service() {
    local sub="${1:-status}"
    shift || true
    case "$sub" in
        install) service_install "$@" ;;
        remove)  service_remove ;;
        start)   service_start ;;
        stop)    service_stop ;;
        restart) service_restart ;;
        status)  service_status ;;
        *) die "Использование: service.sh service install|remove|start|stop|restart|status" ;;
    esac
}

cmd_strategy() {
    local sub="${1:-list}"
    shift || true
    case "$sub" in
        list)
            info "Доступные стратегии:"
            get_strategies
            ;;
        validate)
            require_binary
            validate_strategies "${1:-}"
            ;;
        use)
            cmd_config set strategy "${1:?Укажите стратегию}"
            ;;
        *) die "Использование: service.sh strategy list|validate [NAME]|use NAME" ;;
    esac
}

cmd_game_filter() {
    local sub="${1:-status}"
    shift || true
    load_game_filter_state
    case "$sub" in
        status)
            info "Game Filter: ${GF_STATUS}"
            info "TCP: ${GF_TCP_RANGE}, UDP: ${GF_UDP_RANGE}"
            ;;
        disabled|all|tcp|udp)
            set_game_filter_mode "$sub"
            load_game_filter_state
            ok "Game Filter: ${GF_STATUS} (TCP=${GF_TCP_RANGE}, UDP=${GF_UDP_RANGE})"
            warn "Перезапустите стратегию/службу, чтобы применить изменения."
            ;;
        range)
            local proto="${1:-}" value="${2:-}"
            set_game_filter_range "$proto" "$value"
            load_game_filter_state
            ok "Диапазоны обновлены: TCP=${GF_TCP_RANGE}, UDP=${GF_UDP_RANGE}"
            ;;
        menu)
            game_filter_menu
            ;;
        *) die "Использование: service.sh game-filter status|disabled|all|tcp|udp|range tcp|udp|all VALUE|menu" ;;
    esac
}

cmd_youtube_ws() {
    local sub="${1:-status}"
    shift || true
    load_youtube_ws_state
    case "$sub" in
        status)
            info "YouTube WS: ${YWS_MODE}"
            ;;
        disabled|ws-fake|ws-disorder|ws-disorder2)
            save_youtube_ws_mode "$sub"
            ok "YouTube WS: ${YWS_MODE}"
            warn "Перезапустите стратегию/службу, чтобы применить изменения."
            ;;
        menu) youtube_ws_menu ;;
        *) die "Использование: service.sh youtube-ws status|disabled|ws-fake|ws-disorder|ws-disorder2|menu" ;;
    esac
}

ipset_menu() {
    while true; do
        clear 2>/dev/null || true
        local current
        current="$(ipset_mode)"
        info "IPSet Filter (сейчас: ${current})"
        info "  loaded — IP проверяются по lists/ipset-all.txt"
        info "  none   — IP-фильтр отключён (только домены)"
        info "  any    — фильтровать любой IP (осторожно)"
        echo
        info "  1. loaded"
        info "  2. none"
        info "  3. any"
        info "  4. Обновить список IPSet"
        info "  0. Назад"
        read -r -p "Выбор: " choice || return 0
        case "$choice" in
            1) set_ipset_mode loaded; ok "Режим IPSet: $(ipset_mode)"; warn "Перезапустите zapret/service"; pause_enter ;;
            2) set_ipset_mode none; ok "Режим IPSet: $(ipset_mode)"; warn "Перезапустите zapret/service"; pause_enter ;;
            3) set_ipset_mode any; ok "Режим IPSet: $(ipset_mode)"; warn "Перезапустите zapret/service"; pause_enter ;;
            4) update_ipset_list || true; pause_enter ;;
            0) return 0 ;;
        esac
    done
}

cmd_ipset() {
    local sub="${1:-status}"
    shift || true
    case "$sub" in
        status) info "IPSet режим: $(ipset_mode)" ;;
        loaded|none|any)
            set_ipset_mode "$sub"
            ok "IPSet режим: $(ipset_mode)"
            warn "Перезапустите стратегию/службу, чтобы применить изменения."
            ;;
        update) update_ipset_list ;;
        menu) ipset_menu ;;
        *) die "Использование: service.sh ipset status|loaded|none|any|update|menu" ;;
    esac
}

cmd_hosts() {
    local sub="${1:-status}"
    case "$sub" in
        status) hosts_status ;;
        update) hosts_update ;;
        *) die "Использование: service.sh hosts status|update" ;;
    esac
}

cmd_updates() {
    local sub="${1:-status}"
    case "$sub" in
        status)
            if updates_enabled; then ok "Авто-проверка обновлений: включена"; else info "Авто-проверка обновлений: отключена"; fi
            ;;
        check) check_for_updates ;;
        toggle) toggle_updates_check ;;
        *) die "Использование: service.sh updates status|check|toggle" ;;
    esac
}

cmd_fakes() {
    local sub="${1:-list}"
    shift || true
    case "$sub" in
        list)
            info "Доступные фейки (bin/*.bin):"
            list_fake_files
            info "Текущие активные: Discord=$(current_active_fake_name "$BIN_DIR/ACTIVE_DISCORD_UDP.bin"), Game=$(current_active_fake_name "$BIN_DIR/ACTIVE_GAME_UDP.bin")"
            ;;
        replace)
            replace_active_fake "${1:-}" "${2:-}"
            ;;
        menu) replace_fakes_menu ;;
        *) die "Использование: service.sh fakes list|replace TYPE NAME|menu" ;;
    esac
}

deps_menu() {
    while true; do
        clear 2>/dev/null || true
        info "=== Управление зависимостями ==="
        info "  nfqws2: $([[ -x "$NFQWS_BIN" ]] && "$NFQWS_BIN" --version 2>&1 | head -n1 || echo 'не установлен')"
        info "  Версия стратегий: $(local_version)"
        echo
        info "  1. Скачать рекомендованный nfqws2 (${ZAPRET_DEFAULT_VERSION})"
        info "  2. Скачать последний nfqws2 (latest)"
        info "  3. Обновить стратегии/Lua из Flowseal (main)"
        info "  4. Указать версию/тег вручную"
        info "  0. Назад"
        read -r -p "Выбор: " choice || return 0
        case "$choice" in
            1) download_nfqws2 "$ZAPRET_DEFAULT_VERSION" || true; pause_enter ;;
            2) download_nfqws2 latest || true; pause_enter ;;
            3) download_strategies main || true; pause_enter ;;
            4)
                info "  1. nfqws2 (тег zapret2, например v1.0.9 или latest)"
                info "  2. Стратегии Flowseal (ветка/тег/коммит, например main или 2.0.0)"
                read -r -p "Что обновить (1/2): " what || continue
                read -r -p "Версия/ref: " ref || continue
                if [[ "$what" == "1" ]]; then download_nfqws2 "$ref" || true; else download_strategies "$ref" || true; fi
                pause_enter
                ;;
            0) return 0 ;;
        esac
    done
}

cmd_download_deps() {
    local do_default=0 zapret_ver="" strat_ref=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --default|-d) do_default=1; shift ;;
            -z|--zapret-version) zapret_ver="$2"; shift 2 ;;
            -s|--strat-version) strat_ref="$2"; shift 2 ;;
            -h|--help) show_usage; return 0 ;;
            *) die "Неизвестный параметр download-deps: $1" ;;
        esac
    done

    if [[ "$do_default" -eq 1 ]]; then
        download_nfqws2 "$ZAPRET_DEFAULT_VERSION"
        ensure_user_lists
        ok "Готово. Стратегий доступно: $(get_strategies | wc -l)"
    elif [[ -n "$zapret_ver" || -n "$strat_ref" ]]; then
        [[ -n "$zapret_ver" ]] && download_nfqws2 "$zapret_ver"
        [[ -n "$strat_ref" ]] && download_strategies "$strat_ref"
    else
        deps_menu
    fi
}

cmd_test() {
    require_binary
    if [[ $# -eq 0 ]]; then
        local current=""
        if [[ -f "$CONF_FILE" ]]; then
            load_config "$CONF_FILE" || true
            current="${strategy:-}"
        fi
        info "Тестирование стратегий (потребуются права root)."
        info "  1. Проверить стратегию из conf.env${current:+ (${current})}"
        info "  2. Выбрать стратегию"
        info "  3. Проверить все стратегии (долго!)"
        info "  0. Назад"
        read -r -p "Выбор: " choice || return 0
        case "$choice" in
            1) [[ -n "$current" ]] || die "В conf.env не задана стратегия"; test_strategies "$current" ;;
            2) local chosen; chosen="$(select_strategy_interactive)" || return 1; test_strategies "$chosen" ;;
            3) test_strategies all ;;
            0) return 0 ;;
            *) die "Неверный выбор" ;;
        esac
    else
        test_strategies "$@"
    fi
}

cmd_version() {
    info "zapret-discord-youtube (Linux-порт): $(local_version)"
    if [[ -x "$NFQWS_BIN" ]]; then
        info "nfqws2: $("$NFQWS_BIN" --version 2>&1 | head -n1)"
    else
        info "nfqws2: не установлен"
    fi
}

# -----------------------------------------------------------------------------
# Интерактивное меню
# -----------------------------------------------------------------------------

menu_install_service() {
    local chosen
    chosen="$(select_strategy_interactive "Выберите стратегию для службы")" || return 0
    service_install "$chosen" || true
    pause_enter
}

menu_run_once() {
    require_binary
    local chosen=""
    if [[ -f "$CONF_FILE" ]]; then
        load_config "$CONF_FILE" || true
        chosen="${strategy:-}"
    fi
    local use_config_choice=""
    info "Запуск zapret (Ctrl+C для остановки)."
    if [[ -n "$chosen" ]]; then
        info "  1. Использовать стратегию из conf.env: ${chosen}"
        info "  2. Выбрать другую стратегию"
        read -r -p "Выбор [1]: " use_config_choice || return 0
        if [[ "$use_config_choice" == "2" ]]; then
            chosen="$(select_strategy_interactive)" || return 0
        fi
    else
        chosen="$(select_strategy_interactive)" || return 0
    fi
    local iface="${interface:-any}"
    local backend="${firewall_backend:-auto}"
    run_foreground "$chosen" "$iface" "$backend" || true
    pause_enter
}

interactive_menu() {
    while true; do
        if [[ -t 1 ]]; then clear; fi
        load_config "$CONF_FILE" 2>/dev/null || true
        load_game_filter_state
        load_youtube_ws_state
        local current_strategy="${strategy:-<не выбрана>}"
        local svc_state="не установлена"
        if service_is_installed; then
            if have_cmd systemctl && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
                svc_state="активна"
            else
                svc_state="установлена, не активна"
            fi
        fi
        local upd_state="off"
        updates_enabled && upd_state="on"

        info "zapret-discord-youtube — Linux-порт ($(local_version))"
        info "Стратегия: ${current_strategy}"
        info "Служба: ${svc_state} | GameFilter: ${GF_STATUS} | IPSet: $(ipset_mode)"
        info "YouTube WS: ${YWS_MODE} | Авто-обновления: ${upd_state}"
        info "----------------------------------------"
        info "  :: СЛУЖБА"
        info "    1. Установить/переустановить службу"
        info "    2. Удалить службу"
        info "    3. Проверить статус"
        info "  :: НАСТРОЙКИ"
        info "    4. Game Filter"
        info "    5. IPSet Filter"
        info "    6. Авто-проверка обновлений"
        info "    7. YouTube WS"
        info "    8. Заменить активные фейки"
        info "    9. Выбрать стратегию (conf.env)"
        info "  :: ОБНОВЛЕНИЯ"
        info "   10. Обновить список IPSet"
        info "   11. Обновить hosts"
        info "   12. Проверить обновления"
        info "   13. Обновить зависимости (nfqws2/стратегии)"
        info "  :: ИНСТРУМЕНТЫ"
        info "   14. Диагностика"
        info "   15. Тесты стратегий"
        info "   16. Разовый запуск (foreground)"
        info "    0. Выход"
        echo
        read -r -p "Выберите действие (0-16): " choice || return 0
        case "$choice" in
            1) menu_install_service ;;
            2) service_remove || true; pause_enter ;;
            3) service_status; pause_enter ;;
            4) game_filter_menu ;;
            5) ipset_menu ;;
            6) toggle_updates_check; pause_enter ;;
            7) youtube_ws_menu ;;
            8) replace_fakes_menu ;;
            9)
                local chosen
                chosen="$(select_strategy_interactive "Выберите стратегию")" || continue
                cmd_config set strategy "$chosen"
                pause_enter
                ;;
            10) update_ipset_list || true; pause_enter ;;
            11) hosts_update || true; pause_enter ;;
            12) check_for_updates; pause_enter ;;
            13) deps_menu ;;
            14) diagnostics; pause_enter ;;
            15) cmd_test; pause_enter ;;
            16) menu_run_once ;;
            0) return 0 ;;
            *) continue ;;
        esac
    done
}

# -----------------------------------------------------------------------------
# Точка входа
# -----------------------------------------------------------------------------

check_linux_platform

case "${1:-menu}" in
    menu|"") interactive_menu ;;
    run) shift; check_base_dependencies; cmd_run "$@" ;;
    daemon) check_base_dependencies; daemon_main ;;
    kill) check_base_dependencies; kill_command ;;
    service) shift; check_base_dependencies; cmd_service "$@" ;;
    config) shift; cmd_config "$@" ;;
    strategy) shift; cmd_strategy "$@" ;;
    game-filter) shift; cmd_game_filter "$@" ;;
    youtube-ws) shift; cmd_youtube_ws "$@" ;;
    ipset) shift; cmd_ipset "$@" ;;
    hosts) shift; cmd_hosts "$@" ;;
    updates) shift; cmd_updates "$@" ;;
    fakes) shift; cmd_fakes "$@" ;;
    download-deps) shift; check_base_dependencies; cmd_download_deps "$@" ;;
    diagnostics) check_base_dependencies; diagnostics ;;
    test) shift; check_base_dependencies; cmd_test "$@" ;;
    version) cmd_version ;;
    -h|--help|help) show_usage ;;
    *) # допускаем сокращённый вызов: ./service.sh strategy ...; иначе ошибка
        err "Неизвестная команда: $1"
        echo
        show_usage
        exit 1
        ;;
esac
