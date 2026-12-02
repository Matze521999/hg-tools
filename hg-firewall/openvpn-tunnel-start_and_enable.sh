#!/bin/bash

##############################################################################################################################################
# Dieses Script prueft Tunnelpaare (*.conf + *.key) und bietet Start, Stop sowie Aktivierung und Deaktivierung des Autostarts an.
##############################################################################################################################################

# Verzeichnis mit OpenVPN-Dateien
DIR="${1:-/etc/openvpn}"

# Farben fuer Konsole
RED="\e[31m"
GREEN="\e[32m"
NC="\e[0m"   # No Color

printf "%-20s %-10s %-15s %-12s\n" "NAME" "PAIR" "SERVICE" "ENABLED"
printf "%-20s %-10s %-15s %-12s\n" "--------------------" "----------" "---------------" "------------"

shopt -s nullglob

# Arrays
declare -a to_start
declare -a to_enable
declare -a to_stop
declare -a to_disable

##############################################
# 1. Alle CONF-Dateien pruefen
##############################################
for conf_file in "$DIR"/*.conf; do
    [ -e "$conf_file" ] || continue

    name="${conf_file##*/}"
    name="${name%.conf}"
    key_file="$DIR/${name}.key"

    if [[ -f "$key_file" ]]; then
        pair_status="conf+key"

        # Service-Status
        if systemctl is-active --quiet "openvpn@${name}"; then
            svc_status="running"
            svc_out="${GREEN}running${NC}"
            to_stop+=("$name")
        else
            svc_status="not-running"
            svc_out="${RED}not-running${NC}"
            to_start+=("$name")
        fi

        # Enable-Status
        if systemctl is-enabled "openvpn@${name}" &>/dev/null; then
            enabled_status="enabled"
            enabled_out="${GREEN}enabled${NC}"
            to_disable+=("$name")
        else
            enabled_status="not-enabled"
            enabled_out="${RED}not-enabled${NC}"
            to_enable+=("$name")
        fi
    else
        pair_status="no-key"
        svc_status="-"
        svc_out="-"
        enabled_status="-"
        enabled_out="-"
    fi

    # Konsole (farbig)
    printf "%-20s %-10s %-15b %-12b\n" "$name" "$pair_status" "$svc_out" "$enabled_out"

done

##############################################
# 2. KEY ohne CONF
##############################################
for key_file in "$DIR"/*.key; do
    name="${key_file##*/}"
    name="${name%.key}"

    conf_file="$DIR/${name}.conf"

    if [[ ! -f "$conf_file" ]]; then
        pair_status="no-conf"
        svc_status="-"
        enabled_status="-"

        printf "%-20s %-10s %-15s %-12s\n" "$name" "$pair_status" "-" "-" 
    fi
done

##############################################
# 3. Rueckfrage: Tunnel starten
##############################################
echo
if [[ ${#to_start[@]} -eq 0 ]]; then
    echo -e "${GREEN}Alle vollständigen Tunnel laufen bereits.${NC}"
else
    echo "Folgende Tunnel sind vollständig (conf+key), aber laufen NICHT:"
    for name in "${to_start[@]}"; do
        echo -e " - ${RED}${name}${NC}"
    done

    echo
    read -rp "Sollen diese Tunnel jetzt gestartet werden? (j/n): " answer_start

    if [[ "$answer_start" =~ ^[JjYy]$ ]]; then
        echo
        echo "Starte Tunnel..."
        for name in "${to_start[@]}"; do
            echo " -> systemctl start openvpn@${name}"
            systemctl start "openvpn@${name}"
        done
        echo -e "${GREEN}Start-Vorgang abgeschlossen.${NC}"
    else
        echo "Keine Tunnel gestartet."
    fi
fi

##############################################
# 4. Rueckfrage: Tunnel fuer Autostart registrieren (enable)
##############################################
echo
if [[ ${#to_enable[@]} -eq 0 ]]; then
    echo -e "${GREEN}Alle vollständigen Tunnel sind bereits für Autostart aktiviert (enabled).${NC}"
else
    echo "Folgende Tunnel sind vollständig (conf+key), aber NICHT per systemctl enable registriert:"
    for name in "${to_enable[@]}"; do
        echo -e " - ${RED}${name}${NC}"
    done

    echo
    read -rp "Sollen diese Tunnel jetzt für Autostart aktiviert werden (systemctl enable)? (j/n): " answer_enable

    if [[ "$answer_enable" =~ ^[JjYy]$ ]]; then
        echo
        echo "Aktiviere Autostart..."
        for name in "${to_enable[@]}"; do
            echo " -> systemctl enable openvpn@${name}"
            systemctl enable "openvpn@${name}"
        done
        echo -e "${GREEN}Enable-Vorgang abgeschlossen.${NC}"
    else
        echo "Keine Tunnel aktiviert."
    fi
fi

echo
##############################################
# 5. Rueckfrage: Bereits laufende Tunnel stoppen
##############################################
# Die Listen stammen aus der Statuspruefung vor den Aenderungen oben.
# Neu gestartete oder aktivierte Tunnel werden hier nicht rueckgaengig gemacht.
if [[ ${#to_stop[@]} -eq 0 ]]; then
    echo "Keine zuvor laufenden vollständigen Tunnel zum Stoppen vorhanden."
else
    echo "Folgende vollständige Tunnel (conf+key) liefen bei der Statusprüfung:"
    for name in "${to_stop[@]}"; do
        echo " - ${name}"
    done

    echo
    read -rp "Sollen diese Tunnel jetzt gestoppt werden? (j/n): " answer_stop

    if [[ "$answer_stop" =~ ^[JjYy]$ ]]; then
        echo
        echo "Stoppe Tunnel..."
        for name in "${to_stop[@]}"; do
            echo " -> systemctl stop openvpn@${name}"
            if systemctl stop "openvpn@${name}"; then
                echo -e "${GREEN}Tunnel ${name} gestoppt.${NC}"
            else
                echo -e "${RED}Tunnel ${name} konnte nicht gestoppt werden.${NC}" >&2
            fi
        done
    else
        echo "Keine Tunnel gestoppt."
    fi
fi

##############################################
# 6. Rueckfrage: Autostart deaktivieren (disable)
##############################################
echo
if [[ ${#to_disable[@]} -eq 0 ]]; then
    echo "Keine zuvor für Autostart aktivierten vollständigen Tunnel vorhanden."
else
    echo "Folgende vollständige Tunnel (conf+key) waren bei der Statusprüfung für Autostart aktiviert:"
    for name in "${to_disable[@]}"; do
        echo " - ${name}"
    done

    echo
    read -rp "Soll der Autostart dieser Tunnel deaktiviert werden (systemctl disable)? (j/n): " answer_disable

    if [[ "$answer_disable" =~ ^[JjYy]$ ]]; then
        echo
        echo "Deaktiviere Autostart..."
        for name in "${to_disable[@]}"; do
            echo " -> systemctl disable openvpn@${name}"
            if systemctl disable "openvpn@${name}"; then
                echo -e "${GREEN}Autostart für ${name} deaktiviert.${NC}"
            else
                echo -e "${RED}Autostart für ${name} konnte nicht deaktiviert werden.${NC}" >&2
            fi
        done
    else
        echo "Kein Autostart deaktiviert."
    fi
fi

echo
echo "Fertig."
