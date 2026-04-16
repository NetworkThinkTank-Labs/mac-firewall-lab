#!/usr/bin/env bash
# ============================================================
# ARP / MAC Spoofing Monitor
# Watches the ARP table and alerts on MAC/IP mismatches
#
# Usage:
#   bash arp-monitor.sh [interface]
#   bash arp-monitor.sh eth0
#
# Install as a service:
#   sudo bash arp-monitor.sh --install eth0
# ============================================================

IFACE=${2:-${1:-eth0}}
DB_FILE="/opt/mac-monitor/known-macs.db"
LOG_FILE="/opt/mac-monitor/alerts.log"
INTERVAL=10   # seconds between ARP checks
NOTIFY_CMD="" # Optional: set to "mail -s 'MAC Alert' you@example.com" or a webhook curl

# ---- Colours ---------------------------------------------------------------
RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; NC='\033[0m'

# ---- Install as systemd service --------------------------------------------
if [[ "$1" == "--install" ]]; then
  SCRIPT_PATH=$(readlink -f "$0")
  cat > /etc/systemd/system/arp-monitor.service << EOF
[Unit]
Description=ARP/MAC Spoofing Monitor
After=network.target

[Service]
ExecStart=/usr/bin/bash ${SCRIPT_PATH} ${IFACE}
Restart=always
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now arp-monitor
  echo -e "${GREEN}Service installed and started.${NC}"
  echo "  View logs: journalctl -fu arp-monitor"
  echo "  Alert log: ${LOG_FILE}"
  exit 0
fi

# ---- Setup -----------------------------------------------------------------
mkdir -p /opt/mac-monitor
touch "$DB_FILE" "$LOG_FILE"

log() {
  local LEVEL=$1; shift
  local MSG="[$(date '+%Y-%m-%d %H:%M:%S')] [$LEVEL] $*"
  echo -e "$MSG" | tee -a "$LOG_FILE"
  # Optional: send notification
  if [[ -n "$NOTIFY_CMD" && "$LEVEL" == "ALERT" ]]; then
    echo "$MSG" | eval "$NOTIFY_CMD" 2>/dev/null || true
  fi
}

log "INFO" "=== ARP Monitor started | Interface: $IFACE ==="
log "INFO" "Database: $DB_FILE | Alert log: $LOG_FILE"

# Check dependencies
for cmd in arp ip; do
  if ! command -v "$cmd" &>/dev/null; then
    log "ERROR" "Required command '$cmd' not found. Install net-tools / iproute2."
    exit 1
  fi
done

# ---- Main loop -------------------------------------------------------------
while true; do
  # Use 'ip neigh' (modern) with arp fallback
  ARP_OUTPUT=$(ip neigh show dev "$IFACE" 2>/dev/null | grep -v FAILED || arp -n -i "$IFACE" 2>/dev/null | tail -n +2)

  while IFS= read -r line; do
    # ip neigh format: IP dev IFACE lladdr MAC state STATE
    # arp format:      IP (hostname) at MAC [ether] on IFACE
    if echo "$line" | grep -q "lladdr"; then
      IP=$(echo "$line" | awk '{print $1}')
      MAC=$(echo "$line" | awk '{print $5}')
    else
      IP=$(echo "$line" | awk '{print $1}')
      MAC=$(echo "$line" | grep -oE '([0-9a-f]{2}:){5}[0-9a-f]{2}')
    fi

    [[ -z "$IP" || -z "$MAC" ]] && continue
    [[ "$IP" == *"/"* ]] && continue   # skip CIDR lines

    KNOWN_MAC=$(grep "^$IP " "$DB_FILE" | awk '{print $2}')
    KNOWN_TIME=$(grep "^$IP " "$DB_FILE" | awk '{print $3, $4}')

    if [[ -z "$KNOWN_MAC" ]]; then
      # Brand new device
      log "INFO" "${GREEN}NEW DEVICE${NC}   IP=$IP  MAC=$MAC"
      echo "$IP $MAC $(date '+%Y-%m-%d %H:%M:%S')" >> "$DB_FILE"

    elif [[ "$KNOWN_MAC" != "$MAC" ]]; then
      # MAC changed for a known IP — high confidence spoof indicator
      log "ALERT" "${RED}*** SPOOF ALERT ***${NC}  IP=$IP  was=$KNOWN_MAC  now=$MAC  (first seen: $KNOWN_TIME)"
      # Update to new MAC with timestamp
      sed -i "s|^$IP .*|$IP $MAC $(date '+%Y-%m-%d %H:%M:%S') [WAS:$KNOWN_MAC]|" "$DB_FILE"
    fi

  done <<< "$ARP_OUTPUT"

  sleep "$INTERVAL"
done
