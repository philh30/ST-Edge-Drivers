-- Copyright 2022 philh30 modernized 2026
-- Licensed under the Apache License, Version 2.0

local capabilities = require "st.capabilities"
local ZwaveDriver = require "st.zwave.driver"
local defaults = require "st.zwave.defaults"
local cc = require "st.zwave.CommandClass"
local log = require "log"
local capdefs = require "capabilitydefs"
local config_cmd_handlers = require "config_cmd_handlers"

-- Z-Wave Command Classes
local Basic = require "st.zwave.CommandClass.Basic"
local SwitchBinary = require "st.zwave.CommandClass.SwitchBinary"
local SwitchAll = require "st.zwave.CommandClass.SwitchAll"
local SensorMultilevel = require "st.zwave.CommandClass.SensorMultilevel"
local ThermostatSetpoint = require "st.zwave.CommandClass.ThermostatSetpoint"
local MultiInstance = require "st.zwave.CommandClass.MultiInstance"
local Configuration = require "st.zwave.CommandClass.Configuration"
local ManufacturerSpecific = require "st.zwave.CommandClass.ManufacturerSpecific"
local Powerlevel = require "st.zwave.CommandClass.Powerlevel"
local Clock = require "st.zwave.CommandClass.Clock"
local Association = require "st.zwave.CommandClass.Association"
local Version = require "st.zwave.CommandClass.Version"

local utilities = require "utilities"
local cc_handlers = require "cc_handlers"
local commands = require "commands"
local throttle_send = require "throttle_send"
local get = require "get_constants"
local map = require "cap_ep_map"
local zwave_optimizer = require "zwave-optimizer"
local child_manager = require "child-manager"

-- ============================================================================
-- Device Fingerprinting
-- ============================================================================

local function can_handle_zwave(opts, driver, device, ...)
  return device:id_match(0x0005, 0x5045, 0x0653)
end

-- ============================================================================
-- Lifecycle: Device Init
-- ============================================================================

local function dev_init(driver, device)
  -- Child device init path
  if device.network_type == "DEVICE_EDGE_CHILD" then
    local key = device.parent_assigned_child_key
    log.info("Child device init fired: " .. device.label .. " key=" .. tostring(key))
    -- The SDK now has this child in its live cache. get_child_list() will work
    -- for this child from this point forward. Nothing else needed here.
    return
  end

  log.info("Initializing PE653 device: " .. device.label)

  -- Enable child device lookup by Z-Wave source channel.
  -- Child keys are "circuit1".."circuit5" (1-indexed), matching src_channel 1..5.
  device:set_find_child(function(parent, src_channel)
    return parent:get_child_by_parent_assigned_key("circuit" .. tostring(src_channel))
  end)

  -- Initialize Z-Wave optimization
  zwave_optimizer.initialize_optimization(driver, device)

  -- On driver restart, existing child devices don't re-fire their init events.
  -- The persistent "created_children" field in child-manager tracks what exists,
  -- so sync_children won't re-create them. Run a delayed sync to catch any
  -- profile mismatches after the SDK finishes its startup sequence.
  local captured_id = device.id
  device.thread:call_with_delay(2, function()
    local live_device = driver:get_device_info(captured_id)
    if live_device then
      log.info("Startup child sync for: " .. captured_id)
      child_manager.sync_children(driver, captured_id, live_device)
    end
  end)

  log.info("PE653 device initialization complete")
end

-- ============================================================================
-- Lifecycle: Preferences Changed
-- ============================================================================

