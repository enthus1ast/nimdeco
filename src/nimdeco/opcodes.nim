# Registry of Deco business-v2 opcodes — READ side only, ported from
# `pydeco/src/pydeco/opcodes.py` (READ table).
#
# Deliberately excludes pydeco's WRITE table: nimdeco is a read-only client.
# The write opcodes live on the device (SET/ADD/MODIFY/REMOVE next to each GET)
# but are not reachable through this library -- see transport.request's guard.

import std/algorithm
import std/strutils

type
  Op* = tuple
    name: string
    code: int                     ## business opcode
    category: string              ## system / network / wifi / clients / ...
    description: string
    resultKeys: seq[string]       ## result keys observed live (may be empty)

const ReadOps*: seq[Op] = @[
  ("system_info", 0x4001, "system", "System info: group, mode, components, status (filtered read)", @["group_data", "operation_mode", "component_list", "working_status"]),
  ("wan_lan_status", 0x4004, "network", "WAN/LAN status (IP, DNS, MTU, ping)", @["wan", "lan"]),
  ("ipv6", 0x4006, "network", "IPv6 enable", @["enable_ipv6"]),
  ("wifi_bands_info", 0x4009, "wifi", "Radio info (2.4/5/6 GHz)", @["band5_1", "band6", "band2_4"]),
  ("device_list", 0x400F, "devices", "Deco units in the mesh", @["device_list", "speed_diagnose"]),
  ("speedtest", 0x4010, "network", "Internet speed test results", @["down_speed", "up_speed", "ping_time", "last_speed_test_time"]),
  ("client_list", 0x4012, "clients", "Client list (filterable)", @["client_list", "max_count"]),
  ("client_list_speed", 0x4014, "clients", "Per-client throughput", @["client_list_speed"]),
  ("blocked_list", 0x4018, "clients", "Blocked client list (BLOCKED_LIST_GET)", @["client_list", "max_count"]),
  ("led_schedule", 0x401A, "system", "LED schedule / night mode", @["schedule", "enable", "enable_night_mode", "led_individual_control"]),
  ("messages", 0x4028, "system", "Notifications / messages", @["message_list"]),
  ("iot_scan", 0x4040, "iot", "IoT device scan", @["scan_status", "iot_client_list"]),
  ("rooms", 0x4050, "home", "Rooms / spaces", @["space_count_max", "space_list"]),
  ("scenes", 0x4070, "automation", "Scenes", @["scene_list", "action_count_max"]),
  ("tasks", 0x4080, "automation", "Scheduled tasks / automations", @["task_list"]),
  ("operation_mode", 0x40A0, "network", "Router/AP mode", @["mode", "modeList"]),
  ("reservations", 0x40C0, "dhcp", "DHCP address reservations", @["reservation_list"]),
  ("ddns", 0x40D0, "network", "DDNS", @["ddns_enable", "ddns_info"]),
  ("iptv_vlan", 0x420D, "network", "VLAN / IPTV", @["vlan"]),
  ("lan_ip", 0x4211, "network", "LAN IP, mask, DNS", @["lan_ip", "dns_server_ip"]),
  ("dhcp_server", 0x4213, "dhcp", "DHCP server (range, gateway)", @["start_ip", "end_ip", "gateway"]),
  ("wps", 0x4215, "wifi", "WPS", @["wps_list", "scanning_time"]),
  ("ieee_802_11r", 0x4208, "wifi", "802.11r fast roaming", @["enable"]),
  ("qos_bandwidth", 0x4219, "network", "Bandwidth / QoS", @["upstream_bandwidth", "downstream_bandwidth"]),
  ("beamforming", 0x421B, "wifi", "Beamforming", @["enable"]),
  ("sip_alg", 0x421D, "network", "SIP ALG helper", @["enable"]),
  ("monthly_report", 0x4222, "system", "Monthly report manager", @["enable"]),
  ("mac_clone", 0x4226, "network", "MAC clone settings", @["clone_mode"]),
  ("dns_servers", 0x4228, "network", "DNS server selection", @["type", "is_auto", "multi_server_list", "single_server_list"]),
  ("permissions", 0x4229, "system", "Permission profiles", @["permission_profile", "manager_role_list"]),
  ("dhcp_leases", 0x423D, "dhcp", "Active DHCP leases", @["client_lease"]),
  ("fixed_wan_port", 0x4242, "network", "Fixed WAN port selection (FIXED_WAN_PORT_GET)", @["fixed_wan_port", "linked_port", "port_list"]),
  ("upnp", 0x424A, "network", "UPnP", @["enable"]),
  ("port_forwarding", 0x40B0, "network", "Port forwarding rules (PORT_FORWARDING_LIST_GET)", @["port_forwarding_list"]),
  ("homeshield", 0x4267, "security", "HomeShield (IoT/intrusion/web protection)", @["iot_protection", "intrusion_prevention", "web_protection"]),
  ("network_quality", 0x4265, "network", "Network quality scan result", @["network_quality"]),
  ("parental_controls", 0x4270, "security", "Parental controls (owners, lists)", @["owner_list", "black_list_max_count"]),
  ("family_time", 0x4278, "security", "Parental pause / family time state (FAMILY_TIME_GET)", @["end_timestamp", "client_list", "enable", "remaining_time"]),
  ("timezone", 0x427C, "system", "Time zone", @["tz_region", "time", "timezone"]),
  ("auto_update", 0x427E, "system", "Automatic firmware update", @["enable_auto_update"]),
  ("app_block_list", 0x428B, "security", "App block list (paginated)", @["app_block_list"]),
  ("cloud_service_state_check", 0x428F, "system", "Cloud service state check", @[]),
  ("mac_clone_client_list", 0x4293, "security", "MAC clone client list (MAC_CLONE_CLIENT_LIST_GET)", @["client_list"]),
  ("static_routes", 0x4294, "network", "Static routes", @["route_static_list", "max_count"]),
  ("system_routes", 0x4298, "network", "System routing table", @["route_system_list"]),
  ("reboot_schedule", 0x42E0, "system", "Scheduled reboot", @["enable", "setting"]),
  ("wifi_bands", 0x42F0, "wifi", "Wi-Fi band settings", @["band5", "band6", "band2_4"]),
  ("device_led_category", 0x42F7, "system", "LED category per device", @[]),
  ("firmware", 0x4301, "system", "Available firmware", @["fw_list"]),
  ("client_isolation", 0x4302, "wifi", "Client isolation", @["enable"]),
  ("time_machine", 0x432B, "automation", "Scheduled profiles (time machine)", @["time_machine_list"]),
  ("wireless_link", 0x4318, "wifi", "Wireless link (backhaul) status", @["band2_4"]),
  ("device_resource_info", 0x4317, "devices", "Per-device resource info (filtered)", @[]),
  ("device_list_speed", 0x422F, "clients", "Per-device speed query (filtered)", @[]),
  ("vpn_client_info", 0x4370, "network", "VPN client info (VPN_CLIENT_INFO_GET)", @["enable", "client_access", "server_setting"]),
  ("dpi_qos", 0x4378, "network", "QoS / DPI (per-app bandwidth)", @["most_used_apps", "dpi_qos_mode_info", "upstream_bandwidth"]),
  ("privacy_policy", 0x4385, "system", "Accepted privacy policies", @["accepted_pp_list"]),
  ("usb_scan", 0x4380, "usb", "USB scan", @["scan_time"]),
  ("usb_devices", 0x4381, "usb", "Connected USB devices", @["usb_device_list", "state"]),
  ("usb_sharing", 0x4383, "usb", "USB sharing servers (media/Samba)", @["authentication", "server_list"]),
  ("tss_device_list", 0x43BB, "system", "TSS device list", @[]),
  ("mlo", 0x43B0, "wifi", "Multi-Link Operation (Wi-Fi 7)", @["mlo", "config_spec"]),
  ("cameras", 0x43BE, "home", "Cameras (local/home mode)", @["local_only_mode", "home_mode"]),
  ("doh", 0x43D0, "security", "Secure DNS (DoH)", @["enable", "config"]),
  ("doh_dot_server_test", 0x43D3, "security", "DoH/DoT server reachability test", @[]),
  ("internet_backup", 0x43E0, "network", "Internet backup access (enable, client_access, hotspot_list, speed_limit)", @["enable", "client_access", "hotspot_list", "speed_limit"]),
  ("vpn_discover", 0x43E2, "network", "VPN client discovery", @["hotspot_list", "max_discover_time"]),
  ("vpn_config", 0x4360, "network", "VPN server configuration", @["vpn_server", "server_config", "server_list"]),
  ("family_care", 0x4330, "security", "Family care / HomeShield parental", @["family_care"]),
  ("access_control_mode", 0x4401, "security", "Access control mode, guest access, new-device notify", @["access_control_mode", "guest_network_access", "new_device_notify"]),
  ("access_control_white_list", 0x4403, "security", "Access control client list (white or block list)", @["client_list", "max_count"]),
  ("access_control_apply_list", 0x4406, "security", "Per-client internet access state (apply list)", @["client_list", "max_count"]),
  ("blocked_period", 0x43C4, "security", "Camera blocked time periods (read-only)", @["blocked_period"]),
]

