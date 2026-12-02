local root = assert(os.getenv("SESSION_TREE_SOURCE"))
package.path = root .. "/plugin/?.lua;" .. package.path
debug = nil
local plugin = dofile(root .. "/plugin/init.lua")
local wezterm = require("wezterm")
local config = wezterm.config_builder()
config.keys = { { key = "x", mods = "ALT", action = wezterm.action.Nop } }
plugin.apply_to_config(config, {})
assert(#config.keys == 1, "plugin added a default binding")
assert(config.key_tables.session_tree_selector)
local bound = {}
for _, binding in ipairs(config.key_tables.session_tree_selector) do
  bound[binding.key] = true
end
for _, key in ipairs({ "x", "X", "t", "m", "r", "M" }) do
  assert(bound[key], "the session tree has no row action on " .. key)
end
local description = require("session_tree.switcher").session_tree_description()
for _, hint in ipairs({ "x close", "X close immediately", "t new tab", "m move", "r rename", "M merge" }) do
  assert(description:find(hint, 1, true), "the session tree help omits " .. hint)
end
assert(plugin.open() and plugin.provider("!"))
local tree = require("session_tree.session_tree").build({})
assert(type(tree.workspaces) == "table")
local rows = require("session_tree.tree_rows").new({
  ribbon = require("session_tree.ribbon"),
  icons = { session = "", tab = "", attn = "" },
})
local output = rows(
  { workspaces = { { name = "default", index = 1, tabs = {}, window_count = 1 } } },
  {},
  "all",
  { name = "#ffffff", chrome = "#888888" }
)
assert(#output == 1 and output[1].id == "ws:default")
local function record(id, host, state, subject, progress)
  return {
    pane_id = id,
    domain = host,
    status = state,
    subject = subject,
    progress = progress,
    unseen = true,
    title = "codex",
    agent = "codex",
    repo = "",
    cwd = "",
    reason = "",
  }
end
local fixtures = {
  workspaces = {
    {
      name = "default",
      index = 1,
      domain = false,
      tabs = {
        {
          index = 1,
          tab_id = 7,
          title = "work",
          panes = {
            record(1, "local", "done", "日本語", { Percentage = 5 }),
            record(2, "ssh:arrakis", "working", "Check the build", { Percentage = 100 }),
          },
        },
      },
    },
  },
}
local function start_cell(label, word)
  local text = label:gsub("\27%[[%d;:]*m", "")
  return wezterm.column_width(text:sub(1, assert(text:find(word, 1, true), text) - 1))
end
for _, width in ipairs({ 100, 140 }) do
  local list = rows(fixtures, {}, "all", {}, width)
  local a, b = list[3].label, list[4].label
  for _, pair in ipairs({ { "codex", "codex" }, { "@localhost", "@arrakis" }, { "5%", "100%" }, { "Unread", "Unread" } }) do
    assert(start_cell(a, pair[1]) == start_cell(b, pair[2]), "misaligned " .. pair[1])
  end
end
local format = require("session_tree.format")
local opaque = "1vck9ziv21pzp08093vb3nk4634nk760miia5116w45c2ncp4vqc"
local pane = {
  get_foreground_process_name = function()
    return "/tmp/" .. opaque
  end,
  get_title = function()
    return "shell prompt"
  end,
}
assert(format.pane_proc(pane, "claude") == "claude")
assert(format.pane_proc(pane, nil) == "")
local tab = {
  get_title = function()
    return ""
  end,
}
assert(format.tab_label(tab, 1, pane, "claude") == "claude")
assert(format.tab_label(tab, 1, pane) == "tab 1")
tab.get_title = function()
  return opaque
end
assert(format.tab_label(tab, 1, pane, "claude") == "claude")
assert(format.tab_label(tab, 1, pane) == "tab 1")
local options = require("session_tree.options")
for placement, scope in pairs({ float = "Pane", auto = "Auto", pane = "Pane", window = "Window" }) do
  options.configure({ picker = { placement = placement } })
  assert(require("session_tree.switcher").session_selector_options({}, "open").scope == scope)
end
assert(not pcall(options.configure, { picker = { placement = "invalid" } }), "invalid picker placement was accepted")
for _, size in ipairs({ 0, -1, 1.1, "large" }) do
  assert(not pcall(options.configure, { picker = { float_size = size } }), "invalid float size was accepted")
end
options.configure({ passthrough_procs = { "zmx" } })
assert(format.is_passthrough("zmx"))
options.configure({ passthrough_procs = { "other" } })
assert(not format.is_passthrough("zmx"))
assert(format.is_passthrough("other"))
assert(format.normalize_proc(".nvim-wrapped") == "nvim")
options.configure({ local_domain = "unix" })
local spawn = assert(require("session_tree.launcher").spawn({
  kind = "spawn",
  cwd = "/tmp",
  command = {},
  environment = {},
}))
assert(spawn.domain.DomainName == "unix", "picker bypassed the persistent local domain")

local session_ops = require("session_tree.session_ops")
for _, name in ipairs({
  "prompt_name",
  "choose_session",
  "confirm",
  "rename_current",
  "move_pane",
  "move_tab",
  "merge_into",
}) do
  assert(type(session_ops[name]) == "function", "session_ops." .. name .. " missing")
end

local sessions = require("session_tree.sessions")
wezterm.GLOBAL.workspace_slots = { default = 1, old = 3 }
wezterm.GLOBAL.workspace_last_active = { old = 42 }
sessions.rename("old", "new")
assert(wezterm.GLOBAL.workspace_slots.new == 3 and wezterm.GLOBAL.workspace_slots.old == nil, "rename lost the slot")
assert(sessions.last_active("new") == 42 and sessions.last_active("old") == nil, "rename lost the recency")

local launcher = require("session_tree.launcher")
local attached
local fake_window = {
  perform_action = function(_, action)
    attached = tostring(action)
  end,
}
assert(launcher.attach({ kind = "attach", domain = "local" }, fake_window, pane))
assert(attached:find("AttachDomain", 1, true) and attached:find("local", 1, true))
local _, attachment_error = launcher.attach({ kind = "attach", domain = "missing-test-domain" }, fake_window, pane)
assert(attachment_error and attachment_error:find("missing-test-domain", 1, true))
local manifest = os.getenv("HOME") .. "/creates.json"
local file = assert(io.open(manifest, "w"))
file:write('{"actions":{"picker.create":{},"picker.list":{}}}')
file:close()
assert(launcher.can_create({ manifest = manifest }), "manifest with picker.create reported no creation")
assert(
  not launcher.can_create({ manifest = os.getenv("HOME") .. "/absent.json" }),
  "missing manifest reported creation"
)
assert(launcher.can_create({ native = true }), "native provider reported no creation")
options.configure({ workspace_state_dir = os.getenv("HOME") .. "/session-state" })
local registry = require("session_tree.native_sessions")
registry.register("persistent", os.getenv("HOME"))
package.loaded["session_tree.native_sessions"] = nil
registry = require("session_tree.native_sessions")
assert(registry.list().persistent.cwd == os.getenv("HOME"), "native session was lost on reload")
registry.rename("persistent", "renamed")
assert(registry.list().renamed and not registry.list().persistent, "native rename left the previous name")
assert(wezterm.GLOBAL.native_workspaces.renamed and not wezterm.GLOBAL.native_workspaces.persistent)
registry.register("occupied", os.getenv("HOME"))
assert(not registry.rename("renamed", "occupied"), "rename replaced an existing saved session")
assert(registry.list().renamed and registry.list().occupied, "a refused rename changed registrations")
assert(not pcall(registry.register, "bad\nname", "/tmp"), "invalid session name was accepted")
registry.delete("renamed")
assert(not registry.list().renamed, "deleted native session remains registered")
assert(not pcall(registry.delete, "default"), "default session was deleted")
return config
