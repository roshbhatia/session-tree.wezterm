local wezterm = require("wezterm")
local ui_format = require("session_tree.adapters").format
local options = require("session_tree.options")
local M = {}

local cells = wezterm.column_width or utf8.len
local columns = { "title", "state", "process", "host", "progress", "unread", "detail" }

local function progress_text(progress)
  if type(progress) == "table" then
    if progress.Percentage then
      return progress.Percentage .. "%"
    end
    if progress.Error then
      return "Error " .. progress.Error .. "%"
    end
  elseif progress == "Indeterminate" then
    return "In progress"
  end
  return ""
end

local function fit(text, width)
  if cells(text) <= width then
    return text
  end
  if width <= 1 then
    return width == 1 and "…" or ""
  end
  return wezterm.truncate_right(text, width - 1) .. "…"
end

-- InputSelector reserves six cells for its native choice labels. Measure all
-- visible rows before drawing any of them so an absent field keeps its column.
local function layout(rows, width)
  local sizes, icon_width = {}, 0
  for _, row in ipairs(rows) do
    icon_width = math.max(icon_width, cells(row.icon))
  end
  for _, column in ipairs(columns) do
    sizes[column] = 0
    for _, row in ipairs(rows) do
      local size = cells(row[column] or "")
      if column == "title" then
        size = size + cells(row.prefix) + icon_width + 1
      end
      sizes[column] = math.max(sizes[column], size)
    end
  end
  sizes.process = math.min(sizes.process, 16)
  sizes.detail = math.min(sizes.detail, 30)
  sizes.title = math.min(sizes.title, 64)
  local function total()
    local n = -2
    for _, column in ipairs(columns) do
      if sizes[column] > 0 then
        n = n + sizes[column] + 2
      end
    end
    return n
  end
  local available = math.max(1, (width or 120) - 6)
  if (width or 120) < 64 then
    sizes.process = 0
  end
  for _, column in ipairs({ "detail", "process" }) do
    if total() > available and total() - sizes.title + math.min(24, sizes.title) > available then
      sizes[column] = 0
    end
  end
  if total() - sizes.title + math.min(15, sizes.title) > available then
    sizes.state, sizes.unread, sizes.progress = 0, 0, 0
    for _, row in ipairs(rows) do
      row.state = row.state_icon or row.state
      row.unread = row.unread == "Unread" and "•" or ""
      row.progress = row.progress == "In progress" and "…" or (row.progress or ""):gsub("^Error ", "!")
      for _, col in ipairs({ "state", "unread", "progress" }) do
        sizes[col] = math.max(sizes[col], cells(row[col] or ""))
      end
    end
  end
  sizes.title = math.max(1, sizes.title - math.max(0, total() - available))
  local starts, offset = {}, 0
  for _, column in ipairs(columns) do
    starts[column] = offset
    if sizes[column] > 0 then
      offset = offset + sizes[column] + 2
    end
  end
  return sizes, starts, icon_width
end

