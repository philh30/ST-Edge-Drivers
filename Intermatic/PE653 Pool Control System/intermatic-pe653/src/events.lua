-- Copyright 2022 philh30
-- Licensed under the Apache License, Version 2.0

local log = require "log"
local capabilities = require "st.capabilities"
local map = require "cap_ep_map"
local capdefs = require "capabilitydefs"
local child_manager = require "child-manager"

local events = {}

local event_types = {
  [0x20] = {
    [0x03] = 'BASIC REPORT: ',
  },
  [0x31] = {
    [0x05] = 'SENSOR MULTILEVEL REPORT: ',
  },
  [0x43] = {
    [0x03] = 'THERMOSTAT SETPOINT REPORT: ',
    [0x05] = 'THERMOSTAT SETPOINT SUPPORTED REPORT: ',
    [0x0A] = 'THERMOSTAT SETPOINT CAPABILITIES REPORT: ',
  },
  [0x60] = {
    [0x06] = 'MULTI CHANNEL CMD ENCAP',
  },
  [0x70] = {
    [0x06] = 'CONFIGURATION REPORT: ',
  },
  [0x72] = {
    [0x05] = 'MANUFACTURER SPECIFIC REPORT: ',
    [0x07] = 'MANUFACTURER DEVICE SPECIFIC REPORT: ',
  },
  [0x85] = {
    [0x03] = 'ASSOCIATION REPORT: ',
    [0x06] = 'ASSOCIATION GROUPINGS REPORT: ',
    [0x0C] = 'ASSOCIATION SPECIFIC GROUP REPORT: ',
  },
  [0x86] = {
    [0x12] = 'VERSION REPORT: ',
    [0x16] = 'CAPABILITIES REPORT: ',
  },
  [0x91] = {
    [0x84] = 'MANUFACTURER PROPRIETARY 84 REPORT: ',
    [0x87] = 'MANUFACTURER PROPRIETARY 87 REPORT: ',
  },
}

--- @param device st.zwave.Device
function events.firmware_event(device,event)
  local curr_fw = device:get_field('FIRMWARE')
  if curr_fw ~= event.state then
    log.debug('Storing firmware version ' .. event.state)
    device:set_field('FIRMWARE', event.state, {persist = true})
  end
  local comp = map.GET_COMP(device,event.type)
  if comp then
    device:emit_component_event(device.profile.components[comp],map.EP_MAP[event.type].cap({ value = event.state .. '' }))
  end
end

--- @param device st.zwave.Device
function events.expansion_version_event(device,event)
  local curr_fw = device:get_field('EXP_VERSION')
  if curr_fw ~= event.state then
    log.debug('Storing expansion version ' .. event.state)
    device:set_field('EXP_VERSION', event.state, {persist = true})
  end
end

--- @param device st.zwave.Device
function events.basic_event(device,event)
  local comp = map.GET_COMP(device,event.type)
  if comp then
    device:emit_component_event(device.profile.components[comp],map.EP_MAP[event.type].cap({ value = map.EP_MAP[event.type][event.state] }))
  end
  
  -- Update child device if this is a circuit switch event
  if event.type then
    local ep_match = event.type:match("^switch(%d)$")
    if ep_match then
      local circuit_num = tonumber(ep_match)
      child_manager.update_circuit_child(device, circuit_num, event.state)
    end
  end
end

--- @param device st.zwave.Device
function events.unit_event(device,event)
  local comp = map.GET_COMP(device,event.type)
  if comp then
    device:emit_component_event(device.profile.components[comp],map.EP_MAP[event.type].cap({ value = event.state, unit = map.EP_MAP[event.type].unit }))
  end
  
  -- Update child temp sensors
  if event.type == 'waterTemp' then
    child_manager.update_temp_child(device, 'water', event.state)
  elseif event.type == 'airTemp' then
    child_manager.update_temp_child(device, 'air', event.state)
  elseif event.type == 'solarTemp' then
    child_manager.update_temp_child(device, 'solar', event.state)
  end
end

--- @param device st.zwave.Device
function events.raw_event(device,event)
  local comp = map.GET_COMP(device,event.type)
  if comp then
    device:emit_component_event(device.profile.components[comp],map.EP_MAP[event.type].cap({ value = event.state }))
  end
end

--- @param device st.zwave.Device
function events.string_event(device,event)
  local comp = map.GET_COMP(device,event.type)
  if comp then
    device:emit_component_event(device.profile.components[comp],map.EP_MAP[event.type].cap({ value = event.state .. '' }))
  end
end

--- @param device st.zwave.Device
function events.schedule_event(device,event)
  local comp = map.GET_COMP(device,'scheduleTime')
  local curr_param = device:get_latest_state(comp,capdefs.schedule.name,'schedule') - 100
  if comp then
    if curr_param == event.param then
      device:emit_component_event(device.profile.components[comp],map.EP_MAP['scheduleTime'].cap({ value = (event.state or '99:99-99:99') }))
      device:emit_component_event(device.profile.components[comp],capdefs.scheduleTime.capability.parameter({ value = event.param }))
    end
  end
end

--- @param device st.zwave.Device
function events.no_action_event(device,event)

end

--- @param device st.zwave.Device
function events.post_event(device,cmd_cls,cmd_id,update)
  log.trace(event_types[cmd_cls][cmd_id])
  if update then
    for _, event in ipairs(update) do
      if event.type == 'scheduleTime' then
        log.trace('---------- ' .. event.type .. ' ' .. event.desc .. ' : ' .. (event.state or 'Not scheduled'))
        if map.EP_MAP[event.type] then events[map.EP_MAP[event.type].handler](device,event) end
      elseif event.state then
        log.trace('---------- ' .. event.type .. ' : ' .. (event.desc or event.state))
        if map.EP_MAP[event.type] then events[map.EP_MAP[event.type].handler](device,event) end
      else
        log.trace('---------- ' .. event.type .. ' : Nil state reported')
      end
    end
  else
    log.trace('---------- No events reported')
  end
end

return events
