local M = {}

-- Only read marked shell input and its following output when the user inspects a pane.
function M.choices(pane)
  if not pane then
    return { { label = "The selected pane has closed." } }
  end
  local zones = pane:get_semantic_zones()
  local last_input, command
  for i = #zones, 1, -1 do
    if zones[i].semantic_type == "Input" and zones[i + 1] then
      local text = pane:get_text_from_semantic_zone(zones[i])
      if text:match("%S") then
        last_input, command = i, text
        break
      end
    end
  end
  if not last_input then
    return { { label = "No shell command marked in retained scrollback." } }
  end

  local function plain(text)
    return text:gsub("[\000-\008\011-\031\127]", ""):gsub("\t", "    ")
  end
  command = plain(command):gsub("%s+", " "):match("^%s*(.-)%s*$")
  local choices = { { label = "$ " .. command } }
  local output = {}
  for i = last_input + 1, #zones do
    local zone = zones[i]
    if zone.semantic_type ~= "Output" then
      break
    end
    local start_y = math.max(zone.start_y, zone.end_y - 19)
    local text =
      pane:get_text_from_region(start_y == zone.start_y and zone.start_x or 0, start_y, zone.end_x, zone.end_y)
    for line in (plain(text) .. "\n"):gmatch("(.-)\n") do
      output[#output + 1] = line
    end
  end
  while #output > 0 and not output[#output]:match("%S") do
    table.remove(output)
  end
  for i = math.max(1, #output - 19), #output do
    choices[#choices + 1] = { label = output[i] }
  end
  if #choices == 1 then
    choices[2] = { label = "No marked output for this command." }
  end
  return choices
end

return M
