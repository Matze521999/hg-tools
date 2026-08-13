#!/usr/bin/env bash
#
# Erstellt den nächsten OpenVPN-Road-Warrior-Tunnel auf Basis vorhandener
# Konfigurationen. Unvollständige oder abweichend formatierte .conf-Dateien
# werden nicht mehr ungeprüft als Vorlage verwendet, sondern mit einer Warnung
# übersprungen.
#
# Aufruf:
#   openvpn-create-next-roadwarrior.sh [--dry-run|-n] [NAME]
#
# Die Pfade können bei Bedarf über Umgebungsvariablen überschrieben werden:
#   OPENVPN_DIR=/etc/openvpn
#   CLIENT_DIR=/home/pchfw
#   STD_FILE=/etc/pch-router-vpnstandardwerte
#   CLIENT_OWNER=pchfw
#   VPN_PREFIX=192.168.200   # optional; wird sonst aus der Vorlage erkannt

set -Eeuo pipefail
umask 077

OPENVPN_DIR="${OPENVPN_DIR:-/etc/openvpn}"
CLIENT_DIR="${CLIENT_DIR:-/home/pchfw}"
STD_FILE="${STD_FILE:-/etc/pch-router-vpnstandardwerte}"
CLIENT_OWNER="${CLIENT_OWNER:-pchfw}"
DEFAULT_VPN_PREFIX="192.168.200"
VPN_PREFIX_OVERRIDE="${VPN_PREFIX:-}"
VPN_PREFIX="$VPN_PREFIX_OVERRIDE"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    GREEN=$'\e[32m'
    YELLOW=$'\e[33m'
    RED=$'\e[31m'
    NC=$'\e[0m'
else
    GREEN=""
    YELLOW=""
    RED=""
    NC=""
fi

DRY_RUN=0
NEW_NAME=""
NEW_CONF=""
NEW_KEY=""

info() {
    printf '%s\n' "$*"
}

section() {
    local title="$1"

    info
    printf '%s==================================================================%s\n' "$YELLOW" "$NC"
    printf '%s  %s%s\n' "$YELLOW" "$title" "$NC"
    printf '%s==================================================================%s\n' "$YELLOW" "$NC"
}

subsection() {
    local title="$1"

    info
    printf '%s--- %s ---%s\n' "$YELLOW" "$title" "$NC"
}

warn() {
    printf '%sWarnung:%s %s\n' "$YELLOW" "$NC" "$*" >&2
}

die() {
    printf '%sFehler:%s %s\n' "$RED" "$NC" "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Verwendung:
  openvpn-create-next-roadwarrior.sh [--dry-run|-n] [NAME]

Optionen:
  -n, --dry-run  Nur prüfen und geplante Änderungen anzeigen
  -h, --help     Diese Hilfe anzeigen
EOF
}

is_uint() {
    [[ "${1:-}" =~ ^[0-9]+$ ]]
}

