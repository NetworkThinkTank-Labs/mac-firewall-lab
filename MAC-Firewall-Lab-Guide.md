# MAC Address Firewall Lab
## pfSense on Proxmox — Block, NAC, Captive Portal & Spoof Detection

---

## How MAC Filtering Actually Works (Key Concept)

MAC addresses live at **Layer 2 (Ethernet)**. They are stripped and replaced at every router hop. This means:

- MAC filtering only works **within the same Layer 2 segment** (your LAN bridge)
- pfSense CAN see client MACs on its LAN interface because clients are on the same Ethernet bridge
- Once traffic crosses pfSense to the internet, the source MAC becomes pfSense's WAN MAC
- This is why MAC filtering is a **LAN access control tool**, not a WAN/internet tool

**Your enforcement points in Proxmox:**

```
Internet
    │
  vmbr0 (your real LAN / WAN uplink for pfSense)
    │
┌───┴──────────────────────────────────┐
│  pfSense VM                          │
│  WAN: vmbr0   LAN: vmbr1            │
│  ↑ Sees client MACs here ↑          │
└───┬──────────────────────────────────┘
    │
  vmbr1 (isolated lab bridge — no uplink)
    │
  ┌─┴────────────────────────────────┐
  │  Client VMs (Kali, Windows, etc) │
  │  All MACs visible to pfSense     │
  └──────────────────────────────────┘

Also: Proxmox host bridge (ebtables) can filter at Layer 2
before packets even reach pfSense
```

---

## Part 1 — Proxmox Lab Network Setup

### 1.1 Create the Isolated Bridge

In Proxmox web UI:
- Node → **Network** → **Create** → **Linux Bridge**
- Name: `vmbr1`
- Bridge ports: **(leave empty — no physical uplink)**
- Comment: `Lab LAN — isolated`
- Click Create → Apply Configuration

### 1.2 Create the pfSense VM

**Download pfSense ISO:**
```
https://www.pfsense.org/download/
Choose: AMD64, DVD Image (ISO)
```

**Proxmox VM settings:**
```
General:    Name: pfsense-fw, Start at boot: Yes
OS:         Upload pfSense ISO to local storage
System:     BIOS: SeaBIOS, Machine: i440fx
Disks:      32GB on local-lvm, VirtIO
CPU:        2 cores
RAM:        2048 MB (2GB)
Network:    
  NIC 1 → vmbr0  (WAN — your real LAN / internet access)
  NIC 2 → vmbr1  (LAN — lab clients connect here)
```

**pfSense install walkthrough:**
1. Boot from ISO, accept defaults
2. Install → Auto (ZFS or UFS — UFS is fine for lab)
3. Reboot, remove ISO
4. When prompted: assign interfaces
   - WAN = `vtnet0` (first NIC = vmbr0)
   - LAN = `vtnet1` (second NIC = vmbr1)
5. Set LAN IP: `192.168.100.1/24`
6. Access web UI from a client VM: `http://192.168.100.1`
   - Default login: `admin / pfsense`

### 1.3 Create Client VMs

Each client goes on `vmbr1` only (no vmbr0 NIC):

| VM | OS | Purpose |
|---|---|---|
| client-allowed | Debian/Ubuntu | Approved device (whitelisted MAC) |
| client-blocked | Debian/Ubuntu | Device to block |
| client-spoofer | Kali | Test MAC spoofing |

---

## Part 2 — MAC-Based Web Blocking

### Method A: DHCP Deny Unknown Clients (Easiest, Most Effective)

The simplest MAC block: if pfSense won't give you an IP, you can't reach the web.

In pfSense web UI:
1. **Services → DHCP Server → LAN**
2. Scroll to **"Deny unknown clients"** → set to `Yes`
3. Under **DHCP Static Mappings**, add entries for allowed devices:

```
MAC Address:  aa:bb:cc:dd:ee:ff   (your allowed client's MAC)
IP Address:   192.168.100.10
Hostname:     allowed-client
Description:  Approved laptop
```

