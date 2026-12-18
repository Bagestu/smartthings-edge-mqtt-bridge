# SmartThings Edge MQTT bridge for Home Assistant

Keep your SmartThings hub as the Zigbee and Z-Wave radio. Switch compatible devices without re-pairing or adding a radio to Home Assistant (HA).

**Why this fork?** [Samsung announced changes to cloud API plans and limits](https://blog.smartthings.com/smartthings-updates/smartthings-api-additional-details-for-developers-and-business-partners/). I wanted everyday controls and automations to keep working on my LAN. SmartThings Edge runs Lua drivers on the hub. This fork adds MQTT to those drivers so routine commands and events take this path:

**Device ↔ SmartThings hub ↔ MQTT broker ↔ Home Assistant**

You still need a Samsung account and internet access to set up and distribute drivers. Cloud services and remote access keep their own dependencies. Test offline behavior before relying on it.

> **Maintainer note.** I'm a developer. I used AI extensively (“vibe coding”) and personally reviewed, analysed and tested the changes in this fork. The devices and automations I've migrated work in my Home Assistant installation. Your hardware, firmware and network may behave differently. This unofficial community project is provided **as is, without warranties of any kind**. See [LICENSE](LICENSE).

## Start with one light or plug

This is a technical, self-hosted setup. Try a noncritical device first. Keep its original driver installed and record its name, settings and HA entity IDs. Back up HA before migrating automations.

### 1. Prepare MQTT

- Connect [Home Assistant's MQTT integration](https://www.home-assistant.io/integrations/mqtt/) to a broker reachable from the hub. Enable discovery with the default `homeassistant` prefix.
- Create a dedicated, non-admin broker account per driver. Disable anonymous access. **This bridge uses plaintext MQTT (QoS 0, no TLS).** Use a trusted, isolated LAN. Never expose port 1883 to the internet or reuse another password.
- Restrict each account to its own topics. See the [ACL example below](#broker-permissions). Preserve access for HA and other existing clients.

### 2. Build one driver

Install [Git](https://git-scm.com/downloads), [Python 3](https://www.python.org/downloads/) and the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli). Run these commands in **Windows PowerShell**, one line at a time in the same window. Start in a short, writable folder.

~~~powershell
git clone https://github.com/Bagestu/smartthings-edge-mqtt-bridge.git
Set-Location smartthings-edge-mqtt-bridge
python -m venv .venv
$Python = ".\.venv\Scripts\python.exe"
& $Python -m pip install PyYAML
git clone -c core.longpaths=true --depth 1 https://github.com/SmartThingsCommunity/SmartThingsEdgeDrivers.git vendor/SmartThingsEdgeDrivers
~~~

Find the current driver in **SmartThings → device → ⋮ → Driver**. Choose the matching source folder, for example `zigbee-switch`, `zwave-switch` or `zwave-sensor`. See [other build targets](deploy-list.txt).

~~~powershell
$Driver = "zigbee-switch"
& $Python build.py "vendor/SmartThingsEdgeDrivers/drivers/SmartThings/$Driver" --public
~~~

Wait for `OK` and check the output path. **Always use `--public` for this guide.** It keeps credentials out of the package. It does not publish anything by itself.

### 3. Install on your hub

Follow [Samsung's driver channel guide](https://developer.smartthings.com/docs/devices/hub-connected/driver-channels/). Sign in when prompted. Create your own channel once, then select that channel and your hub during enrollment. Skip these two commands on subsequent builds.

~~~powershell
smartthings edge:channels:create
smartthings edge:channels:enroll
~~~

Run `smartthings edge:channels` to find your channel ID. Package the driver:

~~~powershell
$ChannelId = Read-Host "Your channel ID"
smartthings edge:drivers:package ".\build\public\${Driver}-mqtt" --channel $ChannelId
~~~

Wait about 90 seconds. Select your channel, hub and driver when prompted.

~~~powershell
smartthings edge:drivers:install
smartthings edge:drivers:installed
~~~

Compare the installed version with the package output. A channel assignment alone doesn't confirm the hub is running that version. Repeat the build and install steps for each driver family.

### 4. Connect one device

1. In SmartThings, open **device → ⋮ → Driver → Select a different driver**. Choose the matching **(MQTT Bridge)** variant. If it isn't offered, stop and check compatibility.
2. Open **device → ⋮ → Settings**. Enter the **broker's LAN IP**, port (usually `1883`), username and password. Do not enter the hub IP.
3. Configure **one device per driver**. Devices using that driver share a connection. If several have a host configured, the first by device ID wins.
4. In HA, open **Settings → Devices & services → MQTT**. Look for **ST Bridge** and your device. Check that a physical change updates HA, then switch from HA and confirm the physical result.

### 5. Migrate safely

- **Two similar entries?** A multichannel module may expose a parent light and a working child switch. Test each endpoint. A suffix such as `1` or `_2` alone proves nothing. Keep the parent until you understand its role.
- **Moving from a light to a switch?** Use a switch group, `switch.turn_on` and `switch.turn_off`. Replace light-specific triggers with state transitions. A switch entity cannot dim.
- Check dashboard buttons, long presses, helper groups, scenes, scripts, device targets and automation conditions. Keep disabled copies for rollback. Avoid running two copies at once.
- Test with the WAN disconnected and LAN available, then after a broker restart. Keep the cloud integration until all dependencies are accounted for.
- **Rollback:** select the original driver in SmartThings, restore the previous HA targets and re-enable only the original routines.

## Troubleshooting

<details>
<summary>Missing devices, failed commands or old versions</summary>

| Symptom | First check |
|---|---|
| No ST Bridge device | Check the broker log for a connection from the hub. Verify IP, firewall, credentials and ACLs. Diagnostics appear only after a successful connection. |
| State works but control fails | Check the command topic permissions and the selected endpoint. Compare physical, SmartThings and HA control. |
| Old version still installed | Verify the channel, allow time for propagation and run `smartthings edge:drivers:install` again. |
| Need driver logs | Run `smartthings edge:drivers:logcat` on the same LAN. Redact logs before sharing. |

</details>

## Broker permissions

<details>
<summary>Generate and review a Mosquitto ACL</summary>

Copy the [sample manifest](examples/acl-manifest.example.json). Edit the copy **before generating rules**. Supply the broker username, package key, SmartThings device IDs, components and capabilities for your devices. Never add passwords.

~~~powershell
Copy-Item examples/acl-manifest.example.json bridge.local.json
notepad bridge.local.json
~~~

After saving, preview the rules:

~~~powershell
& $Python scripts/generate_acl.py bridge.local.json
~~~

Review and merge the output into your [Mosquitto access controls](https://mosquitto.org/man/mosquitto-conf-5.html). The generator covers bridge accounts only. Replacing the complete ACL could disconnect other clients. Update rules when devices or profiles change. Keep old discovery permissions until cleanup finishes. Alarm and motion-mirror extensions need separate rules.

Keep local files private. The repository ignores `*.local.json`, `*.local.acl`, `.st-bridge.json` and `build/`. Never share private builds, credentials, invitations, device IDs or unredacted logs.

</details>

<details>
<summary>Driver internals, supported examples and optional drivers</summary>

## How it works

Every Edge driver gets the `st_bridge` module attached (one line before `driver:run()`):

- Each capability event the driver emits is also published to MQTT, retained:
  `stb/<device_id>/<component>/<capability>/<attribute>`.
- HA commands arrive on `stbc/<device_id>/<component>/<capability>/<command>` and are injected into the
  driver's capability dispatcher.
- Home Assistant entities are created with **MQTT discovery** from the device profile:
  light, switch, cover, binary_sensor, sensor, event (buttons), button (refresh).
- The hub-side "native" handlers are disabled, because with them the hub would emit events without
  running the Lua code, and the bridge would never see them.
- Every driver also gets a diagnostic device in HA, "ST Bridge <driver>": online, memory, uptime,
  events, commands, MQTT reconnects, and sanitized warning/error summaries (`… last log`).
  This is useful because the hub's own log is only reachable on the LAN.
- Per-device availability: mains-powered switches (plugs, relays, lamps) that stay silent get a
  refresh after 10 minutes, and become `unavailable` in HA after 20 minutes without an answer.
  Battery devices, covers and sensors follow bridge availability. Mains devices with refresh
  start unavailable until a driver event is observed and keep being probed while offline.
  The per-device **MQTT device availability** setting optionally enables faster checks:
  refresh after 30 seconds, offline after 60 seconds. Conservative 10/20-minute timings
  remain the default. A shared 10-second maintenance tick checks which probes are due.

## Drivers

Public builds are named "<original name> (MQTT Bridge)". They install **next to** the original
driver (different package key), so you can switch devices one by one and switch back at any time.

| Driver | Based on | Typical devices |
|---|---|---|
| Zigbee Switch (MQTT Bridge) | SmartThings `zigbee-switch` | Zigbee bulbs, plugs, IKEA, Aqara switches |
| Zigbee Button | SmartThings `zigbee-button` | IKEA remotes, buttons |
| Zigbee Contact | SmartThings `zigbee-contact` | door/window sensors |
| Zigbee Humidity Sensor | SmartThings `zigbee-humidity-sensor` | temperature/humidity sensors |
| Zigbee Window Treatment | SmartThings `zigbee-window-treatment` | Zigbee blinds |
| Z-Wave Switch | SmartThings `zwave-switch` | Z-Wave relays, plugs, dimmers |
| Z-Wave Sensor | SmartThings `zwave-sensor` | Z-Wave door/motion sensors |
| Z-Wave Window Treatment | SmartThings `zwave-window-treatment` | Qubino Flush Shutter etc. |
| Zigbee Switch Mc | Mariano `zigbee-switch-v6.5` | SONOFF/eWeLink lamps and plugs, Xiaomi plugs |
| Zigbee Light Multifunction Mc | Mariano `zigbee-light-multifunction-v6` | color/CT bulbs, GLEDOPTO controllers |
| Zigbee Motion Sensor Mc | Mariano `zigbee-motion-sensor-v4` | SONOFF SNZB-06P, Aqara/Xiaomi motion |
| Zigbee Contact Mc | Mariano `zigbee-contact-mc-v3` | Aqara door sensors |
| Z-Wave Switch and Child Mc | Mariano `zwave-switch-mc-v4-childs-edge-config` | Qubino Flush 1/2 relays (2 channels) |
| STHM Bridge | own driver | SmartThings Home Monitor state + arming from HA (see below) |
| HA Motion Mirror | own driver | Home Assistant motion sensors as local SmartThings devices (see below) |

Small fixes on top of upstream are in `patches/` (for example: original Xiaomi `lumi.sensor_motion`
support, GLEDOPTO GL-C-007 white channel, Qubino 2-channel relay false "on" reports, Qubino Flush
Shutter "did not start" guard). LAN devices (Cast, Sonos, Shelly, …) and Matter devices are not
part of this, because Home Assistant has native local integrations for them.

## Own drivers

### STHM Bridge

A virtual LAN device that mirrors the SmartThings Home Monitor state (`armedAway` / `armedStay` /
`disarmed`), as a sensor in HA. It also gives HA an `alarm_control_panel`. Edge drivers cannot read or
change STHM, so:

- three SmartThings rules (Rules API, condition: location attribute `Security`) call `setSthmState`
  on the device;
- arming from HA sets a "request" attribute for 5 s, and SmartThings app routines
  ("if STHM request is …") do the actual arming. Disarming needs the PIN set in the device settings,
  so a bare MQTT message cannot disarm (3 wrong PINs → 5 minutes lockout).

The device has to be created as a hub-local virtual device with the virtual devices API
(`executionTarget: LOCAL`). See the comments in `drivers/sthm-bridge/src/init.lua`. This driver needs some
SmartThings API work to set up; the other drivers do not.

### HA Motion Mirror

Shows Home Assistant motion sensors as local SmartThings motion sensors, so the SmartThings app and STHM
can use sensors that HA receives directly (e.g. an alarm panel moved to ESPHome). HA publishes retained
messages:

```
stmirror/<key>/label    "Kitchen motion (HA)"   -> the device is created on first sight
stmirror/<key>/motion   "active" / "inactive"
```

The devices only have the standard `motionSensor` capability, so they cannot be switched from
anywhere: only HA changes them. The driver needs one device to start: create a hub-local virtual device
with this driver once, and delete it after the mirrored devices appear.

</details>

<details>
<summary>Development, testing and upstream patches</summary>

Command validation, retained-command replay protection, MQTT session isolation, discovery
cleanup and scoped ACL tooling are adapted from
[JoanManel's PR #1](https://github.com/JoanManel/smartthings-edge-mqtt-bridge/pull/1)
at `8c7491bc846f473e4daef21e6d7b24853c684c41`. Pilot-specific builds are not included.
Outgoing MQTT queues are bounded; publishers yield to the writer when full, with a
10-second stall timeout. Regression coverage includes 160-device discovery bursts.

CI runs the Lua 5.3/5.4 suites, Python ACL/profile tests and isolated Mosquitto integration.
It does not deploy to a hub. Hardware validation is still required before broad rollout.

`build.py` works on a copy of the upstream driver: it applies `patches/<driver>/patch.json`, disables
the native handlers, adds the bridge modules and the broker settings to every profile, and attaches
the bridge. `deploy-list.txt` lists the drivers available as build targets. The patches check that every
replaced text occurs exactly once, so an upstream change cannot silently break a patch.

MQTT discovery cleanup does not persist across restarts. Check diagnostics for pending removals. Never publish a private build, which embeds broker credentials.

Offline tests (Lua 5.3 on [fengari](https://github.com/fengari-lua/fengari), SmartThings `lua_libs`
from the SmartThingsEdgeDrivers releases in `vendor/lua_libs/`):

```
npm i fengari
node test/run.js                              # bridge
node test/run.js test/public_broker_test.lua  # broker from device settings
```

</details>

## License and credits

Forked from [patyiandras/smartthings-edge-mqtt-bridge](https://github.com/patyiandras/smartthings-edge-mqtt-bridge). See [NOTICE](NOTICE) for attribution.

Apache License 2.0, see `LICENSE` and `NOTICE`. The drivers are built from
[SmartThingsEdgeDrivers](https://github.com/SmartThingsCommunity/SmartThingsEdgeDrivers)
(© SmartThings, Apache 2.0) and [Edge-Drivers-Beta](https://github.com/Mariano-Github/Edge-Drivers-Beta)
(© Mariano Colmenarejo, Apache 2.0). All credit for the device support goes to them. This project only
adds the MQTT bridge and the patches listed above.