local function infoChanged_handler(driver, device, event, args)
  -- Skip if this is a child device
  if device.network_type == "DEVICE_EDGE_CHILD" then
    return
  end

  log.info("Preferences changed for device: " .. device.label)

  local prefs = device.preferences or {}
  local old_mode = args and args.old_st_store and args.old_st_store.preferences and args.old_st_store.preferences.mode

  -- Map changeProfile preference keys (no dashes) to actual profile YAML names (with dashes)
  local PROFILE_KEY_TO_NAME = {
    p_ssss__hwa_  = "p_-ssss_-_-h-wa_",
    p_ssss__hwas  = "p_-ssss_-_-h-was",
    p_sssss__wa_  = "p_-sssss-_-_-wa_",
    p_sssss__was  = "p_-sssss-_-_-was",
    p_sss____wa_  = "p_-sss__-_-_-wa_",
    pssss___hwas  = "ps-sss__-_-h-was",
    pssss__vhwas  = "ps-sss__-v-h-was",
    pssss_sv_was  = "ps-sss_s-v-_-was",
    pssssssvhwas  = "ps-sssss-v-h-was",
  }

  -- Handle mode switch (configuration vs operation)
  if old_mode and old_mode ~= prefs.mode then
    log.warn("Mode changed from " .. old_mode .. " to " .. prefs.mode)

    local profile_key = prefs.changeProfile
    local new_profile = (prefs.mode == 'configuration') and "configuration-mode"
                        or PROFILE_KEY_TO_NAME[profile_key]
    if not new_profile then
      log.error("Unknown changeProfile key: " .. tostring(profile_key) .. " — cannot switch profile")
      return
    end
    log.info("Switching to profile: " .. new_profile)

    device:try_update_metadata({ profile = new_profile })

    -- Capture device ID as a plain string NOW, before the async delay.
    -- The device object is a live proxy that may return nil fields after the
    -- delay boundary. A plain string survives the async context safely.
    local captured_id = device.id
    log.debug("Captured device ID for delayed sync: " .. tostring(captured_id))

    device.thread:call_with_delay(2, function()
      -- Re-fetch a fresh live device reference inside the callback
      local live_device = driver:get_device_info(captured_id)
      if live_device then
        child_manager.sync_children(driver, captured_id, live_device)
      else
        log.error("Could not re-fetch device after delay, ID: " .. tostring(captured_id))
      end
    end)
  else
    -- First time or preference change - sync children immediately (no delay needed)
    child_manager.sync_children(driver, device.id, device)
  end

  -- Handle temperature offsets
  local water = (prefs.offsetWater or 0)
  local air = (prefs.offsetAir or 0)
  local solar = (prefs.offsetSolar or 0)

  water = (water < 0) and (256 + water) or water
  air = (air < 0) and (256 + air) or air
  solar = (solar < 0) and (256 + solar) or solar

  local offset_cmds = commands.set_config(3, 4, water * 256^3 + air * 256^2 + solar * 256)
  local refresh_cmds = commands.refresh_commands()
  for _, cmd in ipairs(refresh_cmds) do
    table.insert(offset_cmds, cmd)
  end
  throttle_send(device, offset_cmds)
end

--- Handle switch on/off commands (parent and child devices)
local function set_switch(driver, device, command)
  local target_device = device
  local endpoint = 1

  -- If this is a child device, route to parent
  if device.network_type == "DEVICE_EDGE_CHILD" then
    target_device = device:get_parent_device()
    -- Child key is "circuit1".."circuit5" — extract the number
    local circuit_num = tonumber(device.parent_assigned_child_key:match("%d+"))
    endpoint = circuit_num or 1

    -- Emit event on child for immediate feedback
    device:emit_event(capabilities.switch.switch(command.command))
  else
    -- Parent device command routing
    if command.component == "main" then
      endpoint = 1
    elseif map.CAP_MAP[command.component] and map.CAP_MAP[command.component][command.capability] ~= 'poolSpaMode' then
      endpoint = map.INSTANCE_KEY[map.CAP_MAP[command.component][command.capability]] or 1
    end
  end

  -- Build and send command
  local cmds = commands.set_channel_state(endpoint, command.command)
  local refresh = commands.refresh_commands()
  for _, c in ipairs(refresh) do
    table.insert(cmds, c)
  end
  throttle_send(target_device, cmds)
end

--- Handle thermostat setpoint changes
local function set_heating_setpoint(driver, device, command)
  local is_pool = (map.CAP_MAP[command.component] and
                   map.CAP_MAP[command.component][command.capability] == 'thermostatSetpointPool')

  local cmds = is_pool and
    commands.set_pool_setpoint(device, command.args.setpoint) or
    commands.set_spa_setpoint(device, command.args.setpoint)

  throttle_send(device, cmds)
end

--- Handle refresh command
local function handle_refresh(driver, device, command)
  log.info("Refresh command triggered")
  throttle_send(device, commands.refresh_commands())
end

-- ============================================================================
-- Driver Template
-- ============================================================================

