local wezterm = require("wezterm")
local ui_badges = require("session_tree.adapters").badges
local ui_format = require("session_tree.adapters").format
local ui_panes = require("session_tree.adapters").panes
local options = require("session_tree.options")
local M = {}

function M.new(ctx)
  local function append_domain(r, colors, domain)
    if not domain then
      return
    end
    local host, is_local = ui_format.domain_host(domain)
    r:append(nil, is_local and colors.chrome or colors.dir_ic, "  @" .. host)
  end

  local function activity(rec)
    local progress = rec.progress
    local label = ""
    if type(progress) == "table" and progress.Percentage then
      label = "  " .. progress.Percentage .. "%"
    elseif type(progress) == "table" and progress.Error then
      label = "  Error " .. progress.Error .. "%"
    elseif progress == "Indeterminate" then
      label = "  In progress"
    end
    return label .. (rec.unseen and "  Unread" or "")
  end

  local function process_icon(r, name, fallback, colors)
    if ctx.sigil_ok and name and name ~= "" then
      r:append_items(ctx.sigil.items(name, { fallback = true, padding = "right", reset = true }))
    elseif fallback and fallback ~= "" then
      r:append(nil, colors.chrome, fallback .. " ")
    end
  end

  local function append_float_marker(r, colors, rec)
    if rec.is_floating then
      r:append(nil, colors.chrome, "  F")
    end
  end

  local function agent_label(r, rec, colors, width, indent)
    local state = ui_format.state_labels[rec.status] or rec.status or ""
    local subject = rec.subject or rec.tab_title
    if not subject or subject == "" then
      subject = rec.agent
    end
    local narrow = width and width < 64
    local host = rec.domain and ("  @" .. ui_format.domain_host(rec.domain)) or ""
    local signals = activity(rec)
    local icon = ui_format.state_icons[rec.status]
    if state ~= "" and icon then
      state = icon .. " " .. state
    end
    local harness = narrow and "" or ("  " .. rec.agent)
    local remaining = (width or 100) - 10 - (indent or 0) - wezterm.column_width(state .. harness .. host .. signals)
    local title_width = math.max(1, math.min(46, remaining))
    process_icon(r, rec.agent, ctx.icons.tab, colors)
    local title = wezterm.truncate_right(subject, title_width)
    r:append(nil, colors.name, title, "Bold")
    if state ~= "" then
      local pad = narrow and 2 or title_width - wezterm.column_width(title) + 2
      r:append(nil, ui_format.status_color(rec.status, colors) or colors.chrome, string.rep(" ", pad) .. state)
    end
    if not narrow then
      r:append(nil, colors.chrome, harness)
    end
    append_domain(r, colors, rec.domain)
    r:append(
      nil,
      rec.progress and type(rec.progress) == "table" and rec.progress.Error and colors.waiting or colors.working,
      signals
    )
    if not narrow and rec.status == "waiting" and rec.reason and rec.reason ~= "" then
      r:append(nil, colors.reason, "  " .. rec.reason)
    end
    append_float_marker(r, colors, rec)
  end

  local function attn_row(rec, now, colors, width)
    local sc = ui_format.status_color(rec.status, colors) or colors.idle
    local icon = ui_format.state_icons[rec.status] or "●"
    local is_urgent = rec.rank and rec.rank >= ui_panes.state_rank.working
    local age = rec.since and ui_format.age(now - rec.since) or ""

    local r = ctx.ribbon.new("attn")
    if rec.agent and rec.agent ~= "" then
      agent_label(r, rec, colors, width)
      return r:format()
    end
    if is_urgent then
      r:append(nil, colors.waiting, ctx.icons.attn .. " ")
    else
      r:append(nil, nil, "  ")
    end
    r:append(nil, sc, icon .. " ")
    local crumb = rec.workspace
    if rec.tab_title ~= "" then
      crumb = crumb .. " · " .. rec.tab_title
    end
    r:append(nil, colors.name, crumb, "Bold")
    append_domain(r, colors, rec.domain)
    r:append(nil, colors.working, activity(rec))
    append_float_marker(r, colors, rec)
    local attn_dp = ui_format.smart_path(rec.cwd)
    if attn_dp == "" then
      attn_dp = rec.repo
    end
    if attn_dp ~= "" and attn_dp ~= rec.tab_title then
      r:append(nil, colors.chrome, "  ")
      r:append(nil, colors.age, "at ")
      r:append(nil, colors.name, attn_dp)
    end
    local scope = ui_format.scope_label(rec)
    if scope then
      r:append(nil, colors.chrome, "  ")
      r:append(nil, colors.age, "on ")
      r:append(nil, colors.age, scope)
      if rec.dirty then
        r:append(nil, colors.working, " *")
      end
    end
    if rec.title ~= "" then
      r:append(nil, colors.chrome, "  ")
      r:append(nil, colors.age, "in ")
      if ctx.sigil_ok then
        local proc_items = ctx.sigil.items(rec.title, { fallback = true, padding = "right", reset = true })
        r:append_items(proc_items)
      end
      r:append(nil, colors.name, rec.title)
    end
    local fmt = ui_format.status_label(rec.status, rec.reason)
    if fmt ~= "" then
      r:append(nil, colors.reason, "  " .. fmt)
    end
    if age ~= "" then
      r:append(nil, colors.age, "  " .. age)
    end
    local bc = ui_badges.color(rec.pane_id, colors)
    if bc then
      r:append(nil, colors.chrome, "  ")
      r:append(nil, bc, ui_badges.name(rec.pane_id))
    end
    return r:format()
  end

  local function session_tree_choices(tree, by_id, filter, colors, width, current_workspace)
    local choices = {}
    local now = os.time()
    local function add(id, label, rec)
      by_id[id] = rec or true
      choices[#choices + 1] = { id = id, label = label }
    end
    filter = filter or "all"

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
          for _, tnode in ipairs(ws.tabs) do
            for _, rec in ipairs(tnode.panes) do
              if rec.status and options.workspace_visible(ws.name) then
                list[#list + 1] = rec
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
        add("pane:" .. rec.pane_id, attn_row(rec, now, colors, width), rec)
      end
      return choices
    end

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

    if filter == "sessions" then
      for _, ws in ipairs(live) do
        local sc = ui_format.status_color(ws.status, colors)
        local r = ctx.ribbon.new("ws")
        r:append(nil, colors.chrome, ordinal:format(ws.index))
        r:append(nil, sc or colors.ws_live, ctx.icons.session .. " ")
        r:append(nil, colors.name, ws.display_name or ws.name, "Bold")
        append_domain(r, colors, ws.domain)
        if ws.status then
          r:append(nil, sc or colors.working, "  " .. (ui_format.state_icons[ws.status] or "●"))
        end
        local age = ws.last_active and ui_format.age(now - ws.last_active) or ""
        if age ~= "" then
          r:append(nil, colors.age, "  " .. age)
        end
        add("ws:" .. ws.name, r:format(), { workspace = ws.name, dormant = false })
      end
      return choices
    end

    for _, ws in ipairs(live) do
      local ws_r = ctx.ribbon.new("ws")
      ws_r:append(nil, colors.chrome, ordinal:format(ws.index))
      ws_r:append(nil, colors.ws_live, (ctx.icons.session or "") .. " ")
      ws_r:append(nil, colors.name, ws.display_name or ws.name, "Bold")
      if ws.name == current_workspace then
        ws_r:append(nil, colors.ws_live, " •")
      end
      append_domain(ws_r, colors, ws.domain)
      add("ws:" .. ws.name, ws_r:format(), { workspace = ws.name, dormant = false })

      for ti, tnode in ipairs(ws.tabs) do
        local tlast = ti == #ws.tabs
        local tbranch = tlast and "  └─ " or "  ├─ "
        local single = #tnode.panes == 1 and tnode.panes[1]
        local named = tnode.custom_title
        local show_tab = not single
          or (ws.window_count or 1) > 1
          or (
            named
            and named ~= ""
            and named ~= single.title
            and named ~= single.agent
            and named ~= single.repo
            and named ~= single.subject
          )
        if show_tab then
          local tab_ref = tostring(tnode.index)
          if (ws.window_count or 1) > 1 then
            tab_ref = "w" .. tostring(tnode.window_index) .. ":" .. tab_ref
          end
          local tab_r = ctx.ribbon.new("tab")
          tab_r:append(nil, colors.chrome, tbranch .. "[" .. tab_ref .. "] ")
          tab_r:append(nil, colors.chrome, (ctx.icons.tab or "") .. " ")
          tab_r:append(nil, colors.name, tnode.title)
          append_domain(tab_r, colors, tnode.domain)
          add(
            "tab:" .. tnode.tab_id,
            tab_r:format(),
            { pane_id = tnode.active_pane_id, workspace = ws.name, tab_index = tab_ref }
          )
        end

        for pi, rec in ipairs(tnode.panes) do
          local pbranch = not show_tab and tbranch
            or (tlast and "     " or "  │  ") .. (pi == #tnode.panes and "└─ " or "├─ ")
          local pane_r = ctx.ribbon.new("pane")
          pane_r:append(nil, colors.chrome, pbranch)
          if rec.agent and rec.agent ~= "" then
            agent_label(pane_r, rec, colors, width, wezterm.column_width(pbranch))
          else
            local path = ui_format.smart_path(rec.cwd)
            local name = rec.repo ~= "" and rec.repo or (path or ""):match("([^/]+)$")
            name = name or (rec.title ~= "" and rec.title) or "Shell"
            process_icon(pane_r, rec.title, ctx.icons.folder, colors)
            pane_r:append(nil, colors.name, name)
            append_domain(pane_r, colors, rec.domain)
            pane_r:append(nil, colors.working, activity(rec))
            if rec.dirty then
              pane_r:append(nil, colors.working, " *")
            end
            if not width or width >= 64 then
              if rec.branch and rec.branch ~= "" then
                pane_r:append(nil, colors.chrome, "  " .. rec.branch)
              end
              if rec.title and rec.title ~= "" and rec.title ~= name then
                pane_r:append(nil, colors.chrome, "  " .. rec.title)
              end
            end
            append_float_marker(pane_r, colors, rec)
            if rec.status then
              local asc = ui_format.status_color(rec.status, colors) or colors.idle
              local p_fmt = ui_format.status_label(rec.status, rec.reason)
              pane_r:append(nil, colors.chrome, "  ")
              pane_r:append(nil, asc, ui_format.state_icons[rec.status] or "●")
              if p_fmt ~= "" then
                pane_r:append(nil, colors.reason, " " .. p_fmt)
              end
              if rec.status ~= "done" then
                local age = rec.since and ui_format.age(now - rec.since) or ""
                if age ~= "" then
                  pane_r:append(nil, colors.age, " " .. age)
                end
              end
            end
          end
          add("pane:" .. rec.pane_id, pane_r:format(), rec)
        end
      end
    end

    return choices
  end

  return session_tree_choices
end

return M
