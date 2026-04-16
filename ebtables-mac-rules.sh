#!/usr/bin/env bash
# ============================================================
#  ebtables MAC Filtering Rules — Run on Proxmox HOST
#  Operates at Layer 2 (Ethernet bridge) — before pfSense sees traffic
#
#  Modes:
#    blacklist  — block specific MACs, allow everything else (default)
#    whitelist  — only allow specific MACs, drop everything else
#    clear      — remove all ebtables rules
#    show       — display current rules
#
#  Usage:
#    bash ebtables-mac-rules.sh blacklist
#    bash ebtables-mac-rules.sh whitelist
#    bash ebtables-mac-rules.sh clear
#    bash ebtables-mac-rules.sh show
# ============================================================
set -euo pipefail

BRIDGE="vmbr1"     # The Proxmox bridge to apply rules on
MODE=${1:-show}

# ---- Edit these lists -------------------------------------------------------

# MACs to BLOCK (blacklist mode)
BLOCKED_MACS=(
  "aa:bb:cc:dd:ee:01"    # Blocked client 1
  "aa:bb:cc:dd:ee:02"    # Blocked client 2
)

# MACs to ALLOW (whitelist mode — all others are dropped)
ALLOWED_MACS=(
  "aa:bb:cc:dd:ee:11"    # pfSense LAN interface  ← ALWAYS include this!
  "aa:bb:cc:dd:ee:22"    # Allowed client 1
  "aa:bb:cc:dd:ee:33"    # Allowed client 2
)

# -----------------------------------------------------------------------------

check_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Must run as root."
    exit 1
  fi
}

check_ebtables() {
  if ! command -v ebtables &>/dev/null; then
    echo "Installing ebtables..."
    apt-get install -y ebtables
  fi
}

flush_rules() {
  echo "[*] Flushing existing ebtables rules on $BRIDGE..."
  ebtables -F FORWARD 2>/dev/null || true
  ebtables -P FORWARD ACCEPT
  echo "    Done."
}

apply_blacklist() {
  echo "[*] Applying BLACKLIST mode on bridge $BRIDGE..."
  flush_rules
  for MAC in "${BLOCKED_MACS[@]}"; do
    echo "    Blocking: $MAC"
    ebtables -A FORWARD -i "$BRIDGE" -s "$MAC" -j DROP
    ebtables -A FORWARD -i "$BRIDGE" -d "$MAC" -j DROP
  done
  echo "[✓] Blacklist applied. All other traffic is allowed."
}

apply_whitelist() {
  echo "[*] Applying WHITELIST mode on bridge $BRIDGE..."
  echo "    WARNING: This will drop ALL traffic except listed MACs."
  echo "    Make sure pfSense LAN MAC is in ALLOWED_MACS or you will lose access!"
  echo ""
  read -rp "    Continue? (yes/no): " confirm
  [[ "$confirm" != "yes" ]] && echo "Aborted." && exit 0

  flush_rules

  # Allow ARP through (required for MAC resolution)
  ebtables -A FORWARD -p ARP -j ACCEPT
  echo "    Allowing ARP"

  # Allow whitelisted MACs
  for MAC in "${ALLOWED_MACS[@]}"; do
    echo "    Allowing: $MAC"
    ebtables -A FORWARD -s "$MAC" -j ACCEPT
    ebtables -A FORWARD -d "$MAC" -j ACCEPT
  done

  # Drop everything else
  ebtables -P FORWARD DROP
  echo "[✓] Whitelist applied. All unlisted MACs are blocked."
}

show_rules() {
  echo "=== Current ebtables FORWARD rules ==="
  ebtables -L FORWARD --Lc 2>/dev/null || echo "(no rules or ebtables not installed)"
  echo ""
  echo "=== Default policy ==="
  ebtables -L FORWARD | head -2
}

persist_rules() {
  # Save rules so they survive reboot
  PERSIST_SCRIPT="/etc/network/if-up.d/ebtables-mac-filter"
  cat > "$PERSIST_SCRIPT" << 'SCRIPT'
#!/bin/bash
# Re-apply ebtables rules on interface up
/usr/sbin/ebtables-restore < /etc/ebtables.rules 2>/dev/null || true
SCRIPT
  chmod +x "$PERSIST_SCRIPT"
  ebtables --atomic-save || ebtables-save > /etc/ebtables.rules 2>/dev/null || true
  echo "[✓] Rules saved to /etc/ebtables.rules and will restore on boot."
}

# ---- Main ------------------------------------------------------------------
check_root
check_ebtables

case "$MODE" in
  blacklist)
    apply_blacklist
    persist_rules
    ;;
  whitelist)
    apply_whitelist
    persist_rules
    ;;
  clear)
    flush_rules
    echo "[✓] All ebtables rules cleared."
    ;;
  show)
    show_rules
    ;;
  *)
    echo "Usage: $0 [blacklist|whitelist|clear|show]"
    exit 1
    ;;
esac