is_port() {
    local value="${1:-}"
    is_uint "$value" && (( 10#$value >= 1 && 10#$value <= 65535 ))
}

is_ipv4() {
    local value="${1:-}"
    local a="" b="" c="" d="" extra=""
    local octet=""

    IFS=. read -r a b c d extra <<< "$value"
    [[ -n "$a" && -n "$b" && -n "$c" && -n "$d" && -z "$extra" ]] || return 1

    for octet in "$a" "$b" "$c" "$d"; do
        is_uint "$octet" || return 1
        (( 10#$octet <= 255 )) || return 1
    done
}

ipv4_to_int() {
    local value="$1"
    local a b c d

    is_ipv4 "$value" || return 1
    IFS=. read -r a b c d <<< "$value"
    printf '%u\n' "$(( (10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d ))"
}

is_netmask() {
    local mask="${1:-}"
    local mask_int inverse

    mask_int="$(ipv4_to_int "$mask")" || return 1
    inverse=$(( (~mask_int) & 0xFFFFFFFF ))
    (( (inverse & (inverse + 1)) == 0 ))
}

is_single_token() {
    local value="${1:-}"
    [[ -n "$value" && "$value" != *[$' \t\r\n']* ]]
}

is_valid_name() {
    local value="${1:-}"
    [[ "$value" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ && "$value" != "." && "$value" != ".." ]]
}

same_slash30() {
    local ip1="$1" ip2="$2"
    local prefix1 prefix2 octet1 octet2

    is_ipv4 "$ip1" && is_ipv4 "$ip2" || return 1
    prefix1="${ip1%.*}"
    prefix2="${ip2%.*}"
    octet1="${ip1##*.}"
    octet2="${ip2##*.}"

    [[ "$prefix1" == "$prefix2" ]] || return 1
    (( (10#$octet1 / 4) == (10#$octet2 / 4) ))
}

# Gibt die Argumente der ersten aktiven Direktive ohne Inline-Kommentar aus.
# Leerzeichen, Tabs, CRLF, # Kommentare und ; Kommentare werden toleriert.
get_directive_fields() {
    local file="$1" directive="$2"

    awk -v wanted="$directive" '
        {
            sub(/\r$/, "", $0)
            line = $0
            sub(/^[[:space:]]+/, "", line)

            if (line == "" || line ~ /^[#;]/) {
                next
            }

            count = split(line, field, /[[:space:]]+/)
            if (field[1] != wanted) {
                next
            }

            output = ""
            for (i = 2; i <= count; i++) {
                if (field[i] ~ /^[#;]/) {
                    break
                }
                output = output (output == "" ? "" : " ") field[i]
            }

            print output
            exit
        }
    ' "$file"
}

# Gibt die Argumente aller aktiven Vorkommen einer Direktive aus.
get_all_directive_fields() {
    local file="$1" directive="$2"

    awk -v wanted="$directive" '
        {
            sub(/\r$/, "", $0)
            line = $0
            sub(/^[[:space:]]+/, "", line)

            if (line == "" || line ~ /^[#;]/) {
                next
            }

            count = split(line, field, /[[:space:]]+/)
            if (field[1] != wanted) {
                next
            }

            output = ""
            for (i = 2; i <= count; i++) {
                if (field[i] ~ /^[#;]/) {
                    break
                }
                output = output (output == "" ? "" : " ") field[i]
            }

            print output
        }
    ' "$file"
}

get_dhcp_option() {
    local file="$1" option="$2"

    awk -v wanted="$option" '
        {
            sub(/\r$/, "", $0)
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (line == "" || line ~ /^[#;]/) {
                next
            }

            count = split(line, field, /[[:space:]]+/)
            if (field[1] == "dhcp-option" && field[2] == wanted && count >= 3) {
                print field[3]
                exit
            }
        }
    ' "$file"
}

has_active_directive() {
    local file="$1" directive="$2"

    awk -v wanted="$directive" '
        {
            sub(/\r$/, "", $0)
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (line == "" || line ~ /^[#;]/) {
                next
            }
            split(line, field, /[[:space:]]+/)
            if (field[1] == wanted) {
                found = 1
                exit
            }
        }
        END { exit(found ? 0 : 1) }
    ' "$file"
}

read_conf_port() {
    local file="$1"
    local fields="" port="" extra=""

    fields="$(get_directive_fields "$file" port)"
    [[ -n "$fields" ]] || return 1
    read -r port extra <<< "$fields"
    [[ -z "$extra" ]] && is_port "$port" || return 1
    printf '%s\n' "$port"
}

read_conf_ifconfig() {
    local file="$1"
    local fields="" ip1="" ip2="" extra=""

    fields="$(get_directive_fields "$file" ifconfig)"
    [[ -n "$fields" ]] || return 1
    read -r ip1 ip2 extra <<< "$fields"
    [[ -n "$ip1" && -n "$ip2" && -z "$extra" ]] || return 1
    is_ipv4 "$ip1" && is_ipv4 "$ip2" && [[ "$ip1" != "$ip2" ]] || return 1
    printf '%s %s\n' "$ip1" "$ip2"
}

runtime_openvpn_ports() {
    if command -v ss >/dev/null 2>&1; then
        ss -H -lntup 2>/dev/null | awk '
            tolower($0) ~ /openvpn/ {
                for (i = 1; i <= NF; i++) {
                    value = $i
                    if (value ~ /:[0-9]+$/) {
                        sub(/^.*:/, "", value)
                        print value
                        break
                    }
                }
            }
        '
    elif command -v netstat >/dev/null 2>&1; then
        netstat -tulpen 2>/dev/null | awk '
            tolower($0) ~ /openvpn/ {
                value = $4
                sub(/^.*:/, "", value)
                if (value ~ /^[0-9]+$/) {
                    print value
                }
            }
        '
    fi
}

ask_value() {
    local target_var="$1" prompt="$2" default_value="$3" validator="$4" description="$5"
    local input="" value=""

    while true; do
        if [[ -n "$default_value" ]]; then
            IFS= read -r -p "${prompt} [${default_value}]: " input || die "Eingabe abgebrochen."
            value="${input:-$default_value}"
        else
            IFS= read -r -p "${prompt}: " input || die "Eingabe abgebrochen."
            value="$input"
        fi

        if "$validator" "$value"; then
            printf -v "$target_var" '%s' "$value"
            return 0
        fi

        warn "Ungültige Eingabe für ${description}: '${value}'"
    done
}

ask_yes_no() {
    local prompt="$1" answer=""

    while true; do
        if ! IFS= read -r -p "${prompt} (j/n): " answer; then
            warn "Keine Eingabe erhalten; verwende 'nein'."
            return 1
        fi

        case "$answer" in
            [JjYy]) return 0 ;;
            [Nn])   return 1 ;;
            *)      warn "Bitte nur 'j' oder 'n' eingeben." ;;
        esac
    done
}

strip_outer_quotes() {
    local value="$1"
    local length=${#value}

    if (( length >= 2 )); then
        if [[ ( "${value:0:1}" == '"' && "${value: -1}" == '"' ) ||
              ( "${value:0:1}" == "'" && "${value: -1}" == "'" ) ]]; then
            value="${value:1:length-2}"
        fi
    fi
    printf '%s\n' "$value"
}

load_saved_defaults() {
    DEFAULT_REMOTE_HOST=""
    DEFAULT_ROUTE_NET=""
    DEFAULT_ROUTE_MASK=""
    DEFAULT_ROUTE_NETS=()
    DEFAULT_ROUTE_MASKS=()
    DEFAULT_DNS_SERVER=""
    DEFAULT_DNS_DOMAIN=""

    [[ -f "$STD_FILE" ]] || return 0
    [[ -r "$STD_FILE" ]] || {
        warn "Standardwerte-Datei ist nicht lesbar und wird ignoriert: $STD_FILE"
        return 0
    }

    local line="" key="" value=""
    local legacy_route_net="" legacy_route_mask=""
    local route_index=0 route_part="" max_route_index=0
    local saved_net="" saved_mask=""
    local -A saved_route_nets=()
    local -A saved_route_masks=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -z "$line" || "$line" == \#* || "$line" == \;* ]] && continue

        if [[ "$line" != *=* ]]; then
            warn "Unbekannte Zeile in $STD_FILE wird ignoriert: $line"
            continue
        fi

        key="${line%%=*}"
        value="${line#*=}"
        key="${key%"${key##*[![:space:]]}"}"
        value="${value#"${value%%[![:space:]]*}"}"
        value="${value%"${value##*[![:space:]]}"}"
        value="$(strip_outer_quotes "$value")"

        case "$key" in
            default_remote_host)
                if is_single_token "$value"; then DEFAULT_REMOTE_HOST="$value"; else warn "Ungültiger Remote Host in $STD_FILE wird ignoriert."; fi
                ;;
            default_route_net)
                if is_ipv4 "$value"; then legacy_route_net="$value"; else warn "Ungültiges Zielnetz in $STD_FILE wird ignoriert."; fi
                ;;
            default_route_mask)
                if is_netmask "$value"; then legacy_route_mask="$value"; else warn "Ungültige Netzmaske in $STD_FILE wird ignoriert."; fi
                ;;
            default_dns_server)
                if is_ipv4 "$value"; then DEFAULT_DNS_SERVER="$value"; else warn "Ungültiger DNS-Server in $STD_FILE wird ignoriert."; fi
                ;;
            default_dns_domain)
                if is_single_token "$value"; then DEFAULT_DNS_DOMAIN="$value"; else warn "Ungültige DNS-Domain in $STD_FILE wird ignoriert."; fi
                ;;
            *)
                if [[ "$key" =~ ^default_route_([1-9][0-9]?)_(net|mask)$ ]]; then
                    route_index=$((10#${BASH_REMATCH[1]}))
                    route_part="${BASH_REMATCH[2]}"
                    (( route_index > max_route_index )) && max_route_index=$route_index

                    if [[ "$route_part" == "net" ]]; then
                        if is_ipv4 "$value"; then
                            saved_route_nets[$route_index]="$value"
                        else
                            warn "Ungültiges Zielnetz für Route ${route_index} in $STD_FILE wird ignoriert."
                        fi
                    else
                        if is_netmask "$value"; then
                            saved_route_masks[$route_index]="$value"
                        else
                            warn "Ungültige Netzmaske für Route ${route_index} in $STD_FILE wird ignoriert."
                        fi
                    fi
                else
                    warn "Unbekannter Schlüssel in $STD_FILE wird ignoriert: $key"
                fi
                ;;
        esac
    done < "$STD_FILE"

    for (( route_index=1; route_index<=max_route_index; route_index++ )); do
        saved_net="${saved_route_nets[$route_index]:-}"
        saved_mask="${saved_route_masks[$route_index]:-}"

        [[ -n "$saved_net" || -n "$saved_mask" ]] || continue
        if [[ -z "$saved_net" || -z "$saved_mask" ]]; then
            warn "Unvollständige Standardroute ${route_index} in $STD_FILE wird ignoriert."
            continue
        fi

        DEFAULT_ROUTE_NETS+=("$saved_net")
        DEFAULT_ROUTE_MASKS+=("$saved_mask")
    done

    # Rückwärtskompatibilität mit dem bisherigen Einzelrouten-Format.
    if (( ${#DEFAULT_ROUTE_NETS[@]} == 0 )); then
        if [[ -n "$legacy_route_net" && -n "$legacy_route_mask" ]]; then
            DEFAULT_ROUTE_NETS+=("$legacy_route_net")
            DEFAULT_ROUTE_MASKS+=("$legacy_route_mask")
        elif [[ -n "$legacy_route_net" || -n "$legacy_route_mask" ]]; then
            warn "Unvollständige alte Standardroute in $STD_FILE wird ignoriert."
        fi
    fi

    DEFAULT_ROUTE_NET="${DEFAULT_ROUTE_NETS[0]:-}"
    DEFAULT_ROUTE_MASK="${DEFAULT_ROUTE_MASKS[0]:-}"
}

save_defaults_atomically() {
    local remote_host="$1" dns_server="$2" dns_domain="$3"
    local route_nets_name="$4" route_masks_name="$5"
    local parent_dir temp_file route_index
    local -n route_nets_ref="$route_nets_name"
    local -n route_masks_ref="$route_masks_name"

    (( ${#route_nets_ref[@]} > 0 )) || die "Es wurde keine Route für die Standardwerte übergeben."
    (( ${#route_nets_ref[@]} == ${#route_masks_ref[@]} )) || die "Anzahl der Routennetze und Netzmasken stimmt nicht überein."

    parent_dir="$(dirname "$STD_FILE")"
    [[ -d "$parent_dir" ]] || die "Verzeichnis für Standardwerte fehlt: $parent_dir"
    temp_file="$(mktemp "${STD_FILE}.tmp.XXXXXX")" || die "Temporäre Standardwerte-Datei konnte nicht erstellt werden."

    if ! {
        printf '%s\n' "default_remote_host=${remote_host}"
        for (( route_index=0; route_index<${#route_nets_ref[@]}; route_index++ )); do
            printf 'default_route_%d_net=%s\n' "$((route_index + 1))" "${route_nets_ref[$route_index]}"
            printf 'default_route_%d_mask=%s\n' "$((route_index + 1))" "${route_masks_ref[$route_index]}"
        done
        printf '%s\n' \
            "default_dns_server=${dns_server}" \
            "default_dns_domain=${dns_domain}"
    } > "$temp_file"; then
        rm -f -- "$temp_file"
        die "Standardwerte konnten nicht geschrieben werden."
    fi

    chmod 600 "$temp_file"
    if ! mv -- "$temp_file" "$STD_FILE"; then
        rm -f -- "$temp_file"
        die "Standardwerte konnten nicht nach $STD_FILE verschoben werden."
    fi
}

write_config_from_template() {
    local template="$1" destination="$2" port="$3" router_ip="$4" client_ip="$5" key_path="$6"

    awk -v new_port="$port" -v new_ifconfig="$router_ip $client_ip" -v new_secret="$key_path" '
        function active_key(line, parts) {
            sub(/^[[:space:]]+/, "", line)
            if (line == "" || line ~ /^[#;]/) {
                return ""
            }
            split(line, parts, /[[:space:]]+/)
            return parts[1]
        }

        {
            sub(/\r$/, "", $0)
            key = active_key($0)

            if (key == "port") {
                if (!seen_port) print "port " new_port
                seen_port = 1
                next
            }
            if (key == "ifconfig") {
                if (!seen_ifconfig) print "ifconfig " new_ifconfig
                seen_ifconfig = 1
                next
            }
            if (key == "secret") {
                if (!seen_secret) print "secret " new_secret
                seen_secret = 1
                next
            }

            print
        }

        END {
            if (!seen_port || !seen_ifconfig || !seen_secret) {
                print ""
                print "# Automatisch ergänzte Pflichtangaben"
                if (!seen_port) print "port " new_port
                if (!seen_ifconfig) print "ifconfig " new_ifconfig
                if (!seen_secret) print "secret " new_secret
            }
        }
    ' "$template" > "$destination"
}

write_base_config() {
    local destination="$1" port="$2" router_ip="$3" client_ip="$4" key_path="$5"

    printf '%s\n' \
        '##################################################################' \
        '# OpenVPN-Konfiguration PCH-Roadwarrior' \
        '##################################################################' \
        '' \
        '# Schnittstelle' \
        'dev tun' \
        '' \
        '# Virtuelle Interfaces' \
        "ifconfig ${router_ip} ${client_ip}" \
        '' \
        '# Schlüsseldatei' \
        "secret ${key_path}" \
        '' \
        '# Keep Alive' \
        'ping 20' \
        'ping-restart 45' \
        'ping-timer-rem' \
        'persist-tun' \
        'persist-key' \
        'resolv-retry infinite' \
        '' \
        '# Log' \
        'verb 3' \
        '' \
        '# Port' \
        "port ${port}" \
        '' \
        '# MTU' \
        'tun-mtu 1500' \
        'tun-mtu-extra 32' \
        '' \
        '# Verschlüsselung' \
        'cipher AES-256-CBC' > "$destination"
}

install_for_client_owner() {
    local source_file="$1" destination_file="$2" owner_group="$3"
    install -m 600 -o "$CLIENT_OWNER" -g "$owner_group" -- "$source_file" "$destination_file"
}

generate_client_ovpn() {
    local name="$1"
    local conf_file="${OPENVPN_DIR}/${name}.conf"
    local key_file="${OPENVPN_DIR}/${name}.key"
    local ovpn_file="${CLIENT_DIR}/${name}.ovpn"
    local owner_group

    section "CLIENT-OVPN ERSTELLEN: ${name}"

    [[ -r "$conf_file" ]] || die "Server-Konfiguration nicht lesbar: $conf_file"
    [[ -r "$key_file" ]] || die "Key-Datei nicht lesbar: $key_file"
    [[ ! -e "$ovpn_file" ]] || die "Client-Konfiguration existiert bereits: $ovpn_file"

    local port_conf="" ifconfig_fields="" conf_ip1="" conf_ip2=""
    local route_fields="" route_net_conf="" route_mask_conf=""
    local -a route_values=()
    local -a conf_route_nets=() conf_route_masks=()
    local dns_conf="" domain_conf=""

    port_conf="$(read_conf_port "$conf_file")" || die "Keine eindeutige, gültige port-Anweisung in $conf_file"
    ifconfig_fields="$(read_conf_ifconfig "$conf_file")" || die "Keine eindeutige, gültige ifconfig-Anweisung in $conf_file"
    read -r conf_ip1 conf_ip2 <<< "$ifconfig_fields"

    while IFS= read -r route_fields; do
        if [[ -z "$route_fields" ]]; then
            warn "Leere route-Anweisung in $conf_file wird ignoriert."
            continue
        fi

        route_values=()
        read -r -a route_values <<< "$route_fields"
        route_net_conf="${route_values[0]:-}"
        route_mask_conf="${route_values[1]:-}"
        if ! is_ipv4 "$route_net_conf" || ! is_netmask "$route_mask_conf"; then
            warn "Ungültige route-Anweisung in $conf_file wird ignoriert: $route_fields"
            continue
        fi

        conf_route_nets+=("$route_net_conf")
        conf_route_masks+=("$route_mask_conf")
    done < <(get_all_directive_fields "$conf_file" route)

    dns_conf="$(get_dhcp_option "$conf_file" DNS)"
    domain_conf="$(get_dhcp_option "$conf_file" DOMAIN)"
    is_ipv4 "$dns_conf" || dns_conf=""
    is_single_token "$domain_conf" || domain_conf=""

    load_saved_defaults

    local default_remote_host="$DEFAULT_REMOTE_HOST"
    local default_dns_server="${DEFAULT_DNS_SERVER:-${dns_conf:-$conf_ip1}}"
    local default_dns_domain="${DEFAULT_DNS_DOMAIN:-${domain_conf:-example.local}}"
    local saved_route_count=${#DEFAULT_ROUTE_NETS[@]}
    local -a default_route_nets=("${DEFAULT_ROUTE_NETS[@]}")
    local -a default_route_masks=("${DEFAULT_ROUTE_MASKS[@]}")

    if (( ${#default_route_nets[@]} == 0 && ${#conf_route_nets[@]} > 0 )); then
        default_route_nets=("${conf_route_nets[@]}")
        default_route_masks=("${conf_route_masks[@]}")
    fi
    if (( ${#default_route_nets[@]} == 0 )); then
        default_route_nets=("172.16.1.0")
        default_route_masks=("255.255.255.0")
    fi

    is_ipv4 "$default_dns_server" || default_dns_server="$conf_ip1"
    is_single_token "$default_dns_domain" || default_dns_domain="example.local"

    local remote_host route_net route_mask dns_server dns_domain
    local default_route_net default_route_mask
    local next_route_index=0 existing_route_index=0 duplicate_route=0
    local base_route_count=0
    local additional_route_prompt="Weitere Route hinzufügen?"
    local -a route_nets=() route_masks=() route_lines=()

    subsection "CLIENT-EINSTELLUNGEN"
    ask_value remote_host "Remote Host (z. B. vpn.example.de)" "$default_remote_host" is_single_token "Remote Host"

    subsection "ROUTEN"
    if (( saved_route_count > 0 )); then
        if (( saved_route_count == 1 )); then
            info "1 gespeicherte Route aus ${STD_FILE} wird automatisch übernommen:"
        else
            info "${saved_route_count} gespeicherte Routen aus ${STD_FILE} werden automatisch übernommen:"
        fi
        for (( existing_route_index=0; existing_route_index<saved_route_count; existing_route_index++ )); do
            route_nets+=("${DEFAULT_ROUTE_NETS[$existing_route_index]}")
            route_masks+=("${DEFAULT_ROUTE_MASKS[$existing_route_index]}")
            info "  Route $((existing_route_index + 1)): ${DEFAULT_ROUTE_NETS[$existing_route_index]} ${DEFAULT_ROUTE_MASKS[$existing_route_index]} via ${conf_ip1}"
        done
        additional_route_prompt="Weitere Route zusätzlich zu den gespeicherten Routen hinzufügen?"
        next_route_index=$saved_route_count
    else
        info "Keine gespeicherten Routen in ${STD_FILE} gefunden."
        ask_value route_net "Zielnetz (Route 1)" "${default_route_nets[0]}" is_ipv4 "Zielnetz"
        ask_value route_mask "Netzmaske (Route 1)" "${default_route_masks[0]}" is_netmask "Netzmaske"
        route_nets+=("$route_net")
        route_masks+=("$route_mask")
        next_route_index=1
    fi

    base_route_count=${#route_nets[@]}

    while (( ${#route_nets[@]} < 99 )); do
        default_route_net="${default_route_nets[$next_route_index]:-}"
        default_route_mask="${default_route_masks[$next_route_index]:-255.255.255.0}"

        if [[ -n "$default_route_net" ]]; then
            info "Nächster gespeicherter Standardwert: ${default_route_net} ${default_route_mask}"
        fi

        if ! ask_yes_no "$additional_route_prompt"; then
            break
        fi

        # Ab der ersten zusätzlichen Route genügt die kürzere Folgefrage.
        additional_route_prompt="Weitere Route hinzufügen?"

        while true; do
            ask_value route_net "Zielnetz (Route $((${#route_nets[@]} + 1)))" "$default_route_net" is_ipv4 "Zielnetz"
            ask_value route_mask "Netzmaske (Route $((${#route_masks[@]} + 1)))" "$default_route_mask" is_netmask "Netzmaske"

            duplicate_route=0
            for (( existing_route_index=0; existing_route_index<${#route_nets[@]}; existing_route_index++ )); do
                if [[ "${route_nets[$existing_route_index]}" == "$route_net" &&
                      "${route_masks[$existing_route_index]}" == "$route_mask" ]]; then
                    duplicate_route=1
                    break
                fi
            done

            if (( duplicate_route )); then
                warn "Diese Route wurde bereits eingetragen. Bitte eine andere Route angeben."
                default_route_net=""
                default_route_mask="255.255.255.0"
                continue
            fi
            break
        done

        route_nets+=("$route_net")
        route_masks+=("$route_mask")
        next_route_index=$((next_route_index + 1))
    done

    if (( ${#route_nets[@]} >= 99 )); then
        warn "Die maximale Anzahl von 99 Routen wurde erreicht."
    fi

    if (( saved_route_count == 0 || ${#route_nets[@]} > base_route_count )); then
        info
        info "Alle verwendeten Routen:"
        for (( existing_route_index=0; existing_route_index<${#route_nets[@]}; existing_route_index++ )); do
            info "  Route $((existing_route_index + 1)): ${route_nets[$existing_route_index]} ${route_masks[$existing_route_index]} via ${conf_ip1}"
        done
    fi

    subsection "DHCP-OPTIONEN"
    ask_value dns_server "DNS-Server" "$default_dns_server" is_ipv4 "DNS-Server"
    ask_value dns_domain "DNS-Domain" "$default_dns_domain" is_single_token "DNS-Domain"

    for (( existing_route_index=0; existing_route_index<${#route_nets[@]}; existing_route_index++ )); do
        route_lines+=("route ${route_nets[$existing_route_index]} ${route_masks[$existing_route_index]} ${conf_ip1}")
    done

    local temp_ovpn
    temp_ovpn="$(mktemp "${CLIENT_DIR}/.${name}.ovpn.XXXXXX")" || die "Temporäre Client-Konfiguration konnte nicht erstellt werden."

    if ! printf '%s\n' \
        '##################################################################' \
        '# c:\programm files\openvpn\config' \
        '# Open VPN Konfiguration Roadwarrior' \
        '##################################################################' \
        '' \
        '# Remote Host' \
        "remote ${remote_host}" \
        '' \
        '# Schnittstelle' \
        'dev tun' \
        '' \
        '# Virtuelle Interfaces' \
        "ifconfig ${conf_ip2} ${conf_ip1}" \
        '' \
        '# Schluesseldatei' \
        "secret ${name}.key" \
        '' \
        '# Keep Alive' \
        'ping 20' \
        'ping-restart 45' \
        'ping-timer-rem' \
        'persist-tun' \
        'persist-key' \
        'resolv-retry infinite' \
        '' \
        '# Log' \
        'verb 1' \
        '' \
        '# Port' \
        "port ${port_conf}" \
        '' \
        '# Routing' \
        'route-method exe' \
        'route-delay 2' \
        "${route_lines[@]}" \
        '' \
        '# DHCP Optionen' \
        "dhcp-option DNS ${dns_server}" \
        "dhcp-option DOMAIN ${dns_domain}" \
        '' \
        '# MTU Einstellungen' \
        'tun-mtu 1500' \
        'tun-mtu-extra 32' \
        '' \
        '# Kein Passwort Caching' \
        'auth-nocache' \
        '' \
        '# AES-256-CBC Krypto' \
        'cipher AES-256-CBC' > "$temp_ovpn"; then
        rm -f -- "$temp_ovpn"
        die "Client-Konfiguration konnte nicht geschrieben werden."
    fi

    owner_group="$(id -gn "$CLIENT_OWNER")" || {
        rm -f -- "$temp_ovpn"
        die "Primärgruppe für Benutzer $CLIENT_OWNER konnte nicht ermittelt werden."
    }
    chown "${CLIENT_OWNER}:${owner_group}" "$temp_ovpn"
    chmod 600 "$temp_ovpn"
    if ! mv -- "$temp_ovpn" "$ovpn_file"; then
        rm -f -- "$temp_ovpn"
        die "Client-Konfiguration konnte nicht nach $ovpn_file verschoben werden."
    fi

    install_for_client_owner "$key_file" "${CLIENT_DIR}/${name}.key" "$owner_group"
    install_for_client_owner "$conf_file" "${CLIENT_DIR}/${name}.conf" "$owner_group"
    save_defaults_atomically "$remote_host" "$dns_server" "$dns_domain" route_nets route_masks

    info
    info "${GREEN}Client-Dateien erfolgreich erzeugt:${NC}"
    info "  ${ovpn_file}"
    info "  ${CLIENT_DIR}/${name}.key"
    info "  ${CLIENT_DIR}/${name}.conf"
}

###############################################################################
# Parameter und Vorbedingungen
###############################################################################

while (( $# > 0 )); do
    case "$1" in
        -n|--dry-run)
            DRY_RUN=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            if (( $# > 1 )); then die "Es darf nur ein Name angegeben werden."; fi
            NEW_NAME="${1:-}"
            break
            ;;
        -*)
            die "Unbekannte Option: $1"
            ;;
        *)
            [[ -z "$NEW_NAME" ]] || die "Es darf nur ein Name angegeben werden."
            NEW_NAME="$1"
            ;;
    esac
    shift
done

section "OPENVPN ROAD-WARRIOR AUTO-CREATOR"
if (( DRY_RUN )); then
    info "${YELLOW}*** DRY-RUN: Es werden keine Änderungen vorgenommen. ***${NC}"
fi

subsection "NEUE KONFIGURATION"

if [[ -z "$NEW_NAME" ]]; then
    IFS= read -r -p "Name der neuen Konfiguration (ohne .conf/.key): " NEW_NAME || die "Eingabe abgebrochen."
fi

is_valid_name "$NEW_NAME" || die "Ungültiger Name. Erlaubt sind Buchstaben, Ziffern, Punkt, Unterstrich und Bindestrich (maximal 64 Zeichen)."
if [[ -n "$VPN_PREFIX" ]]; then
    is_ipv4 "${VPN_PREFIX}.0" || die "VPN_PREFIX ist ungültig: $VPN_PREFIX"
fi
[[ "$OPENVPN_DIR" == /* && "$CLIENT_DIR" == /* && "$STD_FILE" == /* ]] || die "OPENVPN_DIR, CLIENT_DIR und STD_FILE müssen absolute Pfade sein."
[[ -d "$OPENVPN_DIR" ]] || die "OpenVPN-Verzeichnis nicht gefunden: $OPENVPN_DIR"
[[ -r "$OPENVPN_DIR" && -x "$OPENVPN_DIR" ]] || die "OpenVPN-Verzeichnis ist nicht lesbar: $OPENVPN_DIR"

NEW_CONF="${OPENVPN_DIR}/${NEW_NAME}.conf"
NEW_KEY="${OPENVPN_DIR}/${NEW_NAME}.key"

for target in "$NEW_CONF" "$NEW_KEY" "${CLIENT_DIR}/${NEW_NAME}.conf" "${CLIENT_DIR}/${NEW_NAME}.key" "${CLIENT_DIR}/${NEW_NAME}.ovpn"; do
    [[ ! -e "$target" ]] || die "Zieldatei existiert bereits: $target"
done

if (( ! DRY_RUN )); then
    command -v openvpn >/dev/null 2>&1 || die "Befehl 'openvpn' wurde nicht gefunden."
    command -v install >/dev/null 2>&1 || die "Befehl 'install' wurde nicht gefunden."
    id "$CLIENT_OWNER" >/dev/null 2>&1 || die "Benutzer '$CLIENT_OWNER' existiert nicht."
    [[ -w "$OPENVPN_DIR" ]] || die "Keine Schreibberechtigung für $OPENVPN_DIR"
fi

###############################################################################
# Vorhandene Konfigurationen unabhängig nach Port, Vorlage und Netz scannen
###############################################################################

shopt -s nullglob
CONF_FILES=("${OPENVPN_DIR}"/*.conf)
shopt -u nullglob

declare -A USED_PORTS=()
declare -A USED_BLOCKS=()
declare -A BLOCK_REFERENCES=()
declare -A DETECTED_PREFIXES=()
ALL_IP_FILES=()
ALL_IP_VALUES=()
MAX_CONFIG_PORT=0
MAX_RUNTIME_PORT=0
MAX_BLOCK=-4
TEMPLATE_CONF=""
TEMPLATE_PORT=0
TEMPLATE_NET=""
TEMPLATE_ROUTER_IP=""
TEMPLATE_CLIENT_IP=""
VALID_PORT_COUNT=0
VALID_IFCONFIG_COUNT=0
DETECTED_PREFIX_COUNT=0
VPN_PREFIX_SOURCE=""

# Reserviert vorsichtshalber jeden erkennbaren /30-Block, auch wenn der restliche
# ifconfig-Eintrag derselben Datei fehlerhaft ist. So wird kein möglicherweise
# bereits verwendeter Adressblock erneut vergeben.
reserve_ip_block() {
    local source_file="$1" ip="$2"
    local block reference_key

    is_ipv4 "$ip" || return 0
    [[ "${ip%.*}" == "$VPN_PREFIX" ]] || return 0

    block=$(( (10#${ip##*.} / 4) * 4 ))
    reference_key="${block}|${source_file}"
    [[ -z "${BLOCK_REFERENCES[$reference_key]:-}" ]] || return 0
    BLOCK_REFERENCES[$reference_key]=1

    if [[ -n "${USED_BLOCKS[$block]:-}" && "${USED_BLOCKS[$block]}" != "$source_file" ]]; then
        warn "/30-Block ${VPN_PREFIX}.${block}/30 wird in mehreren Dateien referenziert: ${USED_BLOCKS[$block]} und $source_file"
    else
        USED_BLOCKS[$block]="$source_file"
    fi
    if (( block > MAX_BLOCK )); then
        MAX_BLOCK=$block
    fi
}

subsection "VORHANDENE KONFIGURATIONEN PRÜFEN"

if (( ${#CONF_FILES[@]} == 0 )); then
    info "Keine vorhandenen .conf-Dateien gefunden."
fi

for conf_file in "${CONF_FILES[@]}"; do
    if [[ ! -r "$conf_file" || ! -f "$conf_file" ]]; then
        warn "Datei ist nicht regulär oder nicht lesbar und wird übersprungen: $conf_file"
        continue
    fi

    conf_port=""
    if conf_port="$(read_conf_port "$conf_file")"; then
        VALID_PORT_COUNT=$((VALID_PORT_COUNT + 1))
        if [[ -n "${USED_PORTS[$conf_port]:-}" ]]; then
            warn "Port $conf_port steht in mehreren Konfigurationen: ${USED_PORTS[$conf_port]} und $conf_file"
        else
            USED_PORTS[$conf_port]="$conf_file"
        fi
        if (( 10#$conf_port > MAX_CONFIG_PORT )); then
            MAX_CONFIG_PORT=$((10#$conf_port))
        fi
    elif has_active_directive "$conf_file" port; then
        warn "Ungültige port-Anweisung; Datei wird nicht zur Portermittlung verwendet: $conf_file"
    else
        warn "Keine aktive port-Anweisung; Datei wird nicht zur Portermittlung verwendet: $conf_file"
    fi

    raw_ifconfig_fields="$(get_directive_fields "$conf_file" ifconfig)"
    ifconfig_tokens=()
    if [[ -n "$raw_ifconfig_fields" ]]; then
        read -r -a ifconfig_tokens <<< "$raw_ifconfig_fields"
        for ifconfig_token in "${ifconfig_tokens[@]}"; do
            ALL_IP_FILES+=("$conf_file")
            ALL_IP_VALUES+=("$ifconfig_token")
        done
    fi

    ifconfig_fields=""
    if ifconfig_fields="$(read_conf_ifconfig "$conf_file")"; then
        VALID_IFCONFIG_COUNT=$((VALID_IFCONFIG_COUNT + 1))
        read -r conf_ip1 conf_ip2 <<< "$ifconfig_fields"

        if same_slash30 "$conf_ip1" "$conf_ip2"; then
            conf_prefix="${conf_ip1%.*}"
            if [[ -z "${DETECTED_PREFIXES[$conf_prefix]:-}" ]]; then
                DETECTED_PREFIXES[$conf_prefix]=1
                DETECTED_PREFIX_COUNT=$((DETECTED_PREFIX_COUNT + 1))
            fi

            if [[ -n "$conf_port" ]] &&
               { [[ -z "$VPN_PREFIX" ]] || [[ "$conf_prefix" == "$VPN_PREFIX" ]]; } &&
               (( 10#$conf_port > TEMPLATE_PORT )); then
                TEMPLATE_CONF="$conf_file"
                TEMPLATE_PORT=$((10#$conf_port))
                TEMPLATE_NET="${conf_ip1%.*}.$(( (10#${conf_ip1##*.} / 4) * 4 ))"
                TEMPLATE_ROUTER_IP="$conf_ip1"
                TEMPLATE_CLIENT_IP="$conf_ip2"
            fi
        else
            warn "Die beiden ifconfig-Adressen liegen nicht im selben /30-Netz; Datei wird nicht als Vorlage verwendet: $conf_file"
        fi
    elif has_active_directive "$conf_file" ifconfig; then
        warn "Ungültige ifconfig-Anweisung; Datei wird nicht zur Netzermittlung oder als Vorlage verwendet: $conf_file"
    else
        warn "Keine aktive ifconfig-Anweisung; Datei wird nicht zur Netzermittlung oder als Vorlage verwendet: $conf_file"
    fi
done

if [[ -n "$VPN_PREFIX_OVERRIDE" ]]; then
    VPN_PREFIX_SOURCE="explizit vorgegeben"
elif [[ -n "$TEMPLATE_CONF" ]]; then
    VPN_PREFIX="${TEMPLATE_ROUTER_IP%.*}"
    VPN_PREFIX_SOURCE="aus Vorlagen-Tunnel erkannt"
else
    VPN_PREFIX="$DEFAULT_VPN_PREFIX"
    VPN_PREFIX_SOURCE="Standardwert, da keine Vorlage vorhanden"
fi

is_ipv4 "${VPN_PREFIX}.0" || die "Ermittelter VPN-Präfix ist ungültig: $VPN_PREFIX"

if (( DETECTED_PREFIX_COUNT > 1 )); then
    warn "Es wurden mehrere VPN-Präfixe erkannt. Verwendet wird ${VPN_PREFIX} (${VPN_PREFIX_SOURCE})."
fi

for (( ip_index=0; ip_index<${#ALL_IP_VALUES[@]}; ip_index++ )); do
    reserve_ip_block "${ALL_IP_FILES[$ip_index]}" "${ALL_IP_VALUES[$ip_index]}"
done

while IFS= read -r runtime_port; do
    is_port "$runtime_port" || continue
    if (( 10#$runtime_port > MAX_RUNTIME_PORT )); then
        MAX_RUNTIME_PORT=$((10#$runtime_port))
    fi
done < <(runtime_openvpn_ports || true)

MAX_USED_PORT=1193
if (( MAX_CONFIG_PORT > MAX_USED_PORT )); then MAX_USED_PORT=$MAX_CONFIG_PORT; fi
if (( MAX_RUNTIME_PORT > MAX_USED_PORT )); then MAX_USED_PORT=$MAX_RUNTIME_PORT; fi
(( MAX_USED_PORT < 65535 )) || die "Kein weiterer Port verfügbar: höchster erkannter Port ist 65535."
NEW_PORT=$((MAX_USED_PORT + 1))

if (( MAX_BLOCK < 0 )); then
    NEW_BLOCK=0
else
    NEW_BLOCK=$((MAX_BLOCK + 4))
fi
(( NEW_BLOCK <= 252 )) || die "Adressbereich ${VPN_PREFIX}.0/24 ist für weitere /30-Netze ausgeschöpft."

NEW_NET="${VPN_PREFIX}.${NEW_BLOCK}"
NEW_ROUTER_IP="${VPN_PREFIX}.$((NEW_BLOCK + 1))"
NEW_CLIENT_IP="${VPN_PREFIX}.$((NEW_BLOCK + 2))"

section "PRÜFERGEBNIS UND TUNNELVERGLEICH"
info "Auswertung vorhandener Dateien:"
info "  Konfigurationen:           ${#CONF_FILES[@]}"
info "  Gültige Ports:             ${VALID_PORT_COUNT}"
info "  Gültige ifconfig-Einträge: ${VALID_IFCONFIG_COUNT}"
info "  Höchster Config-Port:      ${MAX_CONFIG_PORT}"
info "  Höchster laufender Port:   ${MAX_RUNTIME_PORT}"
info "  Verwendeter VPN-Präfix:    ${VPN_PREFIX} (${VPN_PREFIX_SOURCE})"
info

if [[ -n "$TEMPLATE_CONF" ]]; then
    template_name="${TEMPLATE_CONF##*/}"
    template_name="${template_name%.conf}"

    subsection "VORLAGEN-TUNNEL"
    info "  Name:      ${YELLOW}${template_name}${NC}"
    info "  Port:      ${YELLOW}${TEMPLATE_PORT}${NC}"
    info "  Netz:      ${YELLOW}${TEMPLATE_NET}/30${NC}"
    info "  Router-IP: ${YELLOW}${TEMPLATE_ROUTER_IP}${NC}"
    info "  Client-IP: ${YELLOW}${TEMPLATE_CLIENT_IP}${NC}"
    info "  Datei:     ${TEMPLATE_CONF}"
else
    subsection "VORLAGEN-TUNNEL"
    info "${YELLOW}Keine vollständig verwendbare Vorlage gefunden; eine Basiskonfiguration wird erzeugt.${NC}"
fi

subsection "NEUER TUNNEL"
info "  Name:      ${GREEN}${NEW_NAME}${NC}"
info "  Port:      ${GREEN}${NEW_PORT}${NC}"
info "  Netz:      ${GREEN}${NEW_NET}/30${NC}"
info "  Router-IP: ${GREEN}${NEW_ROUTER_IP}${NC}"
info "  Client-IP: ${GREEN}${NEW_CLIENT_IP}${NC}"

subsection "ZU ERSTELLENDE SERVER-DATEIEN"
info "  Server-Konfiguration: $NEW_CONF"
info "  Schlüsseldatei:        $NEW_KEY"

###############################################################################
# Server-Konfiguration und Key erstellen
###############################################################################

if (( DRY_RUN )); then
    subsection "DRY-RUN"
    info "${YELLOW}[DRY-RUN] Nach Bestätigung würden diese Server-Dateien erzeugt:${NC}"
    info "  $NEW_CONF"
    info "  $NEW_KEY"
    info
    info "Danach würden folgende Kopien für ${CLIENT_OWNER} erstellt:"
    info "  ${CLIENT_DIR}/${NEW_NAME}.conf"
    info "  ${CLIENT_DIR}/${NEW_NAME}.key"
    info
    info "${YELLOW}[DRY-RUN] Würde später optional anbieten:${NC}"
    info "  systemctl start openvpn@${NEW_NAME}"
    info "  systemctl enable openvpn@${NEW_NAME}"
    info "  Client-OVPN ${CLIENT_DIR}/${NEW_NAME}.ovpn erzeugen"
    info
    info "${GREEN}DRY-RUN abgeschlossen. Es wurden keine Änderungen vorgenommen.${NC}"
    exit 0
fi

subsection "FREIGABE"
info "Bitte prüfe den Vorlagen-Tunnel, den neuen Tunnel und die oben angegebenen Dateipfade."
if [[ -n "$TEMPLATE_CONF" ]]; then
    confirmation_prompt="Passen Vorlagen-Tunnel und neuer Tunnel so und sollen die Dateien jetzt erstellt werden?"
else
    confirmation_prompt="Passt der neue Tunnel so und sollen die Dateien jetzt erstellt werden?"
fi
if ! ask_yes_no "$confirmation_prompt"; then
    info
    info "${YELLOW}Abbruch durch Benutzer. Es wurden keine Server-Dateien erstellt.${NC}"
    exit 0
fi

section "SERVER-KONFIGURATION UND SCHLÜSSELDATEI ERSTELLEN"

mkdir -p -- "$CLIENT_DIR"
[[ -w "$CLIENT_DIR" ]] || die "Keine Schreibberechtigung für $CLIENT_DIR"

temp_conf="$(mktemp "${OPENVPN_DIR}/.${NEW_NAME}.conf.XXXXXX")" || die "Temporäre Konfigurationsdatei konnte nicht erstellt werden."
temp_key="$(mktemp "${OPENVPN_DIR}/.${NEW_NAME}.key.XXXXXX")" || {
    rm -f -- "$temp_conf"
    die "Temporäre Key-Datei konnte nicht erstellt werden."
}

cleanup_temps() {
    [[ -z "${temp_conf:-}" ]] || rm -f -- "$temp_conf"
    [[ -z "${temp_key:-}" ]] || rm -f -- "$temp_key"
}
trap cleanup_temps EXIT

if [[ -n "$TEMPLATE_CONF" ]]; then
    write_config_from_template "$TEMPLATE_CONF" "$temp_conf" "$NEW_PORT" "$NEW_ROUTER_IP" "$NEW_CLIENT_IP" "$NEW_KEY"
else
    write_base_config "$temp_conf" "$NEW_PORT" "$NEW_ROUTER_IP" "$NEW_CLIENT_IP" "$NEW_KEY"
fi
chmod 600 "$temp_conf"

if ! openvpn --genkey secret "$temp_key"; then
    die "OpenVPN-Key konnte nicht erzeugt werden."
fi
[[ -s "$temp_key" ]] || die "OpenVPN hat keine gültige Key-Datei erzeugt."
chmod 600 "$temp_key"

if ! mv -- "$temp_key" "$NEW_KEY"; then
    die "Key-Datei konnte nicht nach $NEW_KEY verschoben werden."
fi
temp_key=""

if ! mv -- "$temp_conf" "$NEW_CONF"; then
    rm -f -- "$NEW_KEY"
    die "Konfigurationsdatei konnte nicht nach $NEW_CONF verschoben werden; der neue Key wurde wieder entfernt."
fi
temp_conf=""
trap - EXIT

owner_group="$(id -gn "$CLIENT_OWNER")" || die "Primärgruppe für $CLIENT_OWNER konnte nicht ermittelt werden."
install_for_client_owner "$NEW_CONF" "${CLIENT_DIR}/${NEW_NAME}.conf" "$owner_group"
install_for_client_owner "$NEW_KEY" "${CLIENT_DIR}/${NEW_NAME}.key" "$owner_group"

info "${GREEN}Server-Konfiguration und Schlüsseldatei wurden erfolgreich erstellt:${NC}"
info "  Server-Konfiguration: $NEW_CONF"
info "  Schlüsseldatei:        $NEW_KEY"

SERVICE_NAME="openvpn@${NEW_NAME}"

section "TUNNELDIENST"
if ask_yes_no "Tunnel jetzt starten?"; then
    if ! command -v systemctl >/dev/null 2>&1; then
        warn "systemctl ist nicht verfügbar; Tunnel wurde nicht gestartet."
    elif systemctl start "$SERVICE_NAME"; then
        info "${GREEN}Tunnel wurde gestartet.${NC}"
    else
        warn "Tunnel konnte nicht gestartet werden. Details: systemctl status ${SERVICE_NAME}"
    fi
else
    info "Tunnel wurde nicht gestartet."
fi

if ask_yes_no "Tunnel für Autostart aktivieren?"; then
    if ! command -v systemctl >/dev/null 2>&1; then
        warn "systemctl ist nicht verfügbar; Autostart wurde nicht aktiviert."
    elif systemctl enable "$SERVICE_NAME"; then
        info "${GREEN}Autostart wurde aktiviert.${NC}"
    else
        warn "Autostart konnte nicht aktiviert werden."
    fi
else
    info "Autostart wurde nicht aktiviert."
fi

section "ZUSAMMENFASSUNG"
info "Neue Road-Warrior-Konfiguration:"
info "  Name:      ${GREEN}${NEW_NAME}${NC}"
info "  Port:      ${GREEN}${NEW_PORT}${NC}"
info "  Router-IP: ${GREEN}${NEW_ROUTER_IP}${NC}"
info "  Client-IP: ${GREEN}${NEW_CLIENT_IP}${NC}"
info "  Config:    $NEW_CONF"
info "  Key:       $NEW_KEY"
info
warn "tun-Device und Port gegebenenfalls in /etc/sysconfig/SuSEfirewall2 freigeben."

section "CLIENT-KONFIGURATION"
if ask_yes_no "Client-OVPN-Konfiguration für diesen Tunnel erzeugen?"; then
    generate_client_ovpn "$NEW_NAME"
else
    info "Keine Client-Konfiguration erzeugt."
fi