local driver_template = {
  zwave_handlers = {
    [cc.BASIC] = {
      [Basic.REPORT] = cc_handlers.basic_report,
    },
    [cc.SWITCH_BINARY] = {
      [SwitchBinary.REPORT] = cc_handlers.switch_binary_report,
    },
    [cc.SWITCH_ALL] = {
      [SwitchAll.REPORT] = cc_handlers.switch_all_report,
    },
    [cc.SENSOR_MULTILEVEL] = {
      [SensorMultilevel.REPORT] = cc_handlers.sensor_multilevel_report,
    },
    [cc.THERMOSTAT_SETPOINT] = {
      [ThermostatSetpoint.REPORT] = cc_handlers.thermostat_setpoint_report,
      [ThermostatSetpoint.SUPPORTED_REPORT] = cc_handlers.thermostat_setpoint_supported_report,
    },
    [cc.MULTI_INSTANCE] = {
      [MultiInstance.MULTI_INSTANCE_CMD_ENCAP] = cc_handlers.multi_instance_encap,
    },
    [cc.CONFIGURATION] = {
      [Configuration.REPORT] = cc_handlers.configuration_report,
    },
    [cc.MANUFACTURER_SPECIFIC] = {
      [ManufacturerSpecific.REPORT] = cc_handlers.manufacturer_specific_report,
    },
    [cc.POWERLEVEL] = {
      [Powerlevel.REPORT] = cc_handlers.power_level_report,
    },
    [cc.CLOCK] = {
      [Clock.REPORT] = cc_handlers.clock_report,
    },
    [cc.ASSOCIATION] = {
      [Association.REPORT] = cc_handlers.association_report,
    },
    [cc.VERSION] = {
      [Version.REPORT] = cc_handlers.version_report,
      [Version.COMMAND_CLASS_REPORT] = cc_handlers.version_cc_report,
    },
    [cc.MANUFACTURER_PROPRIETARY] = {
      [0x00] = cc_handlers.manufacturer_proprietary_report,
    },
  },

  supported_capabilities = {
    capabilities.temperatureMeasurement,
    capabilities.switch,
    capabilities.refresh,
    capabilities.thermostatHeatingSetpoint,
    capabilities.thermostatOperatingState,
    capdefs.activeMode.capability,
    capdefs.activeSetpoint.capability,
    capdefs.airOffset.capability,
    capdefs.boosterPumpConfig.capability,
    capdefs.circuit1FreezeControl.capability,
    capdefs.circuit2FreezeControl.capability,
    capdefs.circuit3FreezeControl.capability,
    capdefs.circuit4FreezeControl.capability,
    capdefs.circuit5FreezeControl.capability,
    capdefs.firemanConfig.capability,
    capdefs.firmwareVersion.capability,
    capdefs.heaterFreezeControl.capability,
    capdefs.heaterSafetyConfig.capability,
    capdefs.poolSpaConfig.capability,
    capdefs.poolSpaFreezeControl.capability,
    capdefs.pumpRPM.capability,
    capdefs.pumpSpeed.capability,
    capdefs.pumpTypeConfig.capability,
    capdefs.schedule.capability,
    capdefs.scheduleTime.capability,
    capdefs.schedules.capability,
    capdefs.solarOffset.capability,
    capdefs.tempFreezeControl.capability,
    capdefs.vspFreezeControl.capability,
    capdefs.vspSpeed1.capability,
    capdefs.vspSpeed2.capability,
    capdefs.vspSpeed3.capability,
    capdefs.vspSpeed4.capability,
    capdefs.vspSpeedMax.capability,
    capdefs.waterOffset.capability,
  },

  lifecycle_handlers = {
    init = dev_init,
    infoChanged = infoChanged_handler,
  },

  capability_handlers = {
    [capabilities.switch.ID] = {
      [capabilities.switch.commands.on.NAME] = set_switch,
      [capabilities.switch.commands.off.NAME] = set_switch,
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = handle_refresh,
    },
    [capabilities.thermostatHeatingSetpoint.ID] = {
      [capabilities.thermostatHeatingSetpoint.commands.setHeatingSetpoint.NAME] = set_heating_setpoint,
    },
    [capdefs.pumpSpeed.capability.ID] = {
      [capdefs.pumpSpeed.capability.commands.setVSPSpeed.NAME] = require("commands").set_vsp,
    },
    [capdefs.schedule.capability.ID] = {
      [capdefs.schedule.capability.commands.fetchSchedule.NAME] = require("commands").fetch_schedule,
    },
    [capdefs.scheduleTime.capability.ID] = {
      [capdefs.scheduleTime.capability.commands.setScheduleTime.NAME] = require("commands").set_schedule_time,
    },
    [capdefs.poolSpaConfig.capability.ID] = {
      [capdefs.poolSpaConfig.capability.commands.setPoolSpaConfig.NAME] = config_cmd_handlers.set_pool_spa_config,
    },
    [capdefs.pumpTypeConfig.capability.ID] = {
      [capdefs.pumpTypeConfig.capability.commands.setPumpType.NAME] = config_cmd_handlers.set_pump_type_config,
    },
    [capdefs.boosterPumpConfig.capability.ID] = {
      [capdefs.boosterPumpConfig.capability.commands.setBoosterPumpConfig.NAME] = config_cmd_handlers.set_booster_pump_config,
    },
    [capdefs.firemanConfig.capability.ID] = {
      [capdefs.firemanConfig.capability.commands.setFiremanConfig.NAME] = config_cmd_handlers.set_fireman_config,
    },
    [capdefs.heaterSafetyConfig.capability.ID] = {
      [capdefs.heaterSafetyConfig.capability.commands.setHeaterSafetyConfig.NAME] = config_cmd_handlers.set_heatersafety_config,
    },
    [capdefs.vspSpeed1.capability.ID] = {
      [capdefs.vspSpeed1.capability.commands.setVspSpeedOne.NAME] = config_cmd_handlers.set_vsp_speed_config,
    },
    [capdefs.vspSpeed2.capability.ID] = {
      [capdefs.vspSpeed2.capability.commands.setVspSpeedTwo.NAME] = config_cmd_handlers.set_vsp_speed_config,
    },
    [capdefs.vspSpeed3.capability.ID] = {
      [capdefs.vspSpeed3.capability.commands.setVspSpeedThree.NAME] = config_cmd_handlers.set_vsp_speed_config,
    },
    [capdefs.vspSpeed4.capability.ID] = {
      [capdefs.vspSpeed4.capability.commands.setVspSpeedFour.NAME] = config_cmd_handlers.set_vsp_speed_config,
    },
    [capdefs.vspSpeedMax.capability.ID] = {
      [capdefs.vspSpeedMax.capability.commands.setVspSpeedMax.NAME] = config_cmd_handlers.set_vsp_speed_config,
    },
    [capdefs.tempFreezeControl.capability.ID] = {
      [capdefs.tempFreezeControl.capability.commands.setFreezeTemperature.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.circuit1FreezeControl.capability.ID] = {
      [capdefs.circuit1FreezeControl.capability.commands.setFreezeCircuitOne.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.circuit2FreezeControl.capability.ID] = {
      [capdefs.circuit2FreezeControl.capability.commands.setFreezeCircuitTwo.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.circuit3FreezeControl.capability.ID] = {
      [capdefs.circuit3FreezeControl.capability.commands.setFreezeCircuitThree.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.circuit4FreezeControl.capability.ID] = {
      [capdefs.circuit4FreezeControl.capability.commands.setFreezeCircuitFour.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.circuit5FreezeControl.capability.ID] = {
      [capdefs.circuit5FreezeControl.capability.commands.setFreezeCircuitFive.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.vspFreezeControl.capability.ID] = {
      [capdefs.vspFreezeControl.capability.commands.setVspFreeze.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.heaterFreezeControl.capability.ID] = {
      [capdefs.heaterFreezeControl.capability.commands.setHeaterFreeze.NAME] = config_cmd_handlers.set_freeze_config,
    },
    [capdefs.poolSpaFreezeControl.capability.ID] = {
      [capdefs.poolSpaFreezeControl.capability.commands.setPoolSpaFreezeCycle.NAME] = config_cmd_handlers.set_freeze_config,
    },
  },

  NAME = "intermatic-pe653",
  can_handle = can_handle_zwave,
}

defaults.register_for_default_handlers(driver_template, driver_template.supported_capabilities)
local poolcontrol = ZwaveDriver("intermatic-pe653", driver_template)
poolcontrol:run()