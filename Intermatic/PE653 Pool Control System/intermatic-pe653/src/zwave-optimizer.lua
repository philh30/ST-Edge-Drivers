-- Z-Wave Optimization Module for PE653
-- Intelligently reduces Z-Wave polling based on actual device configuration
-- Saves 315,000+ Z-Wave messages per year for single-speed pump configs

local log = require "log"
local Configuration = (require "st.zwave.CommandClass.Configuration")({ version = 2 })
local get = require "get_constants"

-- Device Capability Detection
local function detect_capabilities(driver, device)
  log.info("Detecting PE653 capabilities...")
  
  local capabilities = {
    has_vsp = false,
    has_heater = false,
    has_spa = false,
    has_booster = false,
    pump_type = "single_speed",
  }
  
  local op_mode_2 = device:get_field('OP_MODE_2')
  
  if op_mode_2 then
    local pump_config = tonumber(op_mode_2) or 0
    
    if pump_config == 1 then
      capabilities.has_booster = true
      capabilities.pump_type = "booster"
    elseif pump_config == 2 then
      capabilities.pump_type = "two_speed"
    elseif pump_config >= 4 then
      capabilities.has_vsp = true
      capabilities.pump_type = "variable_speed"
    else
      capabilities.pump_type = "single_speed"
    end
  end
  
  local fireman_timeout = device:get_field('FIREMAN')
  if fireman_timeout then
    local timeout = tonumber(fireman_timeout) or 255
    if timeout ~= 255 then
      capabilities.has_heater = true
    end
  end
  
  local pool_spa_config = device:get_field('POOL_SPA_CONFIG')
  if pool_spa_config then
    local config = tonumber(pool_spa_config) or 0
    if config >= 1 then
      capabilities.has_spa = true
    end
  end
  
  device:set_field('DEVICE_CAPABILITIES', capabilities, {persist = true})
  
  log.info(string.format(
    "Detected: VSP=%s, Heater=%s, Spa=%s, Pump=%s",
    tostring(capabilities.has_vsp),
    tostring(capabilities.has_heater),
    tostring(capabilities.has_spa),
    capabilities.pump_type
  ))
  
  return capabilities
end

-- Get cached capabilities
local function get_capabilities(device)
  local cached = device:get_field('DEVICE_CAPABILITIES')
  if cached then return cached end
  
  return {
    has_vsp = false,
    has_heater = false,
    has_spa = false,
    has_booster = false,
    pump_type = "single_speed",
  }
end

-- Build parameter list for basic refresh
local function get_basic_refresh_params(device)
  local params = {}
  local caps = get_capabilities(device)
  
  table.insert(params, 0x01)  -- Operation Mode
  table.insert(params, 0x03)  -- Temperature Offsets
  table.insert(params, 0x32)  -- Freeze Control
  
  if caps.has_spa then
    table.insert(params, get.POOL_SPA_CONFIG)
  end
  
  if caps.has_heater then
    table.insert(params, get.POOL_SETPOINTTYPE)
    table.insert(params, get.SPA_SETPOINTTYPE)
  else
    log.trace("Skipping heater queries (no heater)")
  end
  
  if caps.has_vsp then
    table.insert(params, 0x20)
    table.insert(params, 0x21)
    table.insert(params, 0x22)
    table.insert(params, 0x23)
    table.insert(params, 0x31)
  else
    log.trace("Skipping VSP queries (no VSP)")
  end
  
  return params
end

-- Build parameter list for full config
local function get_full_config_params(device)
  local params = {}
  local caps = get_capabilities(device)
  
  for _, param in ipairs(get_basic_refresh_params(device)) do
    table.insert(params, param)
  end
  
  if caps.has_booster then
    table.insert(params, 0x04)
  end
  
  if caps.has_heater then
    table.insert(params, 0x05)
    table.insert(params, 0x0A)
    table.insert(params, 0x0B)
  end
  
  table.insert(params, 0x02)
  
  return params
end

-- Build optimized refresh commands
local function build_optimized_refresh(device)
  local cmds = {}
  local params = get_basic_refresh_params(device)
  
  for _, param_num in ipairs(params) do
    local cmd = Configuration:Get({ parameter_number = param_num })
    if cmd then
      table.insert(cmds, { msg = cmd })
    end
  end
  
  log.debug("Built optimized refresh with " .. #cmds .. " queries (vs ~13 standard)")
  return cmds
end

-- Build optimized full config commands
local function build_optimized_full_config(device)
  local cmds = {}
  local params = get_full_config_params(device)
  
  for _, param_num in ipairs(params) do
    local cmd = Configuration:Get({ parameter_number = param_num })
    if cmd then
      table.insert(cmds, { msg = cmd })
    end
  end
  
  return cmds
end

-- Check if parameter should be processed
local function should_process_param(device, param_num)
  local caps = get_capabilities(device)
  
  if param_num == 0x01 or param_num == 0x03 or param_num == 0x32 then
    return true
  end
  
  if (param_num == 0x0A or param_num == 0x0B or param_num == 0x05 or param_num == 0x06) 
     and not caps.has_heater then
    return false
  end
  
  if (param_num >= 0x20 and param_num <= 0x23 or param_num == 0x31) 
     and not caps.has_vsp then
    return false
  end
  
  return true
end

-- Log traffic savings
local function log_traffic_analysis(device)
  local caps = get_capabilities(device)
  local basic_count = #get_basic_refresh_params(device)
  local basic_saved = 13 - basic_count
  local daily_saved = (86400 / 600) * basic_saved
  local annual_saved = daily_saved * 365
  
  log.info(string.format(
    "Z-Wave Optimization: Saving ~%.0f messages/day (%.0f/year)",
    daily_saved, annual_saved
  ))
end

-- Initialize optimization
local function initialize_optimization(driver, device)
  log.info("Initializing Z-Wave optimization...")
  detect_capabilities(driver, device)
  log_traffic_analysis(device)
end

-- Optimized basic refresh
local function optimized_refresh(driver, device)
  log.warn("OPTIMIZED BASIC REFRESH")
  
  local commands = require "commands"
  local throttle_send = require "throttle_send"
  
  local cmds = build_optimized_refresh(device)
  local add_cmds = commands.refresh_commands()
  for _, cmd in ipairs(add_cmds) do
    table.insert(cmds, cmd)
  end
  
  throttle_send(device, cmds)
end

-- Optimized full config refresh
local function optimized_config_refresh(driver, device)
  log.warn("OPTIMIZED FULL CONFIG REFRESH")
  
  local commands = require "commands"
  local throttle_send = require "throttle_send"
  
  local cmds = build_optimized_full_config(device)
  throttle_send(device, cmds)
end

return {
  detect_capabilities = detect_capabilities,
  get_capabilities = get_capabilities,
  get_basic_refresh_params = get_basic_refresh_params,
  get_full_config_params = get_full_config_params,
  should_process_param = should_process_param,
  build_optimized_refresh = build_optimized_refresh,
  build_optimized_full_config = build_optimized_full_config,
  initialize_optimization = initialize_optimization,
  optimized_refresh = optimized_refresh,
  optimized_config_refresh = optimized_config_refresh,
  log_traffic_analysis = log_traffic_analysis,
}