Any device not in the static mapping list will get **no IP address** and cannot browse the web. This is basic NAC.

**Find a VM's MAC in Proxmox:** VM → Hardware → Network Device — the MAC is shown there.

---

### Method B: Firewall Rule Blocking a Specific MAC's Web Traffic

For when you want to give a device an IP but still block HTTP/HTTPS.

pfSense's packet filter doesn't match MAC natively in GUI rules, but you can use **ebtables on the Proxmox host** for true Layer 2 MAC blocking, or use **IP aliases** (assign the blocked MAC a static IP, then block that IP's port 80/443).

**Option B1 — Block by IP (paired with static DHCP MAC binding):**
1. Give the blocked MAC a static IP via DHCP (e.g., `192.168.100.50`)
2. Create a firewall alias:
   - **Firewall → Aliases → Add**
   - Name: `BlockedDevices`
   - Type: Host(s)
   - Network: `192.168.100.50`
3. Create a firewall rule:
   - **Firewall → Rules → LAN → Add**
   - Action: **Block**
   - Source: `BlockedDevices` alias
   - Destination: any
   - Protocol: TCP
   - Destination Port Range: HTTP (80) to HTTPS (443)
   - Description: `Block web access for blocked MAC devices`
   - **Move this rule ABOVE the default allow-all rule**

**Option B2 — True Layer 2 MAC block via ebtables on Proxmox host:**

Run this on the **Proxmox host shell** (not inside a VM):

```bash
# Block a specific MAC from passing through vmbr1
# Replace aa:bb:cc:dd:ee:ff with the target MAC

# Drop all traffic FROM this MAC on the lab bridge
ebtables -A FORWARD -i vmbr1 -s aa:bb:cc:dd:ee:ff -j DROP

# To also block traffic TO this MAC:
ebtables -A FORWARD -i vmbr1 -d aa:bb:cc:dd:ee:ff -j DROP

# Verify rules:
ebtables -L

# Make persistent across reboots (Debian/Proxmox):
apt install ebtables
# Add the above lines to /etc/network/if-up.d/ebtables or use iptables-save equivalent
```

This blocks at the Ethernet bridge level — the VM never even receives the packet.

---

## Part 3 — NAC Simulation (Approve/Deny by MAC)

Network Access Control: only pre-approved MACs get network access at all.

### pfSense DHCP-based NAC

1. **Services → DHCP Server → LAN**
2. Set **"Deny unknown clients"** to `Yes`
3. Add every approved device as a Static Mapping (MAC → IP pairs)
4. Optional: set a very short lease time (60 seconds) so stale leases expire fast

**To test:** Boot `client-blocked` VM — it should get no IP and fail to browse.

### Proxmox Bridge-Level NAC with ebtables (Stricter)

This blocks at the bridge before DHCP even sees the device:

```bash
# On Proxmox host — whitelist approach:

# 1. Set default policy to DROP on forward chain
ebtables -P FORWARD DROP

# 2. Allow only specific MACs
ebtables -A FORWARD -s aa:bb:cc:dd:ee:11 -j ACCEPT   # allowed-client
ebtables -A FORWARD -s aa:bb:cc:dd:ee:22 -j ACCEPT   # pfSense LAN MAC (important!)

# 3. Allow ARP through (needed for MAC resolution to work)
ebtables -A FORWARD -p ARP -j ACCEPT

# Check:
ebtables -L

# IMPORTANT: Add pfSense's LAN interface MAC to the allowlist or it will lock itself out
```

---

## Part 4 — Captive Portal

A captive portal intercepts all web traffic from new clients and forces them through a login or acceptance page before granting internet access. pfSense has this built in.

### 4.1 Enable Captive Portal

1. **Services → Captive Portal → Add Zone**
   - Zone name: `labportal`
   - Interface: `LAN`
   
2. **Zone Configuration:**
   - Enable Captive Portal: ✓
   - Maximum concurrent connections: `50`
   - Idle timeout: `60` (minutes)
   - Hard timeout: `480` (minutes)
   - Authentication Method: `Local User Manager` (or No Authentication for simple accept page)

3. **MAC Passthrough (whitelist specific MACs to bypass portal):**
   - Scroll to **"Allowed IP Addresses"** or **"Allowed Hostnames"**
   - Under **MAC Pass-through**, add trusted MACs:
   ```
   aa:bb:cc:dd:ee:ff   → Description: Trusted laptop (bypass portal)
   ```

4. **Custom Portal Page (optional):**
   Upload a custom HTML file. Minimal example:
   ```html
   <!DOCTYPE html>
   <html>
   <body>
     <h1>Lab Network — Accept Terms</h1>
     <p>This is a monitored lab network.</p>
     <form method="post" action="$PORTAL_ACTION$">
       <input type="hidden" name="redirurl" value="$PORTAL_REDIRURL$">
       <input type="hidden" name="zone" value="$PORTAL_ZONE$">
       <button type="submit">Accept & Connect</button>
     </form>
   </body>
   </html>
   ```
   The `$PORTAL_ACTION$` and `$PORTAL_ZONE$` variables are replaced by pfSense.

5. **Test:** Boot a new client VM — it should hit the portal page when opening any website.

---

## Part 5 — MAC Spoofing Detection

MAC spoofing = a device changes its MAC to impersonate another device or bypass a MAC block. Detection relies on watching for ARP table inconsistencies.

### 5.1 How MAC Spoofing Works (Lab Demo)

On `client-spoofer` (Kali), change MAC to impersonate the blocked device:
```bash
# Show current MAC
ip link show eth0

# Bring interface down, spoof MAC, bring back up
ip link set eth0 down
ip link set eth0 address aa:bb:cc:dd:ee:ff   # the blocked MAC
ip link set eth0 up

# Verify
ip link show eth0
```

### 5.2 Arpwatch — Classic MAC/IP Pair Monitor

Install on a Linux VM on vmbr1 (or on the Proxmox host watching vmbr1):

```bash
apt install arpwatch -y

# Configure: edit /etc/arpwatch.conf or pass flags
# Monitor vmbr1 interface, send alerts to local syslog
arpwatch -i vmbr1 -u arpwatch -f /var/lib/arpwatch/vmbr1.dat

# View log
tail -f /var/log/syslog | grep arpwatch
```

**Arpwatch alerts you when:**
- A new MAC/IP pair appears (new station)
- A known IP changes its MAC (flip flop — strong spoofing indicator)
- A known MAC appears with a new IP (reused old address)

### 5.3 Custom ARP Monitoring Script

Save as `/opt/mac-monitor/arp-watch.sh` on a monitoring VM:

```bash
#!/usr/bin/env bash
# ============================================================
# ARP / MAC Spoofing Monitor
# Watches the ARP table and alerts on MAC/IP mismatches
# Usage: bash arp-watch.sh [interface]
# ============================================================

IFACE=${1:-eth0}
DB_FILE="/opt/mac-monitor/known-macs.db"
LOG_FILE="/opt/mac-monitor/alerts.log"
INTERVAL=10   # seconds between checks

mkdir -p /opt/mac-monitor
touch "$DB_FILE" "$LOG_FILE"

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"
}

log "=== ARP Monitor started on $IFACE ==="

while true; do
  # Read current ARP table
  while IFS= read -r line; do
    # Parse: IP (MAC) at interface
    IP=$(echo "$line" | awk '{print $1}')
    MAC=$(echo "$line" | grep -oE '([0-9a-f]{2}:){5}[0-9a-f]{2}')

    [[ -z "$IP" || -z "$MAC" ]] && continue

    # Look up this IP in our database
    KNOWN_MAC=$(grep "^$IP " "$DB_FILE" | awk '{print $2}')

    if [[ -z "$KNOWN_MAC" ]]; then
      # New device
      log "NEW DEVICE:  IP=$IP  MAC=$MAC"
      echo "$IP $MAC" >> "$DB_FILE"

    elif [[ "$KNOWN_MAC" != "$MAC" ]]; then
      # MAC changed for a known IP — possible spoof!
      log "*** SPOOF ALERT ***  IP=$IP  was=$KNOWN_MAC  now=$MAC"
      # Update database
      sed -i "s/^$IP .*/$IP $MAC/" "$DB_FILE"
    fi

  done < <(arp -n -i "$IFACE" 2>/dev/null | tail -n +2)

  sleep "$INTERVAL"
done
```

Run it as a service:
```bash
chmod +x /opt/mac-monitor/arp-watch.sh

# Create systemd service
cat > /etc/systemd/system/arp-monitor.service << 'EOF'
[Unit]
Description=ARP/MAC Spoofing Monitor
After=network.target

[Service]
ExecStart=/opt/mac-monitor/arp-watch.sh eth0
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now arp-monitor
journalctl -fu arp-monitor
```

### 5.4 pfSense ARP Table + Static ARP Entries

For devices that must not spoof their IP/MAC pairing:

1. **Diagnostics → ARP Table** — live view of all MAC/IP pairs pfSense sees
2. **Services → DHCP Server → Static Mappings** → set the IP/MAC pair
3. Enable **"ARP Table Static Entry"** on the static mapping — pfSense pins the ARP entry and alerts/drops packets with mismatched ARP responses

---

## Part 6 — Other Real-World Uses for MAC Filtering

### IoT Segmentation
Put all IoT devices (cameras, smart plugs, etc.) on a separate VLAN/bridge. Create a MAC-based allowlist — only known IoT device MACs can exist on that VLAN. Any unknown MAC triggers an alert (could be a rogue device).

### Parental Controls Simulation
Use DHCP static mappings to give kids' devices predictable IPs, then use time-based firewall rules in pfSense (Firewall → Rules → Schedule) to block their IPs from internet access during homework/sleep hours.

### Rogue Device Detection
Run arpwatch or your ARP monitor script on the LAN bridge. Any MAC that appears that isn't in your known-devices list fires an alert — could be an unauthorized device plugged into a switch port.

### MAC Spoofing Bypass Lab (Red Team Practice)
Deliberately set up a MAC block, then practice bypassing it:
```bash
# Find an allowed MAC from ARP table (passive recon)
arp -n

# Clone it
ip link set eth0 down
ip link set eth0 address <cloned_mac>
ip link set eth0 up
dhclient eth0   # get the IP the real device has
```
This demonstrates why MAC filtering alone is not a strong security control — it must be paired with 802.1X or certificate-based auth for real NAC.

### 802.1X Lab (Advanced)
Full enterprise NAC using FreeRADIUS + pfSense + managed switch (or Proxmox bridge with 802.1X support). Each device must authenticate with a certificate or credentials before the port is activated. This is how corporate networks truly enforce NAC.

---

## Lab Attack/Defense Scenario Checklist

| Scenario | Attack | Defense |
|---|---|---|
| MAC block bypass | Spoof an allowed MAC | Static ARP + arpwatch alerts |
| Rogue device | Plug in unknown MAC | DHCP deny unknown + arpwatch |
| Captive portal bypass | Spoof a portal-whitelisted MAC | Combine MAC + user auth |
| DHCP starvation | Flood DHCP with random MACs (Yersinia) | DHCP snooping + rate limiting |
| ARP poisoning (MITM) | Arpspoofing / ettercap | Dynamic ARP Inspection (pfSense + switch) |

---

## Quick Reference Commands

```bash
# Show ARP table (Linux)
arp -n
ip neigh show

# Change MAC (Linux)
ip link set eth0 down
ip link set eth0 address XX:XX:XX:XX:XX:XX
ip link set eth0 up

# Watch ARP in real time
watch -n 2 'arp -n'

# ebtables — list rules on Proxmox bridge
ebtables -L

# pfSense shell — show ARP table
arp -an

# Scan for all MACs on subnet (from Kali)
nmap -sn 192.168.100.0/24
arp-scan --interface=eth0 192.168.100.0/24
```
