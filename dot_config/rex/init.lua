-- Rex config.
package.path = os.getenv("HOME") .. "/.local/share/nvim/lazy/vim-rex-navigator/rex/?.lua;" .. package.path
local keys = { left = "cmd+shift+h", down = "cmd+shift+j", up = "cmd+shift+k", right = "cmd+shift+l" }
local ok, nav = pcall(require, "vim-rex-navigator")
if ok then
  nav.setup {
    focus_left = keys.left, focus_down = keys.down, focus_up = keys.up, focus_right = keys.right,
    focus_wrap = true,
    move = false, resize = false, close = false,
  }
  -- The plugin swallows the chord while a pane is zoomed. Rex's own focus
  -- unzooms and moves, so do that; otherwise fall through to the plugin.
  -- ponytail: a zoomed nvim loses split navigation, unzoom first if that bites.
  for dir, key in pairs(keys) do
    rex.bind(key, function()
      local view = rex.session.view({})
      for _, w in ipairs(view.windows) do
        if w.window_id == view.active_window_id and w.zoomed_block_id then
          rex.session.focus_direction({ direction = dir, wrap = true })
          return true
        end
      end
      return false
    end)
  end
else
  rex.log("warn", "vim-rex-navigator not installed, pane focus keys skipped")
end

-- Cycle sessions like tmux prefix+( / ). Needs Settings → Rex Server → Remote Control.
rex.bind("cmd+shift+p", "session.previous")
rex.bind("cmd+shift+n", "session.next")

-- Jump straight to the Nth session. Rex matches key names through the keyboard
-- layout and only on unshifted keys, so "cmd+2" can never fire on AZERTY (2 needs
-- shift). [DigitN] names the physical key of the digit row instead.
-- Asks the app through client.perform, which needs Remote Control on.
local function app_client()
  for _, c in ipairs(rex.call("client.list", {}).clients) do
    if c.info and c.info.kind == "app" then return c.client_id end
  end
end
local function goto_session(i)
  local s = rex.call("session.list", {}).sessions[i]
  local app = app_client()
  if s and app then
    rex.call("client.perform", { client_id = app, action = "session.select", args = { session_id = s.session_id } })
  end
  return true
end
for i = 1, 9 do
  rex.bind("cmd+[Digit" .. i .. "]", function() return goto_session(i) end)
end

-- Program Resume (OSC 7577): trust nvim-osc7577's resume command, `nvim -S <session file>`.
local state = os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")
rex.set("resume.trust", {
  nvim = {
    command = { "nvim", "-S", rex.match.under(state .. "/nvim/osc7577") },
    flags = { ["-S"] = { "drop", values = 1 } },
  },
})

-- Keyboard copy mode (tmux prefix+[) until Rex ships a native one:
-- opens the pane text in nvim, y copies to the clipboard and closes, q quits.
-- cmd+shift+y: unshifted key so it works on AZERTY (see the Digit note above).
require("copy_mode")
rex.bind("cmd+shift+y", "copy_mode")

-- Pickers run in a small centered float that closes when the script exits.
-- No interactive zsh: .zshrc costs over a second per float. The scripts only
-- need these directories (rex, fzf, jq via mise, zoxide) ahead of the PATH.
local home = os.getenv("HOME")
local picker_path = table.concat({
  home .. "/bin",
  home .. "/.local/share/mise/shims",
  "/opt/homebrew/bin",
  home .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS",
}, ":")
local function picker(script, bounds)
  return function()
    return rex.session.new_layer{
      bounds = bounds,
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "/bin/sh", "-c", 'PATH="$1:$PATH" exec "$2"', "sh", picker_path, script } },
      },
    }
  end
end

-- Project picker (tmux-sessionizer). cmd+shift+t: unshifted key for AZERTY.
-- fzf picks a ~/src project, rex-sessionizer opens or switches to its session.
rex.action{
  name = "sessionizer",
  title = "Open Project",
  description = "Pick a project under ~/src and open or switch to its session.",
  run = picker("rex-sessionizer", { 0.2, 0.25, 0.6, 0.5 }),
}
rex.bind("cmd+shift+t", "sessionizer")

-- Agents: cmd+shift+a toggles our own block (agents_block.lua), a live list of
-- the running agents. Blocks need Rex Server 1.1; on 1.0 the key opens the fzf
-- picker instead. On 1.1 the picker stays on cmd+shift+e (unshifted key for
-- AZERTY) as the fallback until the block has proven itself.
local agents_bounds = { 0.1, 0.1, 0.8, 0.8 }
local agents_picker = picker("rex-agents", agents_bounds)
if rex.plugin then
  package.path = package.path .. ";" .. home .. "/.config/rex/?.lua"
  local loaded, err = pcall(rex.plugin, { name = "dotfiles.agents", module = "agents_block" })
  if not loaded then
    rex.log("warn", "agents block not loaded: " .. tostring(err))
  end

  local flavor = "dotfiles.agents.board"
  local function open_layer()
    local view = rex.session.view({})
    for _, w in ipairs(view and view.windows or {}) do
      if w.window_id == view.active_window_id then
        for _, layer in ipairs(w.layers or {}) do
          for _, block in ipairs(layer.kind ~= "tiled" and layer.blocks or {}) do
            if block.flavor == flavor then return layer.layer_id end
          end
        end
      end
    end
  end
  rex.action{
    name = "agents",
    title = "Agents",
    description = "Show or hide the live list of running agents.",
    run = function()
      if not loaded then return agents_picker() end
      local layer_id = open_layer()
      if layer_id then return rex.session.close_layer{ layer_id = layer_id } end
      local layer, open_err = rex.session.new_layer{
        bounds = agents_bounds,
        focus = true,
        layout = { block = { flavor = flavor, label = "agents", options = { float = true } } },
      }
      if layer then return layer end
      -- rex.plugin does not raise when the module is missing or broken, so a
      -- block that cannot open only shows up here.
      rex.log("warn", "agents block not opened: " .. tostring(open_err))
      return agents_picker()
    end,
  }
  rex.action{
    name = "agents_picker",
    title = "Go to Agent (picker)",
    description = "Pick a running agent across all sessions and jump to its pane.",
    run = agents_picker,
  }
  rex.bind("cmd+shift+e", "agents_picker")
else
  rex.action{
    name = "agents",
    title = "Go to Agent",
    description = "Pick a running agent across all sessions and jump to its pane.",
    run = agents_picker,
  }
end
rex.bind("cmd+shift+a", "agents")

-- Close the worktree of the current tab: closes the tab and, once its PR is
-- merged and its plans are done, removes the worktree and the branch too.
rex.action{
  name = "close_worktree",
  title = "Close Worktree",
  description = "Close this tab; if its branch is merged, remove the worktree and the branch.",
  run = picker("rex-close-worktree", { 0.2, 0.35, 0.6, 0.3 }),
}
rex.bind("cmd+shift+w", "close_worktree")
