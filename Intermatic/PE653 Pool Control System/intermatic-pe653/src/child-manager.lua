-- Child Device Manager for PE653 Pool Control System
-- Manages creation and deletion of child devices based on active profile
--
-- Copyright 2026 - PE653 Overhaul Project
-- Licensed under the Apache License, Version 2.0

local log = require "log"
local capabilities = require "st.capabilities"

local child_manager = {}

-- Map of profile names to desired child devices
-- Keys are profile names WITHOUT dashes (as they come from preferences)
local PROFILE_CHILDREN = {
  ["configuration-mode"] = {},
  -- Your custom profile: circuits 1, 3, 5 + water + air temp
  ["p_sss____wa_"] = { "circuit1", "circuit3", "circuit5", "water", "air" },
  -- All other supported profiles
  ["ps_s____wa_"] = { "circuit2", "circuit4", "water", "air" },
  ["p_s_s___wa_"] = { "circuit2", "circuit4", "water", "air" },
  ["pss_s___wa_"] = { "circuit1", "circuit2", "circuit4", "water", "air" },
  ["p_ss_s__wa_"] = { "circuit1", "circuit2", "circuit4", "water", "air" },
  ["psss_s__wa_"] = { "circuit1", "circuit2", "circuit3", "circuit5", "water", "air" },
  ["p_sss_s_wa_"] = { "circuit1", "circuit2", "circuit3", "circuit5", "water", "air" },
  ["pssss___wa_"] = { "circuit1", "circuit2", "circuit3", "circuit4", "water", "air" },
  ["p_ssss__wa_"] = { "circuit1", "circuit2", "circuit3", "circuit4", "water", "air" },
}

-- Child device definitions
local CHILD_DEVICES = {
  water = {
    profile = "child-temp",
    name = "Pool Water Temp",
  },
  air = {
    profile = "child-temp",
    name = "Pool Air Temp",
  },
  solar = {
    profile = "child-temp",
    name = "Pool Solar Temp",
  },
  circuit1 = {
    profile = "child-switch",
    name = "Circuit 1",
  },
  circuit2 = {
    profile = "child-switch",
    name = "Circuit 2",
  },
  circuit3 = {
    profile = "child-switch",
    name = "Circuit 3",
  },
  circuit4 = {
    profile = "child-switch",
    name = "Circuit 4",
  },
  circuit5 = {
    profile = "child-switch",
    name = "Circuit 5",
  },
}