# Codes whose response was observed live on a real Deco (read-only session,
# ported from pydeco.LIVE_CONFIRMED_READ). Reads outside this set were inferred
# from the opcode table but never seen on the wire.
const LiveConfirmedRead*: array[66, int] = [
  0x4001, 0x4004, 0x4006, 0x4009, 0x400F, 0x4012, 0x4014, 0x4018, 0x401A,
  0x4028, 0x4040, 0x4050, 0x4070, 0x4080, 0x40A0, 0x40B0, 0x40C0, 0x40D0,
  0x4208, 0x420D, 0x4211, 0x4213, 0x4219, 0x421B, 0x421D, 0x4222, 0x4226,
  0x4229, 0x422F, 0x423D, 0x4242, 0x424A, 0x4265, 0x4267, 0x4270, 0x4278,
  0x427C, 0x427E, 0x428B, 0x428F, 0x4293, 0x4294, 0x42E0, 0x42F0, 0x42F7,
  0x4301, 0x4302, 0x4317, 0x4318, 0x432B, 0x4330, 0x4370, 0x4378, 0x4380,
  0x4381, 0x4383, 0x4385, 0x43B0, 0x43BB, 0x43BE, 0x43C4, 0x43D0, 0x43D3,
  0x43E0, 0x4401, 0x4403,
]


proc findOp*(name: string): Op =
  ## Look a read opcode up by its pydeco/app name (case-insensitive).
  let want = name.toLowerAscii()
  for op in ReadOps:
    if op.name == want:
      return op
  result = ("", -1, "", "", @[])

proc findOp*(code: int): Op =
  for op in ReadOps:
    if op.code == code:
      return op
  result = ("", -1, "", "", @[])

proc categories*(): seq[string] =
  ## Distinct category names present in ReadOps, sorted.
  var seen: seq[string] = @[]
  for op in ReadOps:
    if op.category notin seen:
      seen.add(op.category)
  seen.sort()
  result = seen

func isLiveConfirmed*(op: Op): bool = op.code in LiveConfirmedRead