function M.new(ctx)
  local function pane_icon(name)
    if ctx.sigil_ok and name and name ~= "" then
      local text = {}
      for _, item in ipairs(ctx.sigil.items(name, { fallback = true })) do
        if type(item) == "table" and item.Text then
          text[#text + 1] = item.Text
        end
      end
      local icon = table.concat(text):match("^%s*(.-)%s*$")
      if icon ~= "" then
        return icon
      end
    end
    return ctx.icons.folder or ctx.icons.tab or ""
  end

  return function(tree, by_id, filter, colors, width, current_workspace)
    local rows = {}
    local now = os.time()
    local function add(row, target, domain)
      if domain then
        local host, is_local = ui_format.domain_host(domain)
        row.host, row.host_color = "@" .. host, is_local and colors.chrome or colors.dir_ic
      end
      by_id[row.id] = target
      rows[#rows + 1] = row
    end
    local function pane_row(rec, prefix, flat)
      local process = rec.agent and rec.agent ~= "" and rec.agent or rec.title
      local path = ui_format.smart_path(rec.cwd)
      local title = rec.subject
        or (rec.agent ~= "" and rec.tab_title)
        or (rec.repo ~= "" and rec.repo)
        or (path or ""):match("([^/]+)$")
        or process
      local state = ui_format.state_labels[rec.status] or rec.status or ""
      local icon = ui_format.state_icons[rec.status]
      if state ~= "" and icon then
        state = icon .. " " .. state
      end
      local detail = {}
      if rec.is_floating then
        detail[#detail + 1] = "F"
      end
      if flat then
        detail[#detail + 1] = rec.workspace
      end
      if rec.branch and rec.branch ~= "" then
        detail[#detail + 1] = rec.branch
      end
      if rec.dirty then
        detail[#detail + 1] = "*"
      end
      if rec.status == "waiting" and rec.reason ~= "" then
        detail[#detail + 1] = rec.reason
      end
      add({
        id = "pane:" .. rec.pane_id,
        prefix = prefix,
        icon = pane_icon(process),
        title = title and title ~= "" and title or "Shell",
        bold = rec.agent and rec.agent ~= "",
        state = state,
        state_icon = state ~= "" and icon or nil,
        state_color = ui_format.status_color(rec.status, colors),
        process = process or "",
        progress = progress_text(rec.progress),
        progress_color = type(rec.progress) == "table" and rec.progress.Error and colors.waiting or colors.working,
        unread = rec.unseen and "Unread" or "",
        detail = table.concat(detail, "  "),
      }, rec, rec.domain)
    end

    if filter == "blocked" or filter == "agents" then
      local list = {}
      if filter == "blocked" then
        for _, rec in ipairs(tree.attention) do
          if options.workspace_visible(rec.workspace) then
            list[#list + 1] = rec
          end
        end
      else
        for _, ws in ipairs(tree.workspaces) do
          if options.workspace_visible(ws.name) then
            for _, tab in ipairs(ws.tabs) do
              for _, rec in ipairs(tab.panes) do
                if rec.status then
                  list[#list + 1] = rec
                end
              end
            end
          end
        end
        table.sort(list, function(a, b)
          if a.rank ~= b.rank then
            return a.rank > b.rank
          end
          return (a.since or now) < (b.since or now)
        end)
      end
      for _, rec in ipairs(list) do
        pane_row(rec, "", true)
      end
    else
      local live = {}
      for _, ws in ipairs(tree.workspaces) do
        if not ws.dormant and options.workspace_visible(ws.name) then
          live[#live + 1] = ws
        end
      end
      table.sort(live, function(a, b)
        return a.index < b.index
      end)
      local ordinal = #live > 10 and "[%02d] " or "[%d] "
      for _, ws in ipairs(live) do
        local title = ws.display_name or ws.name
        if ws.name == current_workspace then
          title = title .. " •"
        end
        add({
          id = "ws:" .. ws.name,
          prefix = ordinal:format(ws.index),
          icon = ctx.icons.session or "",
          title = title,
          bold = true,
          state = filter == "sessions" and ws.status and ui_format.state_labels[ws.status] or nil,
          state_color = ui_format.status_color(ws.status, colors),
          detail = filter == "sessions" and ws.last_active and ui_format.age(now - ws.last_active) or nil,
        }, { workspace = ws.name, dormant = false }, ws.domain)
        if filter ~= "sessions" then
          for ti, tab in ipairs(ws.tabs) do
            local last = ti == #ws.tabs
            local prefix = last and "  └─ " or "  ├─ "
            local single = #tab.panes == 1 and tab.panes[1]
            local named = tab.custom_title
            local multiwindow = (ws.window_count or 1) > 1
            local show_tab = not single
              or multiwindow
              or (
                named
                and named ~= ""
                and named ~= single.title
                and named ~= single.agent
                and named ~= single.repo
                and named ~= single.subject
              )
            if show_tab then
              local ref = multiwindow and ("w" .. tab.window_index .. ":" .. tab.index) or tostring(tab.index)
              add({
                id = "tab:" .. tab.tab_id,
                prefix = prefix .. "[" .. ref .. "] ",
                icon = ctx.icons.tab or "",
                title = tab.title,
              }, { pane_id = tab.active_pane_id, workspace = ws.name, tab_index = ref }, tab.domain)
            end
            for pi, rec in ipairs(tab.panes) do
              local branch = show_tab
                  and ((last and "     " or "  │  ") .. (pi == #tab.panes and "└─ " or "├─ "))
                or prefix
              pane_row(rec, branch)
            end
          end
        end
      end
    end

    local sizes, starts, icon_width = layout(rows, width)
    local choices = {}
    for _, row in ipairs(rows) do
      local r = ctx.ribbon.new("row")
      local cursor = 0
      local function write(text, color, bold)
        if text ~= "" then
          r:append(nil, color, text, bold and "Bold" or nil)
          cursor = cursor + cells(text)
        end
      end
      write(fit(row.prefix, sizes.title), colors.chrome)
      local icon = fit(row.icon, math.max(0, sizes.title - cursor))
      write(icon, colors.ws_live)
      write(string.rep(" ", math.max(0, math.min(sizes.title - cursor, icon_width - cells(icon) + 1))), colors.chrome)
      write(fit(row.title, math.max(0, sizes.title - cursor)), colors.name, row.bold)
      for index = 2, #columns do
        local column = columns[index]
        if sizes[column] > 0 and row[column] and row[column] ~= "" then
          write(string.rep(" ", math.max(0, starts[column] - cursor)), colors.chrome)
          write(
            fit(row[column], sizes[column]),
            row[column .. "_color"] or (column == "unread" and colors.working or colors.chrome)
          )
        end
      end
      choices[#choices + 1] = { id = row.id, label = r:format() }
    end
    return choices
  end
end

return M