--- Sync child devices to match the active profile
-- NOTE: parent_device_id must be passed as a plain string (captured before any
-- async delay), not as a device object reference. The device object is then
-- re-fetched live via driver:get_device_info() to avoid stale proxy issues.
function child_manager.sync_children(driver, parent_device_id, parent_device)
  -- Support legacy single-arg call: sync_children(driver, device_object)
  -- In that case, parent_device_id is actually the device object
  if type(parent_device_id) == "table" then
    parent_device = parent_device_id
    parent_device_id = parent_device.id
  end

  -- Guard: Skip if this is a child device
  if parent_device and parent_device.network_type == "DEVICE_EDGE_CHILD" then
    log.debug("Child device detected, skipping child sync")
    return
  end

  -- Validate we have an ID string
  if not parent_device_id or parent_device_id == "" then
    log.error("sync_children called with nil/empty parent_device_id")
    return
  end

  -- Re-fetch a live device reference to avoid stale proxy issues
  local device = parent_device or driver:get_device_info(parent_device_id)
  if not device then
    log.error("Could not retrieve device for ID: " .. tostring(parent_device_id))
    return
  end

  -- Get profile name from preferences (not from device.profile.name which is nil)
  local prefs = device.preferences or {}
  local profile_name

  if prefs.mode == 'configuration' then
    profile_name = 'configuration-mode'
  else
    -- Operation mode - use the changeProfile preference
    profile_name = prefs.changeProfile
  end

  if not profile_name then
    log.trace("Profile name not available in preferences, skipping child sync")
    return
  end

  log.debug("Syncing children for profile: " .. profile_name)
  log.debug("Parent device ID: " .. parent_device_id)

  -- Get list of children for this profile
  local desired_children = PROFILE_CHILDREN[profile_name] or {}
  local existing_children = {}

  -- Primary: live child list (populated after child init events fire)
  for _, child in ipairs(device:get_child_list()) do
    local key = child.parent_assigned_child_key
    existing_children[key] = child
    log.debug("Found existing child (child_list): " .. key)
  end

  -- Fallback: persistent field tracking.
  -- When we successfully call try_create_device, we record the child key in a
  -- device field. On driver restart, child init events don't re-fire for existing
  -- children, so get_child_list() is empty. The field survives restarts and tells
  -- us which children already exist in the cloud, preventing duplicate creation.
  local created_fields = device:get_field("created_children") or {}
  for key, _ in pairs(created_fields) do
    if not existing_children[key] then
      log.debug("Found existing child (persistent field): " .. key)
      -- Use a sentinel value since we don't have a device object here
      existing_children[key] = true
    end
  end

  -- Create missing children
  for _, child_key in ipairs(desired_children) do
    if not existing_children[child_key] then
      local child_def = CHILD_DEVICES[child_key]
      if child_def then
        log.info("Creating child device: " .. child_key .. " (" .. child_def.name .. ")")

        -- Validate parent_device_id before building metadata
        if not parent_device_id or parent_device_id == "" then
          log.error("FATAL: parent_device_id is nil/empty when creating child: " .. child_key)
          log.error("  type(device) = " .. type(device))
          log.error("  device.id = " .. tostring(device.id))
        else
          local metadata = {
            type = "EDGE_CHILD",
            parent_device_id = parent_device_id,
            parent_assigned_child_key = child_key,
            label = device.label .. " " .. child_def.name,
            profile = child_def.profile,
          }
          log.debug("  metadata.parent_device_id = " .. parent_device_id)
          log.debug("  metadata.label = " .. metadata.label)
          log.debug("  metadata.profile = " .. metadata.profile)

          local ok, result = pcall(function()
            return driver:try_create_device(metadata)
          end)
          if ok then
            log.debug("Child device creation initiated for: " .. child_key)
            -- Record in persistent field so we know this child exists on restart
            local fields = device:get_field("created_children") or {}
            fields[child_key] = true
            device:set_field("created_children", fields, { persist = true })
          else
            log.warn("Failed to create child device " .. child_key .. ": " .. tostring(result))
          end
        end
      end
    end
  end

  -- Delete unwanted children
  for child_key, child_device in pairs(existing_children) do
    local should_exist = false
    for _, desired_key in ipairs(desired_children) do
      if child_key == desired_key then
        should_exist = true
        break
      end
    end

    if not should_exist then
      log.info("Deleting child device: " .. child_key)
      -- Prefer the live object from get_child_list(); fall back to a fresh lookup
      -- for children only in the persistent field (init not yet fired this session).
      local child_obj = (type(child_device) == "table") and child_device
                        or device:get_child_by_parent_assigned_key(child_key)
      if child_obj then
        driver:try_delete_device(child_obj.id)
      else
        log.warn("Child " .. child_key .. " not yet init'd; will be removed on next sync after restart")
      end
      -- Remove from persistent field regardless so it doesn't block future syncs
      local fields = device:get_field("created_children") or {}
      fields[child_key] = nil
      device:set_field("created_children", fields, { persist = true })
      log.debug("Removed " .. child_key .. " from persistent child tracking")
    end
  end

  log.debug("Child sync complete for profile: " .. profile_name)
end

--- Update a circuit switch child device state
function child_manager.update_circuit_child(parent_device, circuit_num, state)
  local child_key = "circuit" .. tostring(circuit_num)
  local child = parent_device:get_child_by_parent_assigned_key(child_key)

  if child then
    log.trace("Updated " .. child_key .. " child to: " .. state)
    child:emit_event(capabilities.switch.switch(state))
  else
    log.trace("Circuit " .. circuit_num .. " child not found, skipping update")
  end
end

--- Update a temperature child device state
function child_manager.update_temp_child(parent_device, temp_type, value)
  local child = parent_device:get_child_by_parent_assigned_key(temp_type)

  if child then
    log.trace("Updated " .. temp_type .. " temp child to: " .. value .. "F")
    child:emit_event(capabilities.temperatureMeasurement.temperature({
      value = value,
      unit = "F"
    }))
  else
    log.trace(temp_type .. " temp child not found, skipping update")
  end
end

return child_manager