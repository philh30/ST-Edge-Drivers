-- Copyright 2022 philh30
-- Licensed under the Apache License, Version 2.0

local get = require "get_constants"
local evt = require "events"
local map = require "cap_ep_map"
local active = require "active_mode"
local zwave_optimizer = require "zwave-optimizer"
local child_manager = require "child-manager"
local capabilities = require "st.capabilities"

local man_prop = {}

--- Handler for ManufacturerProprietary:Report 0x84 Event
---
--- @param device st.zwave.Device
--- @param payload st.zwave.Command.payload
function man_prop.process84Event(device,payload)
	local vspmap = { [0] = 0, [1] = 1, [2] = 2, [4] = 3, [8] = 4 }
	local vspSpeed = vspmap[payload[get.VSP_SPEED_84(device)]]
	local vspRPM = (vspSpeed == 0) and 0 or (device:get_field("VSP_SPD_SETTING_" .. vspSpeed) or 0)
	local poolSpa = get.EXPANSION_5043(device) and (((payload[get.POOL_SPA_MODE_84(device)] & 0x01) == 0) and 'on' or 'off') or (((payload[get.SWITCHES_84(device)] & 0x08) ~= 0) and 'on' or 'off')
	local pool_comp = map.GET_COMP(device,'thermostatSetpointPool')
	local spa_comp = map.GET_COMP(device,'thermostatSetpointSpa')
	local pool_setpoint = pool_comp and device:get_latest_state(pool_comp,'thermostatHeatingSetpoint','heatingSetpoint') or 0
	local spa_setpoint = spa_comp and device:get_latest_state(spa_comp,'thermostatHeatingSetpoint','heatingSetpoint') or 0
	local switch1 = ((payload[get.SWITCHES_84(device)] & 1) ~= 0) and 'on' or 'off'
	local switch2 = ((payload[get.SWITCHES_84(device)] & 2) ~= 0) and 'on' or 'off'
	local cooldown = (payload[get.COOLDOWN_ACTIVE_84(device)] ~= 0) and 'on' or 'off'
	local cooldownTimer = {raw=payload[get.COOLDOWN_TIMER_L_84(device)] * 256 + payload[get.COOLDOWN_TIMER_S_84(device)]}
	cooldownTimer.minutes = math.floor(cooldownTimer.raw / 60)
	cooldownTimer.seconds = cooldownTimer.raw - cooldownTimer.minutes * 60
	cooldownTimer.formatted = cooldownTimer.minutes and (cooldownTimer.minutes .. ':' .. ((cooldownTimer.seconds < 10) and '0' or '') .. cooldownTimer.seconds) or nil
	
	-- Extract temperature values
	local w_temp = (payload[get.WATER_TEMP_84(device)] >= 0) and payload[get.WATER_TEMP_84(device)] or payload[get.WATER_TEMP_84(device)] + 255
	local a_temp = (payload[get.AIR_TEMP_FREEZE_84(device)] >= 0) and payload[get.AIR_TEMP_FREEZE_84(device)] or payload[get.AIR_TEMP_FREEZE_84(device)] + 255
	local s_temp = (payload[get.AIR_TEMP_SOLAR_84(device)] >= 0) and payload[get.AIR_TEMP_SOLAR_84(device)] or payload[get.AIR_TEMP_SOLAR_84(device)] + 255
	
	-- Update child temperature devices
	child_manager.update_temp_child(device, 'water', w_temp)
	child_manager.update_temp_child(device, 'air', a_temp)
	child_manager.update_temp_child(device, 'solar', s_temp)
	
	-- Update child circuit switches
	child_manager.update_circuit_child(device, 1, switch1)
	child_manager.update_circuit_child(device, 2, switch2)
	child_manager.update_circuit_child(device, 3, ((payload[get.SWITCHES_84(device)] & 4) ~= 0) and 'on' or 'off')
	child_manager.update_circuit_child(device, 4, ((payload[get.SWITCHES_84(device)] & 8) ~= 0) and 'on' or 'off')
	child_manager.update_circuit_child(device, 5, ((payload[get.SWITCHES_84(device)] & 16) ~= 0) and 'on' or 'off')
	
	local update = {
		{ type = 'firmwareVersion', state = payload[get.VER_MAIN_MAJOR_84(device)] .. '.' .. payload[get.VER_MAIN_MINOR_84(device)]},
		{ type = 'switch1', state = switch1},
		{ type = 'switch2', state = switch2},
		{ type = 'switch3', state = ((payload[get.SWITCHES_84(device)] & 4) ~= 0) and 'on' or 'off'},
		{ type = 'switch4', state = ((payload[get.SWITCHES_84(device)] & 8) ~= 0) and 'on' or 'off'},
		{ type = 'switch5', state = ((payload[get.SWITCHES_84(device)] & 16) ~= 0) and 'on' or 'off'},
		{ type = 'vsp1', state = ((payload[get.VSP_SPEED_84(device)] & 1) ~= 0) and 'on' or 'off'},
		{ type = 'vsp2', state = ((payload[get.VSP_SPEED_84(device)] & 2) ~= 0) and 'on' or 'off'},
		{ type = 'vsp3', state = ((payload[get.VSP_SPEED_84(device)] & 4) ~= 0) and 'on' or 'off'},
		{ type = 'vsp4', state = ((payload[get.VSP_SPEED_84(device)] & 8) ~= 0) and 'on' or 'off'},
		{ type = 'vspSpeed', state = vspSpeed},
		{ type = 'vspRPM', state = vspRPM},
		{ type = 'poolSpaMode', state = poolSpa},
		active.mode(device,{ poolSpa = (poolSpa == 'on') and 'spa' or 'pool', switch1 = switch1, switch2 = switch2, vsp = vspSpeed, cooldown = cooldown }),
		{ type = 'activeSetpoint', state = (poolSpa == 'off' and pool_setpoint or spa_setpoint) },
		{ type = 'heater', state = (not get.EXPANSION_5043(device)) and (((payload[get.SWITCHES_84(device)] & 0x10) ~= 0) and 'on' or 'off') or nil},
		{ type = 'heaterCooldown', state = cooldown},
		{ type = 'heaterCooldownTimer', state = cooldownTimer.formatted},
		{ type = 'waterTemp', state = w_temp},
		{ type = 'airTemp', state = a_temp},
		{ type = 'solarTemp', state = s_temp},
		{ type = 'clock', state = string.format('%02d',payload[get.CLOCK_HOUR_84(device)]) .. ':' .. string.format('%02d',payload[get.CLOCK_MINUTE_84(device)])},
	}
	evt.post_event(device,0x91,0x84,update)
end

--- Handler for ManufacturerProprietary:Report 0x87 Event
---
--- @param device st.zwave.Device
--- @param payload st.zwave.Command.payload
function man_prop.process87Event(device,payload)
	local update = {
		{ type = 'expansionVersion', state = payload[get.VER_EXP_MAJOR_87] .. '.' .. payload[get.VER_EXP_MINOR_87]},
		{ type = 'heater', state = get.EXPANSION_5043(device) and (((payload[get.HEATER_87] & 0x04) ~= 0) and 'on' or 'off') or nil},
	}
	evt.post_event(device,0x91,0x87,update)
end

return man_prop
