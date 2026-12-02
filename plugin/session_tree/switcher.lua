local wezterm = require("wezterm")
local options = require("session_tree.options")
local ui_actions = require("session_tree.actions")
local ui_badges = require("session_tree.adapters").badges
local ui_panes = require("session_tree.adapters").panes
local ui_sessions = require("session_tree.sessions")
local launcher = require("session_tree.launcher")
local session_ops = require("session_tree.session_ops")
local popup = require("session_tree.popup")

local M = {}

-- Row-action keys stay out of the label alphabet: x confirmed close, X immediate close, t new tab, m move, r rename, M merge.
local SESSION_SELECTOR_ALPHABET = "1234567890abcdefghlnopqsuvwyzABCDEFGHILNOPQRSTUVWYZ"
local ROW_ACTIONS = {
  { id = "close-target", key = "x", hint = "close" },
  { id = "close-target-immediate", key = "X", hint = "close immediately" },
  { id = "new-tab", key = "t", hint = "new tab" },
  { id = "move-to", key = "m", hint = "move" },
  { id = "rename", key = "r", hint = "rename" },
  { id = "merge", key = "M", hint = "merge" },
}
local SESSION_TREE_ACTIONS = ROW_ACTIONS
local SESSION_SELECTOR_HELP = {
  { key = "j/k", hint = "nav" },
  {
    key = "Enter",
    hint = function(verb)
      return verb
    end,
  },
  { key = "/", hint = "filter" },
  { key = "Esc", hint = "quit" },
}

