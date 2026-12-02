package.path = assert(arg[1]) .. "/?.lua;" .. package.path
local commands, deferred, displayed, handlers = {}, {}, {}, {}
local live_names, opened_provider, switched_workspace = { "default", "review", "task-queue" }
local active_table
local action = setmetatable({}, {
  __index = function(self, name)
    local constructor = function(value)
      return { [name] = value }
    end
    rawset(self, name, constructor)
    return constructor
  end,
})
local wezterm = {
  GLOBAL = {},
  action = action,
  action_callback = function(callback)
    return callback
  end,
  on = function(name, handler)
    handlers[name] = handler
  end,
  time = {
    call_after = function(_, callback)
      deferred[#deferred + 1] = callback
    end,
  },
  run_child_process = function(argv)
    commands[#commands + 1] = argv
    return true, "panes"
  end,
  json_parse = function()
    return {
      { pane_id = 1, workspace = "default", tab_id = 1 },
      { pane_id = 2, workspace = "target", tab_id = 2 },
    }
  end,
}
package.loaded.wezterm = wezterm
package.loaded["session_tree.options"] = {
  selector_scope = function()
    return "Auto"
  end,
  get = function()
    return { picker = { workspace_slots = { ["task-queue"] = 99, review = 8 } } }
  end,
  workspace_visible = function(name)
    return name ~= "task-queue"
  end,
}
package.loaded["session_tree.actions"] = {
  switch_to_workspace = function(_, _, name)
    switched_workspace = name
  end,
}
package.loaded["session_tree.adapters"] = { badges = { name = tostring }, panes = {} }
package.loaded["session_tree.sessions"] = {
  active_names = function()
    return live_names
  end,
}
package.loaded["session_tree.launcher"] = {
  providers = function(require_shortcut)
    local providers = { { name = "seshy", key = "$" } }
    if not require_shortcut then
      providers[#providers + 1] = { name = "tq", palette_title = "Queue: browse attempts" }
    end
    return providers
  end,
  can_create = function()
    return false
  end,
  open = function(_, _, key)
    opened_provider = key
  end,
  cancel = function() end,
  prefetch = function() end,
}
package.loaded["session_tree.tree_rows"] = {
  new = function()
    return function(_, by_id)
      by_id["ws:target"] = { workspace = "target" }
      return { { id = "ws:target", label = "target" } }
    end
  end,
}
local window = {
  active_key_table = function()
    return active_table
  end,
  active_workspace = function()
    return "default"
  end,
  window_id = function()
    return 1
  end,
  perform_action = function(_, value)
    if value == action.PopKeyTable then
      active_table = nil
      return
    end
    if value.ActivateKeyTable then
      active_table = value.ActivateKeyTable.name
    end
    if value.InputSelector then
      displayed.selector = value.InputSelector
    end
    if value.Confirmation then
      displayed.confirmation = value.Confirmation
    end
  end,
}
local pane = {
  get_dimensions = function()
    return { cols = 80 }
  end,
  pane_id = function()
    return 1
  end,
}
local switcher = require("session_tree.switcher")
local config = {}
switcher.setup(config, nil, {
  tree = function()
    return {}
  end,
  colors = function()
    return {}
  end,
})
local keys = {}
local palette = {}
for _, entry in ipairs(handlers["augment-command-palette"]()) do
  palette[entry.brief] = entry.action
end
assert(
  palette["Session tree: Sessions only"]
    and palette["Session tree: Agent panes"]
    and palette["Session tree: Blocked agents"]
)
palette["Queue: browse attempts"](window, pane)
assert(opened_provider == "tq", "queue command did not open the configured provider")
assert(not palette["Session: open task-queue"], "hidden workspace gained a session shortcut")
assert(not switcher.session_tree_description():find("tq", 1, true), "unbound provider appeared in the switcher")
palette["Session: open review"](window, pane)
assert(switched_workspace == "review")
live_names, switched_workspace = { "default" }, nil
palette["Session: open review"](window, pane)
assert(not switched_workspace, "stale palette command reopened a closed workspace")
local shifted = {}
for _, binding in ipairs(config.key_tables.session_tree_selector) do
  keys[binding.key] = binding
  if binding.mods == "SHIFT" then
    shifted[binding.key] = true
  end
end
assert(keys.x and keys.X, "both close bindings must be registered")
assert(shifted.X and shifted.M and shifted["$"], "physical shifted shortcuts must retain their modifier")
local function select(key)
  active_table = nil
  displayed = {}
  switcher.open(window, pane)
  keys[key].action(window, pane)
  displayed.selector.action(window, pane, "ws:target")
end
local inspect = require("session_tree.inspect")
local fake_pane = {
  get_semantic_zones = function()
    return {
      { semantic_type = "Input", text = "make check" },
      { semantic_type = "Output", start_x = 0, start_y = 4, end_x = 10, end_y = 40 },
      { semantic_type = "Prompt" },
      { semantic_type = "Input", text = "unfinished" },
    }
  end,
  get_text_from_semantic_zone = function(_, zone)
    return zone.text
  end,
  get_text_from_region = function(_, _, top, _, bottom)
    assert(top == 21 and bottom == 40)
    return "tests passed"
  end,
}
local lines = inspect.choices(fake_pane)
assert(lines[1].label == "$ make check" and lines[2].label == "tests passed")
assert(inspect.choices(nil)[1].label:find("closed"))
assert(inspect
  .choices({
    get_semantic_zones = function()
      return {}
    end,
  })[1].label
  :find("No shell command"))
assert(keys.i and not switcher.session_selector_options({}, "open").alphabet:find("i", 1, true))
select("?")
assert(displayed.selector.title == "Session keys")
local help = {}
for _, choice in ipairs(displayed.selector.choices) do
  help[choice.id] = choice.label
end
assert(help["$"]:find("seshy") and help["X"]:find("close immediately") and shifted["?"])
displayed.selector.action(window, pane, nil)
assert(displayed.selector.title == "Sessions" and active_table == "session_tree_selector")
select("x")
assert(#commands == 0, "x closed the target before confirmation")
assert(displayed.confirmation.message == "Close session target?")
displayed.confirmation.cancel(window, pane)
assert(#commands == 0, "cancellation closed the target")
assert(#deferred == 1, "cancellation did not schedule reopening the tree")
select("x")
displayed.confirmation.action(window, pane)
assert(#commands == 2 and commands[2][4] == "kill-pane", "confirmation did not close the target")
assert(commands[2][5] == "--pane-id=2", "confirmation closed the wrong pane")
commands = {}
select("X")
assert(not displayed.confirmation, "Shift+x asked for confirmation")
assert(#commands == 2 and commands[2][4] == "kill-pane", "Shift+x did not close immediately")
assert(commands[2][5] == "--pane-id=2", "Shift+x closed the wrong pane")
print("Session close confirmation, cancellation, and immediate close passed")

active_table = nil
switcher.open(window, pane)
local previous_selector = displayed.selector
keys.Escape.action(window, pane)
switcher.open(window, pane)
local current_selector = displayed.selector
previous_selector.action(window, pane, nil)
assert(active_table == "session_tree_selector", "a stale selector callback removed the current key table")
current_selector.action(window, pane, nil)
assert(active_table == nil, "the current selector did not release its key table")
print("Selector callback ownership passed")
