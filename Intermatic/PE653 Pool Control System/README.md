# SmartThings Edge Driver for Intermatic PE653 Pool Control

[Product Website](https://www.intermatic.com/Product/PE653)

[Driver Folder](intermatic-pe653)

## Overview

This driver provides full SmartThings control of the Intermatic PE653 Z-Wave pool/spa controller. It supports two modes — **Configuration** and **Operation** — toggled in device settings. Child devices are automatically created and removed based on the active profile, giving each circuit and temperature sensor its own standalone SmartThings device for use in automations and routines.

*This driver has been tested on firmware version 3.4.*

---

## Modes

### Configuration Mode
Shown on first install. Provides full setup access:

- Z-Wave parameter configuration (pool/spa type, pump type, booster pump)
- Schedule management (view and edit — requires PE653 calendar module)
- Temperature offset adjustment components (water, air, solar)
- All settings: profile selection, child device creation toggles, timezone, DST, setpoint scale, Z-Wave delay

Switch to **Operation Mode** when setup is complete for a cleaner daily-use view.

### Operation Mode
A streamlined view matching your specific hardware profile. Shows:

- Active mode indicator (Pool / Spa / Service / Timeout)
- Water temperature
- Circuit switches (only those present in your profile)
- Heater setpoint controls (if profile includes a heater)
- Variable speed pump controls (if profile includes VSP)
- Air / Solar temperature (if present in profile)

**Settings available in operation mode:** timezone offset, daylight savings time, water/air/solar temperature offsets, thermostat setpoint scale, and Z-Wave delay. Switch back to configuration mode to change profile selection or child device settings.

---

## Child Devices

When an operation profile is active, the driver automatically creates standalone child devices for each circuit switch and temperature sensor in that profile:

- Appear as independent SmartThings devices (e.g. `Pool Controller Circuit 1`, `Pool Controller Pool Water Temp`)
- Update their state whenever the parent receives a Z-Wave report or proprietary 0x84 event
- Available individually in SmartThings automations, routines, and rules
- Automatically deleted when switching to configuration mode; re-created when switching back to an operation profile

Child device creation is controlled by preferences in configuration mode:

| Preference | Effect |
|---|---|
| Create Child Switches | One switch device per circuit in the profile |
| Create Child Temp Sensors | One temperature sensor per probe in the profile |
| Create Child Heater | A thermostat child device for heater control |

> **Physically tested:** Child circuit switches (circuits 1, 3, 5) and temperature child devices (water, air) were verified on real hardware using profile `P_-SSS__-_-_-WA_`. Creation, deletion, and state sync all confirmed working.
>
> **Not physically tested (implemented):** Heater child device, solar temperature child, and VSP child devices — code is in place but could not be verified due to hardware limitations.

---

## Z-Wave Optimization

The driver includes an intelligent Z-Wave traffic optimizer that detects actual device capabilities from stored configuration parameters (pump type, heater presence, spa mode, booster pump) and only polls the parameters relevant to the current hardware.

**How it works:**
- On init, reads stored Z-Wave fields (`OP_MODE_2`, `FIREMAN`, `POOL_SPA_CONFIG`) to detect VSP, heater, spa, and booster pump presence
- Builds a trimmed refresh command list — skipping heater, VSP, or spa queries if those hardware options are absent
- Basic refresh: operation mode, temperature offsets, freeze control — plus heater/VSP/spa only if detected
- Full config refresh: all of the above, plus booster pump and heater setpoint parameters
- `should_process_param()` gate prevents processing incoming reports for unconfigured hardware

**Traffic reduction:**
- Standard driver sends ~13 configuration queries per refresh cycle (every 10 minutes)
- Optimized driver sends only what the hardware needs — for a single-speed pump with no heater/VSP, this saves approximately **315,000 Z-Wave messages per year**

> **Physically tested** on pool-only, single-speed pump, no heater, no VSP hardware. Optimizer correctly skips VSP and heater parameters and logs the traffic savings on init.

---

## Profiles

Profile names follow the format `PS-SSSSS-V-H-WAS` to represent installed capabilities.

| Position | Meaning |
|---|---|
| `P` / `_` | Pool mode present / absent |
| `S` / `_` | Spa mode present / absent |
| `SSSSS` | Circuits 1–5 (`S` = present, `_` = absent) |
| `V` / `_` | Variable Speed Pump present / absent |
| `H` / `_` | Heater present / absent |
| `W` `A` `S` / `_` | Water / Air / Solar temperature probes |

**Available profiles:**

| Profile | Description | Tested |
|---|---|:---:|
| `P_-SSS__-_-_-WA_` | Pool, circuits 1/3/5, water+air temps | ✅ Hardware |
| `P_-SSSS_-_-H-WA_` | Pool, circuits 1–4, heater, water+air temps | Code only |
| `P_-SSSS_-_-H-WAS` | Pool, circuits 1–4, heater, all temps | Code only |
| `P_-SSSSS-_-_-WA_` | Pool, all 5 circuits, water+air temps | Code only |
| `P_-SSSSS-_-_-WAS` | Pool, all 5 circuits, all temps | Code only |
| `PS-SSS__-_-H-WAS` | Pool+Spa, circuits 1–3, heater, all temps | Code only |
| `PS-SSS__-V-H-WAS` | Pool+Spa, circuits 1–3, VSP, heater, all temps | Code only |
| `PS-SSS_S-V-_-WAS` | Pool+Spa, circuits 1–3+5, VSP, all temps | Code only |
| `PS-SSSSS-V-H-WAS` | Pool+Spa, all 5 circuits, VSP, heater, all temps | Code only |

---

## Schedule Management

Schedules (for PE653 units with a calendar module) are accessible only in **Configuration Mode**. Operation mode profiles show current schedule state as read-only. Use the **Enable Schedules** setting in configuration mode to hide schedule components entirely if your PE653 has no calendar.

> Schedule functionality was **not physically tested** — the PE653 unit used for development has no calendar module.

---

## Settings Reference

| Setting | Config Mode | Operation Mode | Notes |
|---|:---:|:---:|---|
| Operation Mode toggle | ✅ | ✅ | Switch between modes |
| Current Profile | ✅ | — | Select hardware profile |
| Create Child Switches | ✅ | — | Auto-create circuit child devices |
| Create Child Temp Sensors | ✅ | — | Auto-create temp child devices |
| Create Child Heater | ✅ | — | Auto-create heater thermostat child |
| Enable Schedules | ✅ | — | Disable if PE653 has no calendar |
| Time Zone (UTC offset) | ✅ | ✅ | –12 to +14 hours |
| Daylight Savings Time | ✅ | ✅ | Standard / DST |
| Water Temp Offset | ✅ | ✅ | –5 to +5 °F |
| Air Temp Offset | ✅ | ✅ | –5 to +5 °F |
| Solar Temp Offset | ✅ | ✅ | –5 to +5 °F |
| Thermostat Setpoint Scale | ✅ | ✅ | Alternate scale for some firmware |
| Z-Wave Delay (ms) | ✅ | ✅ | Default 1000ms, range 0–10000 |

---

## Installation

1. Install the driver using the channel invitation.
2. Follow the [PE653 pairing instructions](../PAIRING.md).
3. The device starts in **Configuration Mode**. If any values fail to populate, swipe down to refresh.
4. Update configuration options one at a time — some parameters are interrelated and setting them too quickly can cause overwrites.
5. Select a profile matching your hardware in **Settings → Current Profile**.
6. Configure child device preferences (Create Child Switches, Create Child Temp Sensors, etc.).
7. When setup is complete, switch to **Operation Mode** in Settings.
8. Force-close and reopen the SmartThings app — the app caches the preferences panel and will not show the new settings until refreshed.
9. Child devices will be created automatically and appear in your SmartThings device list within a few seconds.

---

## Live Logging
[Instructions](../../LIVELOGGING.md)