local function session_help(verb, actions)
  local bindings = { SESSION_SELECTOR_HELP[1], SESSION_SELECTOR_HELP[2] }
  for _, action in ipairs(actions or {}) do
    bindings[#bindings + 1] = action
  end
  for index = 3, #SESSION_SELECTOR_HELP do
    bindings[#bindings + 1] = SESSION_SELECTOR_HELP[index]
  end

  local parts = {}
  for _, binding in ipairs(bindings) do
    local hint = type(binding.hint) == "function" and binding.hint(verb) or binding.hint
    parts[#parts + 1] = binding.key .. " " .. hint
  end
  return "  " .. table.concat(parts, "  ")
end

---@param choices table
---@param verb string
---@return table
function M.session_selector_options(choices, verb)
  -- InputSelector assigns every custom key to a visible choice. It cannot
  -- register hidden actions, so each selector contains session targets only.
  return {
    choices = choices,
    scope = options.selector_scope(),
    alphabet = SESSION_SELECTOR_ALPHABET,
    fuzzy = false,
    description = session_help(verb),
  }
end

function M.session_tree_description()
  local providers = {}
  for _, provider in ipairs(launcher.providers(true)) do
    providers[#providers + 1] = provider.key .. " " .. provider.name
  end
  local actions = {}
  for _, action in ipairs(ROW_ACTIONS) do
    actions[#actions + 1] = action.key .. " " .. action.hint
  end
  return "Sessions | j/k move  / filter  Enter open  Esc quit  |  "
    .. table.concat(providers, "  ")
    .. "  |  "
    .. table.concat(actions, "  ")
end

---@param opts table
---@return table
function M.close_plan(opts)
  local targets, self_targeted, here_panes, here_targets = {}, false, 0, 0
  for _, p in ipairs(opts.panes or {}) do
    local hit = opts.match(p) and true or false
    if opts.here ~= nil and p.workspace == opts.here then
      here_panes = here_panes + 1
      if hit then
        here_targets = here_targets + 1
      end
    end
    if hit then
      if p.pane_id == opts.self_pane_id then
        self_targeted = true
      end
      targets[#targets + 1] = p.pane_id
    end
  end
  if #targets == 0 then
    return { targets = {}, label = opts.label, refusal = "nothing open in " .. opts.label }
  end

  local empties_here = opts.here ~= nil and here_targets > 0 and here_targets == here_panes
  local resetting = opts.target_workspace ~= nil and opts.target_workspace == opts.fallback
  if resetting then
    local keep = self_targeted and opts.self_pane_id or targets[1]
    local kept = {}
    for _, pane_id in ipairs(targets) do
      if pane_id ~= keep then
        kept[#kept + 1] = pane_id
      end
    end
    if #kept == 0 then
      return { targets = {}, label = opts.fallback, refusal = opts.fallback .. " is already one pane" }
    end
    return {
      targets = kept,
      label = opts.fallback,
      verb = "reset",
      reopen = true,
    }
  end

  return {
    targets = targets,
    label = opts.label,
    verb = "closed",
    switch_to = empties_here and opts.fallback or nil,
    reopen = not self_targeted and not empties_here,
  }
end

function M.setup(config, wm, ctx)
  SESSION_TREE_ACTIONS = { { key = "?", id = "help" }, { key = "i", id = "inspect", hint = "inspect" } }
  for _, action in ipairs(ROW_ACTIONS) do
    SESSION_TREE_ACTIONS[#SESSION_TREE_ACTIONS + 1] = action
  end
  for _, provider in ipairs(launcher.providers(true)) do
    SESSION_TREE_ACTIONS[#SESSION_TREE_ACTIONS + 1] = {
      id = "provider:" .. provider.key,
      key = provider.key,
      hint = provider.name,
    }
  end
  if wm then
    wm.get_choices = function()
      local choices = {}
      for _, name in ipairs(ui_sessions.active_names()) do
        if options.workspace_visible(name) then
          choices[#choices + 1] = { name = name, label = name }
        end
      end
      return choices
    end
  end

  local render_choices = require("session_tree.tree_rows").new(ctx)
  local function session_tree_choices(tree, by_id, filter, colors, pane, win)
    local width = pane.get_dimensions and pane:get_dimensions().cols
    return render_choices(tree, by_id, filter, colors, width, win and win.active_workspace and win:active_workspace())
  end

  local function session_tree_dispatch(win, pane, id, by_id)
    if not id then
      return
    end
    local rec = by_id[id]
    if type(rec) ~= "table" then
      return
    end
    local kind = id:match("^([^:]+):")
    if kind == "ws" then
      ui_actions.switch_to_workspace(win, pane, rec.workspace)
    else
      ui_actions.activate_agent_pane(win, pane, rec)
    end
  end

  local function close_session_target(win, pane, id, by_id)
    local rec = by_id[id]
    if type(rec) ~= "table" then
      return "nothing to close", true
    end
    local kind = id:match("^([^:]+):")
    local match, label
    if kind == "ws" then
      local name = rec.workspace
      match = function(p)
        return p.workspace == name
      end
      label = "session " .. name
    elseif kind == "tab" then
      local tab_id = tonumber(id:match("^tab:(.+)$"))
      if not tab_id then
        return "not a closable row", true
      end
      match = function(p)
        return p.tab_id == tab_id
      end
      label = "tab " .. tostring(rec.tab_index or tab_id)
    elseif kind == "pane" then
      local pane_id = rec.pane_id
      match = function(p)
        return p.pane_id == pane_id
      end
      label = "pane " .. ui_badges.name(pane_id)
    else
      return "not a closable row", true
    end

    local self_pane_id
    pcall(function()
      self_pane_id = pane:pane_id()
    end)
    local here
    pcall(function()
      here = win:active_workspace()
    end)

    local wezterm_bin = (wezterm.executable_dir or "") .. "/wezterm"
    local ok, stdout = wezterm.run_child_process({ wezterm_bin, "cli", "--no-auto-start", "list", "--format=json" })
    if not ok then
      wezterm.log_error("wezterm cli list failed; " .. label .. " left open")
      return "close failed: " .. label, true
    end

    local plan = M.close_plan({
      panes = wezterm.json_parse(stdout) or {},
      match = match,
      label = label,
      here = here,
      self_pane_id = self_pane_id,
      fallback = "default",
      target_workspace = kind == "ws" and rec.workspace or nil,
    })
    if plan.refusal then
      return plan.refusal, true
    end
    if plan.switch_to then
      ui_actions.switch_to_workspace(win, pane, plan.switch_to)
    end

    local killed = 0
    for _, pane_id in ipairs(plan.targets) do
      if
        wezterm.run_child_process({
          wezterm_bin,
          "cli",
          "--no-auto-start",
          "kill-pane",
          "--pane-id=" .. tostring(pane_id),
        })
      then
        killed = killed + 1
      end
    end
    if killed == 0 then
      return "close failed: " .. plan.label, plan.reopen
    end
    if killed == #plan.targets then
      return string.format("%s %s (%d pane%s)", plan.verb, plan.label, killed, killed == 1 and "" or "s"), plan.reopen
    end
    return string.format("%s %d of %d panes in %s", plan.verb, killed, #plan.targets, plan.label), plan.reopen
  end

  local function request_close_target(win, pane, id, by_id, confirm, completed)
    local function close()
      completed(close_session_target(win, pane, id, by_id))
    end
    if not confirm then
      close()
      return
    end
    local rec = by_id[id]
    if type(rec) ~= "table" then
      return
    end
    local kind = id:match("^([^:]+):")
    local label = kind == "ws" and ("session " .. rec.workspace)
      or kind == "tab" and ("tab " .. tostring(rec.tab_index or id:match("^tab:(.+)$")))
      or kind == "pane" and ("pane " .. ui_badges.name(rec.pane_id))
    if not label then
      return
    end
    win:perform_action(
      wezterm.action.Confirmation({
        message = "Close " .. label .. "?",
        action = wezterm.action_callback(close),
        cancel = wezterm.action_callback(function()
          completed(nil, true)
        end),
      }),
      pane
    )
  end

  local open_session_tree

  -- Each row action works on the picked row, not the focused pane.
  local function run_row_action(win, pane, action, id, by_id)
    local rec = by_id[id]
    if type(rec) ~= "table" then
      return
    end
    local kind = id:match("^([^:]+):")
    local subject
    if kind == "pane" then
      subject = wezterm.mux.get_pane(rec.pane_id)
    elseif kind == "tab" then
      local tab = wezterm.mux.get_tab(tonumber(id:match("^tab:(.+)$")))
      subject = tab and tab:active_pane()
    end
    local function refuse(message)
      win:toast_notification("Session", message, nil, 3000)
    end
    if action == "new-tab" then
      if kind ~= "pane" or not subject then
        return refuse("pick a pane to move into a new tab")
      end
      session_ops.break_out(win, pane, subject)
    elseif action == "move-to" then
      if not subject then
        return refuse("pick a pane or tab to move")
      end
      local move = kind == "tab" and session_ops.move_tab or session_ops.move_pane
      session_ops.choose_session(win, pane, "Move " .. kind .. " to session", true, function(cwin, cpane, target)
        move(cwin, cpane, target, subject)
      end, rec.workspace)
    elseif action == "rename" then
      if kind ~= "ws" then
        return refuse("pick a session to rename")
      end
      session_ops.prompt_name(win, pane, "Rename session " .. rec.workspace, function(cwin, _, name)
        session_ops.rename(cwin, rec.workspace, name)
      end)
    elseif action == "merge" then
      if kind ~= "ws" then
        return refuse("pick a session to merge")
      end
      session_ops.choose_session(win, pane, "Merge " .. rec.workspace .. " into", false, function(cwin, cpane, target)
        session_ops.merge(cwin, cpane, rec.workspace, target)
      end, rec.workspace)
    end
  end

  local function tree_window_id(win)
    local ok, id = pcall(function()
      return win:window_id()
    end)
    return ok and tostring(id) or tostring(win)
  end

  local function finish_session_tree_action(win, pane, action, key)
    wezterm.GLOBAL["session_tree_action:" .. tree_window_id(win)] = action or false
    win:perform_action(wezterm.action.PopKeyTable, pane)
    win:perform_action(wezterm.action.SendKey({ key = key or "Enter" }), pane)
  end

  config.key_tables = config.key_tables or {}
  config.key_tables.session_tree_selector = {
    {
      key = "Enter",
      mods = "NONE",
      action = wezterm.action_callback(function(win, pane)
        finish_session_tree_action(win, pane, nil)
      end),
    },
    {
      key = "Escape",
      mods = "NONE",
      action = wezterm.action_callback(function(win, pane)
        finish_session_tree_action(win, pane, nil, "Escape")
      end),
    },
    {
      key = "/",
      mods = "NONE",
      action = wezterm.action_callback(function(win, pane)
        finish_session_tree_action(win, pane, nil, "/")
      end),
    },
  }
  for _, spec in ipairs(SESSION_TREE_ACTIONS) do
    local modifiers = { "NONE" }
    if spec.key:match("^[A-Z!@#$%%^&*()+?]$") then
      modifiers[#modifiers + 1] = "SHIFT"
    end
    for _, mods in ipairs(modifiers) do
      config.key_tables.session_tree_selector[#config.key_tables.session_tree_selector + 1] = {
        key = spec.key,
        mods = mods,
        action = wezterm.action_callback(function(win, pane)
          if spec.id:sub(1, 9) == "provider:" then
            launcher.open(win, pane, spec.key, function()
              if win:active_key_table() ~= "session_tree_selector" then
                return false
              end
              wezterm.GLOBAL["session_tree_view:" .. tree_window_id(win)] = nil
              win:perform_action(wezterm.action.PopKeyTable, pane)
            end)
          else
            finish_session_tree_action(win, pane, spec.id)
          end
        end),
      }
    end
  end

  local function open_close_selector(win, pane, notice)
    local tree = ctx.tree()
    local colors = ctx.colors(win)
    local by_id = {}
    local choices = session_tree_choices(tree, by_id, "all", colors, pane, win)
    local close_choices = {}
    for _, choice in ipairs(choices) do
      if not choice.id:match("^section:") and not choice.id:match("^group:") then
        close_choices[#close_choices + 1] = choice
      end
    end
    if #close_choices == 0 then
      return
    end
    local options = M.session_selector_options(close_choices, "close")
    options.title = "Close session target"
    if notice then
      options.title = options.title .. "  · " .. notice
    end
    options.action = wezterm.action_callback(function(close_win, close_pane, close_id, _close_label)
      if not close_id then
        return
      end
      request_close_target(close_win, close_pane, close_id, by_id, true, function(close_notice, reopen)
        if reopen then
          wezterm.time.call_after(0.15, function()
            open_close_selector(close_win, close_pane, close_notice)
          end)
        end
      end)
    end)
    win:perform_action(popup.selector(win, options), pane)
  end

  open_session_tree = function(win, pane, filter, notice)
    if win:active_key_table() == "session_tree_selector" then
      return
    end
    launcher.cancel(win)
    pane = popup.begin(win, pane)
    filter = filter or "all"
    local tree = ctx.tree()
    local colors = ctx.colors(win)
    local by_id = {}
    local target_choices = session_tree_choices(tree, by_id, filter, colors, pane, win)
    if #target_choices == 0 then
      if filter and filter ~= "all" then
        filter, by_id = "all", {}
        target_choices = session_tree_choices(tree, by_id, "all", colors, pane, win)
      end
      if #target_choices == 0 then
        popup.finish(win)
        return
      end
    end
    local options = M.session_selector_options(target_choices, "open")
    local width = pane.get_dimensions and pane:get_dimensions().cols
    local header = M.session_tree_description() .. "  i inspect  ? keys"
    if width and width - 6 < #header then
      header = "j/k move  / filter  Enter open  i inspect  ? keys"
      for _, provider in ipairs(launcher.providers(true)) do
        local hint = "  " .. provider.key .. " " .. provider.name
        if #header + #hint > width - 6 then
          break
        end
        header = header .. hint
      end
      for _, binding in ipairs(ROW_ACTIONS) do
        local hint = "  " .. binding.key .. " " .. binding.hint
        if #header + #hint > width - 6 then
          break
        end
        header = header .. hint
      end
      if #header > width - 6 then
        header = "/ filter  Enter open  i inspect  ? keys"
      end
    end
    options.description = header
    local title = "Sessions"
    if notice then
      title = title .. "  · " .. notice
    end
    options.title = title
    local view_key = "session_tree_view:" .. tree_window_id(win)
    wezterm.GLOBAL.session_tree_sequence = (wezterm.GLOBAL.session_tree_sequence or 0) + 1
    local view_sequence = wezterm.GLOBAL.session_tree_sequence
    wezterm.GLOBAL[view_key] = view_sequence
    options.action = wezterm.action_callback(function(inner_win, inner_pane, id, _label)
      if wezterm.GLOBAL[view_key] ~= view_sequence then
        return
      end
      wezterm.GLOBAL[view_key] = nil
      local window_id = tree_window_id(inner_win)
      local pending = wezterm.GLOBAL["session_tree_action:" .. window_id]
      wezterm.GLOBAL["session_tree_action:" .. window_id] = nil
      pcall(function()
        if inner_win:active_key_table() == "session_tree_selector" then
          inner_win:perform_action(wezterm.action.PopKeyTable, inner_pane)
        end
      end)
      if pending == "inspect" then
        local target = id and by_id[id]
        if type(target) ~= "table" or not target.pane_id then
          open_session_tree(inner_win, inner_pane, filter, "Select a pane or tab to inspect")
          return
        end
        local ok, lines = pcall(function()
          return require("session_tree.inspect").choices(wezterm.mux.get_pane(target.pane_id))
        end)
        inner_win:perform_action(
          wezterm.action.InputSelector({
            title = "Pane " .. target.pane_id,
            description = "Last command and output   Esc back",
            choices = ok and lines or { { label = "Command history unavailable for this pane." } },
            scope = options.scope,
            action = wezterm.action_callback(function(w, p)
              open_session_tree(w, p, filter)
            end),
          }),
          inner_pane
        )
        return
      end
      if pending == "help" then
        local keys = {}
        for _, binding in ipairs(SESSION_SELECTOR_HELP) do
          keys[#keys + 1] = {
            id = binding.key,
            label = binding.key .. "   " .. (type(binding.hint) == "function" and binding.hint("open") or binding.hint),
          }
        end
        for _, binding in ipairs(SESSION_TREE_ACTIONS) do
          if binding.hint then
            keys[#keys + 1] = { id = binding.key, label = binding.key .. "   " .. binding.hint }
          end
        end
        inner_win:perform_action(
          wezterm.action.InputSelector({
            title = "Session keys",
            description = "Session keys   Esc back",
            choices = keys,
            scope = options.scope,
            action = wezterm.action_callback(function(w, p)
              open_session_tree(w, p, filter)
            end),
          }),
          inner_pane
        )
        return
      end
      if
        pending
        and pending ~= "close-target"
        and pending ~= "close-target-immediate"
        and not pending:match("^provider:")
      then
        if id then
          run_row_action(inner_win, inner_pane, pending, id, by_id)
        end
        return
      end
      if pending == "close-target" or pending == "close-target-immediate" then
        if not id then
          return
        end
        request_close_target(inner_win, inner_pane, id, by_id, pending == "close-target", function(close_notice, reopen)
          if reopen then
            wezterm.time.call_after(0.15, function()
              open_session_tree(inner_win, inner_pane, filter, close_notice)
            end)
          end
        end)
        return
      end
      popup.finish(inner_win)
      session_tree_dispatch(inner_win, inner_pane, id, by_id)
    end)
    wezterm.GLOBAL["session_tree_action:" .. tree_window_id(win)] = nil
    win:perform_action(wezterm.action.ActivateKeyTable({ name = "session_tree_selector", one_shot = false }), pane)
    win:perform_action(popup.selector(win, options), pane)
    launcher.prefetch()
  end

  if wm then
    wm.session_enabled = options.get().recovery == nil
    wm.session_restore_on_startup = false
    wm.session_state_dir = options.get().workspace_state_dir or wm.session_state_dir
    wm.workspace_switcher_sort = "recency"

    wm.apply_to_config(config)
    local wm_injected_keys = {
      { key = "s", mods = "LEADER" },
      { key = "S", mods = "LEADER" },
      { key = "]", mods = "CTRL" },
      { key = "[", mods = "CTRL" },
    }
    if config.keys then
      for _, injected in ipairs(wm_injected_keys) do
        for i = #config.keys, 1, -1 do
          local k = config.keys[i]
          if k.key == injected.key and k.mods == injected.mods then
            table.remove(config.keys, i)
          end
        end
      end
    end
  end

  local binding = options.get().binding
  if binding then
    config.keys = config.keys or {}
    config.keys[#config.keys + 1] = {
      key = binding.key,
      mods = binding.mods,
      action = wezterm.action_callback(function(win, pane)
        if options.get().locked and options.get().locked() then
          win:perform_action({ SendKey = { key = binding.key, mods = binding.mods } }, pane)
          return
        end
        open_session_tree(win, pane)
      end),
    }
  end
  M.open = open_session_tree

  -- Nothing rebinds CTRL-[ or CTRL-]. CTRL-[ is the escape character, so a
  -- binding on it takes Escape away from vim, readline and every other TUI.
  -- The wm_injected_keys removal above is what frees it. Session stepping is
  -- [ and ] inside the session tree, and the command palette still carries the
  -- recency and relative workspace actions.

  wezterm.on("augment-command-palette", function(_window, _pane)
    local entries = {
      {
        brief = "Session tree",
        action = wezterm.action_callback(function(win, pane)
          open_session_tree(win, pane)
        end),
      },
      {
        brief = "Session: close target",
        action = wezterm.action_callback(function(win, pane)
          open_close_selector(win, pane)
        end),
      },
      {
        brief = "Session: step forward",
        action = wezterm.action_callback(function(win, pane)
          ui_actions.step_session(win, pane, 1)
        end),
      },
      {
        brief = "Session: step back",
        action = wezterm.action_callback(function(win, pane)
          ui_actions.step_session(win, pane, -1)
        end),
      },
      {
        brief = "Session: last visited",
        action = wezterm.action_callback(function(win, pane)
          local names = ui_sessions.active_names()
          table.sort(names, function(a, b)
            return (ui_sessions.last_active(a) or 0) > (ui_sessions.last_active(b) or 0)
          end)
          for _, name in ipairs(names) do
            if name ~= win:active_workspace() and options.workspace_visible(name) then
              ui_actions.switch_to_workspace(win, pane, name)
              return
            end
          end
        end),
      },
      {
        brief = "Session: rename current",
        action = wezterm.action_callback(function(win, pane)
          session_ops.prompt_name(win, pane, "Rename session " .. win:active_workspace(), session_ops.rename_current)
        end),
      },
      {
        brief = "Session: merge current into another",
        action = wezterm.action_callback(function(win, pane)
          session_ops.choose_session(win, pane, "Merge into session", false, session_ops.merge_into)
        end),
      },
      {
        brief = "Session: close others",
        action = wezterm.action_callback(function(win, pane)
          local here = win:active_workspace()
          local others = {}
          for _, name in ipairs(ui_sessions.active_names()) do
            if name ~= here then
              others[#others + 1] = name
            end
          end
          if #others == 0 then
            return
          end
          session_ops.confirm(win, pane, string.format("Close %d other session(s)?", #others), function(cwin, cpane)
            for _, name in ipairs(others) do
              local id = "ws:" .. name
              close_session_target(cwin, cpane, id, { [id] = { workspace = name } })
            end
          end)
        end),
      },
      {
        brief = "Pane: move to session",
        action = wezterm.action_callback(function(win, pane)
          session_ops.choose_session(win, pane, "Move pane to session", true, session_ops.move_pane)
        end),
      },
      {
        brief = "Tab: move to session",
        action = wezterm.action_callback(function(win, pane)
          session_ops.choose_session(win, pane, "Move tab to session", true, session_ops.move_tab)
        end),
      },
      {
        brief = "Domain: detach current",
        action = wezterm.action.DetachDomain("CurrentPaneDomain"),
      },
    }
    for _, view in ipairs({
      { name = "Sessions only", filter = "sessions" },
      { name = "Agent panes", filter = "agents" },
      { name = "Blocked agents", filter = "blocked" },
    }) do
      entries[#entries + 1] = {
        brief = "Session tree: " .. view.name,
        action = wezterm.action_callback(function(win, pane)
          open_session_tree(win, pane, view.filter)
        end),
      }
    end
    local reserved = (options.get().picker or {}).workspace_slots or {}
    for _, name in ipairs(ui_sessions.active_names()) do
      if reserved[name] and options.workspace_visible(name) then
        entries[#entries + 1] = {
          brief = "Session: open " .. name,
          action = wezterm.action_callback(function(win, pane)
            for _, live in ipairs(ui_sessions.active_names()) do
              if name == live then
                ui_actions.switch_to_workspace(win, pane, name)
                return
              end
            end
          end),
        }
      end
    end
    for _, provider in ipairs(launcher.providers()) do
      entries[#entries + 1] = {
        brief = provider.palette_title
          or (
            (launcher.can_create(provider) and "Session: new or open from " or "Session: open from ") .. provider.name
          ),
        action = wezterm.action_callback(function(win, pane)
          launcher.open(win, pane, provider.key or provider.name)
        end),
      }
    end
    return entries
  end)
end

return M
