#!/usr/bin/env bash
# =============================================================================
# Файрвол: nftables (основной) и iptables (резервный)
# Отправляет первые пакеты нужных портов в NFQUEUE, помеченные nfqws2
# пакеты (fwmark) не перехватываются.
# =============================================================================

[[ -n "${_ZAPRET_LINUX_FIREWALL_LOADED:-}" ]] && return 0
_ZAPRET_LINUX_FIREWALL_LOADED=1

detect_firewall_backend() {
    local requested="${1:-${FIREWALL_BACKEND:-auto}}"
    case "$requested" in
        nftables)
            have_cmd nft || { err "nftables запрошен, но команда nft не найдена"; return 1; }
            FIREWALL_BACKEND_RESOLVED="nftables"
            ;;
        iptables)
            have_cmd iptables || { err "iptables запрошен, но команда iptables не найдена"; return 1; }
            FIREWALL_BACKEND_RESOLVED="iptables"
            ;;
        auto|"")
            if have_cmd nft; then
                FIREWALL_BACKEND_RESOLVED="nftables"
            elif have_cmd iptables; then
                FIREWALL_BACKEND_RESOLVED="iptables"
            else
                err "Не найден ни nft, ни iptables"
                return 1
            fi
            ;;
        *)
            err "Неизвестный backend файрвола: $requested (auto|nftables|iptables)"
            return 1
            ;;
    esac
    return 0
}

# -----------------------------------------------------------------------------
# nftables
# -----------------------------------------------------------------------------

nft_table_exists() {
    as_root nft list table inet "$NFT_TABLE" >/dev/null 2>&1
}

nft_apply() {
    local tcp_ports="$1" udp_ports="$2" iface="${3:-any}"
    local tcp_set="${tcp_ports//,/, }"
    local udp_set="${udp_ports//,/, }"

    local post_if pre_if
    if [[ "$iface" == "any" || -z "$iface" ]]; then
        post_if='oifname != "lo"'
        pre_if='iifname != "lo"'
    else
        post_if="oifname \"${iface}\""
        pre_if="iifname \"${iface}\""
    fi

    local script=""
    script+="table inet ${NFT_TABLE} {\n"
    script+="    chain ${NFT_CHAIN_POST} {\n"
    script+="        type filter hook postrouting priority mangle; policy accept;\n"
    if [[ -n "$tcp_ports" ]]; then
        script+="        ${post_if} meta mark and ${FWMARK} == 0 tcp dport { ${tcp_set} } ct original packets 1-20 queue num ${QUEUE_NUM} bypass comment \"zapret\"\n"
    fi
    if [[ -n "$udp_ports" ]]; then
        script+="        ${post_if} meta mark and ${FWMARK} == 0 udp dport { ${udp_set} } ct original packets 1-8 queue num ${QUEUE_NUM} bypass comment \"zapret\"\n"
    fi
    script+="    }\n"
    script+="    chain ${NFT_CHAIN_PRE} {\n"
    script+="        type filter hook prerouting priority filter; policy accept;\n"
    if [[ -n "$tcp_ports" ]]; then
        script+="        ${pre_if} meta mark and ${FWMARK} == 0 tcp sport { ${tcp_set} } ct reply packets 1-10 queue num ${QUEUE_NUM} bypass comment \"zapret\"\n"
    fi
    if [[ -n "$udp_ports" ]]; then
        script+="        ${pre_if} meta mark and ${FWMARK} == 0 udp sport { ${udp_set} } ct reply packets 1-5 queue num ${QUEUE_NUM} bypass comment \"zapret\"\n"
    fi
    script+="    }\n"
    script+="}\n"

    if nft_table_exists; then
        as_root nft delete table inet "$NFT_TABLE" || return 1
    fi
    printf '%b' "$script" | as_root nft -f -
}

nft_clear() {
    if nft_table_exists; then
        as_root nft delete table inet "$NFT_TABLE" 2>/dev/null || true
    fi
}

# -----------------------------------------------------------------------------
# iptables
# -----------------------------------------------------------------------------

ipt_ports() {
    # iptables multiport использует ':' для диапазонов
    local list="$1"
    printf '%s' "${list//-/:}"
}

