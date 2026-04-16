# MAC Address Firewall Lab

Layer 2 MAC address-based firewall lab with ebtables rules, ARP monitoring, and captive portal for unauthorized devices.

## Overview

- **ebtables MAC Filtering** - Whitelist/blacklist MAC addresses at bridge level
- **ARP Monitoring** - Real-time detection of unauthorized devices
- **Captive Portal** - HTTP redirect page for blocked devices
- **Master Guide** - Step-by-step documentation

## Files

- ebtables-mac-rules.sh - ebtables MAC address filtering rules
- rp-monitor.sh - ARP monitoring and alerting service
- captive-portal-page.html - Captive portal for blocked devices
- MAC-Firewall-Lab-Guide.md - Comprehensive lab guide

## Quick Start

1. Edit ebtables-mac-rules.sh with authorized MACs
2. Run sudo bash ebtables-mac-rules.sh
3. Start sudo bash arp-monitor.sh
4. Deploy captive portal HTML to web server

See [MAC-Firewall-Lab-Guide.md](MAC-Firewall-Lab-Guide.md) for full walkthrough.

## Prerequisites

- Linux with bridge networking
- ebtables package
- arp-scan utilities
- Root/sudo access

## Author

**NetworkThinkTank Labs** - [GitHub](https://github.com/NetworkThinkTank-Labs)