iptables_apply() {
    local tcp_ports="$1" udp_ports="$2" iface="${3:-any}"
    local tcp_set udp_set
    tcp_set="$(ipt_ports "$tcp_ports")"
    udp_set="$(ipt_ports "$udp_ports")"

    local out_if in_if
    if [[ "$iface" == "any" || -z "$iface" ]]; then
        out_if="! -o lo"
        in_if="! -i lo"
    else
        out_if="-o ${iface}"
        in_if="-i ${iface}"
    fi

    # Чистим возможные старые правила/цепочки
    while as_root iptables -t mangle -D POSTROUTING -j "$IPT_CHAIN_POST" 2>/dev/null; do :; done
    while as_root iptables -t mangle -D PREROUTING -j "$IPT_CHAIN_PRE" 2>/dev/null; do :; done
    as_root iptables -t mangle -F "$IPT_CHAIN_POST" 2>/dev/null || true
    as_root iptables -t mangle -X "$IPT_CHAIN_POST" 2>/dev/null || true
    as_root iptables -t mangle -F "$IPT_CHAIN_PRE" 2>/dev/null || true
    as_root iptables -t mangle -X "$IPT_CHAIN_PRE" 2>/dev/null || true

    as_root iptables -t mangle -N "$IPT_CHAIN_POST" || return 1
    as_root iptables -t mangle -N "$IPT_CHAIN_PRE" || return 1
    as_root iptables -t mangle -A POSTROUTING -j "$IPT_CHAIN_POST" || return 1
    as_root iptables -t mangle -A PREROUTING -j "$IPT_CHAIN_PRE" || return 1

    if [[ -n "$tcp_set" ]]; then
        as_root iptables -t mangle -A "$IPT_CHAIN_POST" $out_if \
            -m mark --mark "0x0/0x40000000" -p tcp \
            -m multiport --dports "$tcp_set" \
            -m connbytes --connbytes 1:20 --connbytes-dir original --connbytes-mode packets \
            -j NFQUEUE --queue-num "$QUEUE_NUM" --queue-bypass || return 1
        as_root iptables -t mangle -A "$IPT_CHAIN_PRE" $in_if \
            -p tcp -m multiport --sports "$tcp_set" \
            -m connbytes --connbytes 1:10 --connbytes-dir reply --connbytes-mode packets \
            -j NFQUEUE --queue-num "$QUEUE_NUM" --queue-bypass || return 1
    fi
    if [[ -n "$udp_set" ]]; then
        as_root iptables -t mangle -A "$IPT_CHAIN_POST" $out_if \
            -m mark --mark "0x0/0x40000000" -p udp \
            -m multiport --dports "$udp_set" \
            -m connbytes --connbytes 1:8 --connbytes-dir original --connbytes-mode packets \
            -j NFQUEUE --queue-num "$QUEUE_NUM" --queue-bypass || return 1
        as_root iptables -t mangle -A "$IPT_CHAIN_PRE" $in_if \
            -p udp -m multiport --sports "$udp_set" \
            -m connbytes --connbytes 1:5 --connbytes-dir reply --connbytes-mode packets \
            -j NFQUEUE --queue-num "$QUEUE_NUM" --queue-bypass || return 1
    fi
    return 0
}

iptables_clear() {
    if ! have_cmd iptables; then
        return 0
    fi
    while as_root iptables -t mangle -D POSTROUTING -j "$IPT_CHAIN_POST" 2>/dev/null; do :; done
    while as_root iptables -t mangle -D PREROUTING -j "$IPT_CHAIN_PRE" 2>/dev/null; do :; done
    as_root iptables -t mangle -F "$IPT_CHAIN_POST" 2>/dev/null || true
    as_root iptables -t mangle -X "$IPT_CHAIN_POST" 2>/dev/null || true
    as_root iptables -t mangle -F "$IPT_CHAIN_PRE" 2>/dev/null || true
    as_root iptables -t mangle -X "$IPT_CHAIN_PRE" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# Общий интерфейс
# -----------------------------------------------------------------------------

firewall_apply() {
    local tcp_ports="$1" udp_ports="$2" iface="${3:-any}" backend="${4:-${FIREWALL_BACKEND:-auto}}"
    detect_firewall_backend "$backend" || return 1
    case "$FIREWALL_BACKEND_RESOLVED" in
        nftables) nft_apply "$tcp_ports" "$udp_ports" "$iface" ;;
        iptables) iptables_apply "$tcp_ports" "$udp_ports" "$iface" ;;
    esac
}

firewall_clear() {
    local backend="${1:-${FIREWALL_BACKEND:-auto}}"
    if [[ "$backend" == "auto" || -z "$backend" ]]; then
        # При остановке безопасно чистим обе реализации: таблица/цепочки наши.
        have_cmd nft && nft_clear
        have_cmd iptables && iptables_clear
        return 0
    fi
    if ! detect_firewall_backend "$backend"; then
        have_cmd nft && nft_clear
        have_cmd iptables && iptables_clear
        return 0
    fi
    case "$FIREWALL_BACKEND_RESOLVED" in
        nftables) nft_clear ;;
        iptables) iptables_clear ;;
    esac
}
