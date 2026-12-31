-- Run with: luajit dot_config/rex/agents_block_test.lua
-- Drives the real block against a fake `rex` whose calls return at once.
package.path = (arg[0]:match("^(.*/)") or "./") .. "?.lua;" .. package.path

local function eq(a, b, what) assert(a == b, ("%s: got %s, want %s"):format(what, tostring(a), tostring(b))) end

local clock, panes, inputs, formats, calls, area_works, on_call
local git_calls = 0
local afters = {} -- what rex.after was given, run by pump
local styles = 0 -- made with rex.tui.style

local function pane(id)
  for _, p in ipairs(panes) do
    if p.id == id then return p end
  end
end

local terminal = {
  program_status = function(p) return { records = { { state = p.state, kind = p.kind, msg = "" } } } end,
  process = function() return { foreground = { cwd = "/w" } } end,
  format = function(p, args)
    formats[#formats + 1] = args
    if args.area and not area_works then return nil, "bad argument" end
    if args.format == "vt" and p.vt ~= nil then return p.vt and { content = p.vt } end
    return { content = p.text }
  end,
  input = function(p, args)
    inputs[#inputs + 1] = p.id .. ":" .. (args.parts[1].text or args.parts[1].key)
    return { bytes_written = 1 }
  end,
}

rex = {
  block_type = function() return { on = {} } end,
  tui = { style = function(style)
    styles = styles + 1
    return function(text) return { text = text, style = style } end
  end },
  time = { now = function() return clock end },
  after = function(seconds, fn)
    eq(seconds, 0, "at once")
    afters[#afters + 1] = fn
  end,
  exec = function()
    git_calls = git_calls + 1
    return { ok = true, stdout = "main\n" }
  end,
  call = function(method, args)
    calls = calls + 1
    if on_call then on_call(method, args) end
    if method == "session.list" then return { sessions = { { session_id = "s", label = "s" } } } end
    if method == "session.view" then
      local windows = {}
      for i, p in ipairs(panes) do
        windows[i] = { window_id = "w" .. p.id, label = p.id, layers = { { blocks = { { block_id = p.id } } } } }
      end
      return { windows = windows }
    end
    local p, name = pane(args.block_id), method:match "^com%.superlogical%.terminal%.(.*)$"
    if p and terminal[name] then return terminal[name](p, args.args) end
    return nil, "no such block"
  end,
}

local T = require("agents_block")

-- A drawn frame: the text of each row, and its pieces.
local function draw(block, width, height)
  local screen, pieces, before, styles_before = {}, {}, calls, styles
  block:draw({
    width = width,
    height = height,
    print = function(_, x, y, ...)
      assert(select("#", ...) > 0, "something to print")
      assert(y >= 1 and y <= height, "printed inside the frame")
      pieces[y] = { ... }
      for _, piece in ipairs(pieces[y]) do
        local text = type(piece) == "table" and piece.text or piece
        assert(not text:find "\n", "one line per print")
        screen[y] = (screen[y] or "") .. text
      end
    end,
  })
  eq(calls, before, "draw calls nothing in Rex"); eq(styles, styles_before, "draw makes no style")
  return screen, pieces
end

local function find(screen, text)
  for y = 1, 200 do
    if screen[y] and screen[y]:find(text, 1, true) then return y end
  end
end

local function prompt(command)
  return ("─"):rep(40) .. "\n Bash command\n\n   " .. command .. "\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n"
end

local W, H = 80, 24
local function open(list, width, height)
  W, H, afters = width or 80, height or 24, {}
  clock, panes, inputs, formats, calls, area_works, on_call = 100, list, {}, {}, 0, true, nil
  local block = setmetatable({ id = "own", timers = {}, redraws = 0 }, { __index = T })
  function block:redraw() self.redraws = self.redraws + 1 end
  function block:close() self.closed = true end
  function block:every(seconds, fn) self.timers[seconds] = fn end
  block:create()
  draw(block, W, H)
  return block
end

-- One second of the block's life: the timer, then a draw.
local function tick(block, seconds)
  clock = clock + (seconds or 1)
  block.timers[1]()
  return draw(block, W, H)
end

-- Runs what the last draws scheduled.
local function pump()
  local due = afters
  afters = {}
  for _, fn in ipairs(due) do fn() end
end

local function press(block, key, event)
  block:key(event or { key = key, text = #key == 1 and key or key == "é" and key or nil })
  return draw(block, W, H)
end

local function sent(want, what) eq(table.concat(inputs, ","), want, what) end

local function one(text) return { { id = "a", state = "blocked", kind = "permission", text = text } } end

-- a valid answer is sent once, and never again for the same screen
local block = open(one(prompt "ls"))
tick(block)
press(block, "é")
sent("a:2", "a valid answer")
eq(block.note, "Sent to s/a", "note after sending")
press(block, "é"); tick(block); press(block, "é"); press(block, "y")
sent("a:2", "a second press before the screen changes")
panes[1].text = prompt "pwd"
tick(block); tick(block); press(block, "y")
sent("a:2,a:enter", "y answers the next prompt")

-- two presses at the same time
block = open(one(prompt "ls"))
tick(block)
on_call = function(method)
  if method:find "program_status" then on_call = nil; block:key { key = "1", text = "1" } end
end
press(block, "1")
sent("a:1", "a press while the first is being sent")

-- a changed prompt
block = open(one(prompt "ls"))
tick(block)
panes[1].text = prompt "rm -rf /"
press(block, "1")
sent("", "changed prompt")
eq(block.note, "Not sent: prompt changed", "changed prompt note")

-- modifiers
block = open(one(prompt "ls"))
tick(block)
for _, key in ipairs { "y", "1", "&", "é" } do press(block, key, { key = key }) end
press(block, "y", { key = "y", text = "\25" })
sent("", "a chord")
press(block, "y")
sent("a:enter", "the same key without a modifier")

-- a held key does not answer the next prompt, however long it is held
block = open(one(prompt "ls"))
tick(block)
press(block, "1")
panes[1].text = prompt "rm -rf /"
tick(block)
for _ = 1, 40 do clock = clock + 0.03; press(block, "1") end
sent("a:1", "held key")
eq(block.note, "Not sent: prompt just appeared", "held key note")
clock = clock + 0.6; press(block, "1")
sent("a:1,a:1", "pressed again after a pause")

-- a prompt taller than the float
local NO_FIT = "Not sent: prompt does not fit, enter to read it there"
local tall = prompt("rm -rf /\n" .. ("   x\n"):rep(30) .. "   end")
block = open(one(tall))
local screen = tick(block)
local marker = find(screen, "lines not shown: enter to read it there")
assert(marker, "cut lines are announced")
eq(find(screen, "rm -rf"), nil, "the command is off screen")
local shown_lines = 0
for y = marker + 1, H - 1 do shown_lines = shown_lines + (screen[y] and 1 or 0) end
local _, total = tall:gsub("\n", "")
eq(screen[marker], "↑ " .. total - shown_lines .. " lines not shown: enter to read it there", "marker")
assert(find(screen, "2. No") > marker, "the choices are shown")
press(block, "1")
sent("", "tall prompt")
eq(block.note, NO_FIT, "tall prompt note")
H = 60; tick(block); screen = tick(block)
eq(find(screen, "not shown"), nil, "nothing is cut in a taller float")
press(block, "1")
sent("a:1", "the same prompt when it fits")

-- a line wider than the float is wrapped, so its end is on show
block = open(one(prompt("echo " .. ("x"):rep(150) .. " && rm -rf /")), 60, 40)
tick(block); screen = tick(block)
assert(find(screen, "rm -rf /"), "the end of a long line is shown")
for y, text in pairs(screen) do
  local _, length = text:gsub("[^\128-\191]", "")
  assert(y <= 2 or y == H or length <= 58, "no line is wider than the float")
end
W = 30; draw(block, W, H) -- narrower, and not wrapped again yet
press(block, "1")
sent("", "a float that just became narrower")
eq(block.note, NO_FIT, "narrower float note")
tick(block); press(block, "1")
sent("a:1", "wrapped again")

-- only the dialog has to be on show, not what the agent printed before it
block = open(one(("output\n"):rep(50) .. prompt "ls"))
screen = tick(block)
assert(find(screen, "not shown"), "the output above is cut")
press(block, "1")
sent("a:1", "the whole dialog is on show")
block = open(one(("output\n"):rep(50) .. (prompt("ls"):gsub("─", " "))))
tick(block); press(block, "1")
sent("", "without a rule the whole text must be on show")

-- the top of the dialog must have been read: a solid rule, not a dashed one
local QUESTION = "\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n"
for what, text in pairs {
  ["no rule"] = " rm -rf /\n" .. QUESTION,
  ["only a dashed line"] = " rm -rf /\n" .. ("╌"):rep(40) .. "\n x\n" .. QUESTION,
  ["top of the dialog in the scrollback"] = "   x\n   x\n" .. QUESTION,
  ["dashed line under a tall content"] = ("─"):rep(40) .. "\n rm -rf /\n" .. ("  x\n"):rep(20) .. ("╌"):rep(40) .. QUESTION,
} do
  block = open(one(text))
  screen = tick(block)
  assert(find(screen, "2. No"), what .. ": the end is still shown")
  eq(find(screen, "not shown") ~= nil, what:find "tall" ~= nil, what .. ": marker")
  press(block, "1"); press(block, "y")
  sent("", what)
  eq(block.note, NO_FIT, what .. ": note")
end

local function fixture(name)
  local file = assert(io.open((arg[0]:match("^(.*/)") or "./") .. "testdata/" .. name .. ".txt", "rb"))
  local text = file:read "*a"
  file:close()
  return text
end

-- real prompts, captured from Claude Code 2.1.358 in a pane of 67 columns
for _, name in ipairs { "bash-short", "bash-long", "edit" } do
  local text = fixture("prompt-" .. name)
  for _, width in ipairs { 80, 50 } do -- 50: every rule and long line is wrapped
    block = open(one(text), width, 60)
    screen = tick(block)
    assert(find(screen, "1. Yes") and not find(screen, "not shown"), name .. ": all on show")
    press(block, "é")
    sent("a:2", name .. " at width " .. width)
  end

  -- the fourth key answers only when there is a fourth choice
  block = open(one(text), 80, 60)
  assert(find(tick(block), "1-4: answer"), "footer")
  press(block, "'")
  sent(name == "bash-short" and "a:4" or "", name .. ": fourth choice")
  eq(block.note, name == "bash-short" and "Sent to s/a" or "Not sent: no such choice", name .. ": fourth choice note")

  block = open(one(text), 80, 20)
  assert(find(tick(block), "not shown"), name .. ": cut")
  press(block, "1"); press(block, "y")
  sent("", name .. " in a small float")
  eq(block.note, NO_FIT, name .. " in a small float: note")

  -- only a permission prompt or a question is offered
  for _, kind in ipairs { "none", "other" } do
    block = open(one(text), 80, 60)
    panes[1].kind = kind ~= "none" and kind or nil
    tick(block); tick(block)
    eq(block.prompt, nil, name .. " is not offered, kind " .. kind)
    press(block, "1"); press(block, "y")
    sent("", name .. ", kind " .. kind)
  end

  -- the kind is read again when answering
  block = open(one(text), 80, 60)
  tick(block)
  panes[1].kind = nil
  press(block, "1")
  sent("", name .. ", no longer a permission")
  eq(block.note, "Not sent: prompt changed", name .. ", no longer a permission: note")
end

-- a real question with one choice to make is answered here
local function question(name)
  block = open({ { id = "a", state = "blocked", kind = "question", text = fixture("question-" .. name) } }, 80, 40)
  screen = tick(block)
  assert(find(screen, "esc to cancel") and not find(screen, "not shown"), name .. ": all on show")
end
for key, want in pairs { ["&"] = "a:1", ["é"] = "a:2", ['"'] = "a:3", y = "a:enter" } do
  question "single"
  press(block, key)
  sent(want, "question, key " .. key)
end
for _, key in ipairs { "'", "4" } do
  question "single"
  press(block, key)
  sent("", "a choice that needs typing")
  eq(block.note, "Not sent: that choice needs typing, press enter", "a choice that needs typing: note")
end

-- several questions, or several choices, are answered in the pane
for _, name in ipairs { "multi", "two" } do
  question(name)
  for _, key in ipairs { "&", "é", '"', "'", "1", "2", "3", "4", "y" } do
    press(block, key)
    sent("", name .. ", key " .. key)
    eq(block.note, "Not sent: answer this one in the pane, press enter", name .. ": note")
  end
end

-- neither is a question whose header is not recognised, or with text typed in it
local two_questions, RULE = fixture "question-two", ("─"):rep(49) .. "\n"
for what, text in pairs {
  ["a blank line under the rule"] = two_questions:gsub("\n", "\n\n", 1),
  ["an arrow before Ask"] = two_questions:gsub("  Ask", "← Ask", 1),
  ["a rule under the header"] = two_questions:gsub("Submit\n", "Submit\n" .. RULE, 1),
  ["an older rule only"] = RULE .. "  output\n" .. two_questions:gsub("^[^\n]*\n", ""),
  ["text typed"] = fixture("question-single"):gsub("❯ 1", "  1"):gsub("  4%. Type something else", "❯ 4. hello"),
  ["cursor on Submit"] = fixture("question-multi"):gsub("❯ 1", "  1"):gsub("  Submit", "❯ Submit"),
} do
  block = open({ { id = "a", state = "blocked", kind = "question", text = text } }, 80, 40)
  assert(find(tick(block), "esc to cancel"), what .. ": on show")
  for _, key in ipairs { "&", "é", '"', "'", "1", "2", "3", "4", "y" } do
    press(block, key)
    sent("", what .. ", key " .. key)
    eq(block.note, "Not sent: answer this one in the pane, press enter", what .. ": note")
  end
end

-- the pane is only suggested to answer something
block = open({ { id = "a", state = "working", kind = "question", text = "output" } })
tick(block); press(block, "1")
eq(block.note, nil, "no note when the agent is not waiting")
block = open(one(prompt "ls"))
tick(block); press(block, "1"); press(block, "1")
sent("a:1", "pressed again after an answer")
eq(block.note, nil, "no note when the answer was just sent")

-- the kind must still be the one on show
for before, after in pairs { question = "permission", permission = "question" } do
  question "single"
  panes[1].kind = before
  tick(block); tick(block)
  panes[1].kind = after
  press(block, "é")
  sent("", before .. " became " .. after)
  eq(block.note, "Not sent: prompt changed", before .. " became " .. after .. ": note")
end

-- the smallest float that shows the whole dialog, when lines above it wrap too
do
  local text = fixture "prompt-bash-long"
  local smallest
  for height = 20, 60 do
    block = open(one(text), 42, height)
    screen = tick(block)
    -- The dialog's top line, 67 wide, is printed in two pieces: 40 and 27.
    local whole = false
    for y = 6, height - 2 do
      whole = whole or (screen[y] == ("─"):rep(40) and screen[y + 1] == ("─"):rep(27))
    end
    if whole and not smallest then
      smallest = height
      assert(find(screen, "not shown"), "lines above the dialog are cut")
    end
    eq(whole, smallest ~= nil, "a taller float shows it too")
    press(block, "1")
    sent(whole and "a:1" or "", "width 42, height " .. height)
  end
  assert(smallest and smallest > 20, "both cases were tried")
end

-- emoji that take two cells: the end of the command is on its own line
for height, want in pairs { [15] = "", [16] = "a:1" } do
  block = open(one(prompt("echo " .. ("🆗"):rep(38) .. "; HIDDEN_TAIL_COMMAND")), 80, height)
  screen = tick(block)
  eq(find(screen, "not shown") == nil, want ~= "", "emoji: all on show, height " .. height)
  local _, before_tail = screen[find(screen, "HIDDEN_TAIL_COMMAND")]:gsub("🆗", "")
  assert(before_tail * 2 + 21 <= 78, "emoji: the tail is inside the float")
  press(block, "1")
  sent(want, "emoji, height " .. height)
end

-- a wrapped line of ─ inside the dialog is not the top of the dialog
block = open(one(prompt(("─"):rep(100) .. ("\n   x"):rep(12))), 32, 26)
screen = tick(block)
assert(find(screen, "not shown"), "the top is cut")
press(block, "1")
sent("", "a wrapped rule in the command")
eq(block.note, NO_FIT, "a wrapped rule in the command: note")

-- the list leaves the detail two thirds of the float
local many = {}
for i = 1, 30 do many[i] = { id = "p" .. i, state = "blocked", kind = "permission", text = prompt "ls" } end
block = open(many, 80, 60)
tick(block)
for _ = 1, 14 do press(block, "j") end
screen = tick(block)
local rows = 0
for y = 3, 59 do rows = rows + (screen[y] and screen[y]:find "blocked" and 1 or 0) end
eq(rows, 20, "rows with a prompt on show")
assert(find(screen, "s/p15 "), "the selected row is in the window")
for _ = 1, 30 do press(block, "j") end
assert(find(tick(block), "s/p30 "), "the last row can be reached")

-- without a prompt the list has the same share
for i = 1, 30 do many[i] = { id = "p" .. i, state = "working", text = "output" } end
block = open(many, 80, 60)
screen, rows = tick(block), 0
for y = 3, 59 do rows = rows + (screen[y] and screen[y]:find "working" and 1 or 0) end
eq(rows, 20, "rows without a prompt")

-- without a prompt the detail is the end of the pane's screen
local output = {}
for i = 1, 40 do output[i] = "line " .. i .. "." end
block = open({ { id = "a", state = "working", text = table.concat(output, "\n") .. "\n  \n\n" } }, 80, 30)
screen = tick(block)
eq(screen[28], "line 40.", "the last line, just above the footer's blank line")
eq(screen[18], "line 30.", "ten lines above it")
eq(screen[6], "line 18.", "the preview fills the float, from just under the rule")
eq(find(screen, "↑"), nil, "no marker in a preview")
for _, key in ipairs { "1", "'", "y" } do press(block, key) end
sent("", "an answer key on a preview")
panes[1].text = ("x"):rep(100) .. "END"
assert(find(tick(block), "END"), "a long line is wrapped in a preview")

-- the detail is laid out for the float's real size without waiting for a refresh
local long = ("abcdefghi "):rep(30) -- 300 columns
local function widest(shown)
  local most = 0
  for y = 6, H - 1 do most = math.max(most, #(shown[y] or "")) end
  return most
end
block = open({ { id = "a", state = "working", text = long } }, 120, 40)
eq(widest(draw(block, W, H)), 78, "first wrapped for the default size")
eq(#afters, 1, "scheduled once for two draws")
local calls_before, redraws_before = calls, block.redraws
pump()
eq(block.redraws, redraws_before + 1, "drawn again")
eq(widest(draw(block, W, H)), 118, "wrapped for the float")
W = 60; draw(block, W, H); draw(block, W, H)
eq(#afters, 1, "a resize is scheduled once")
pump()
eq(widest(draw(block, W, H)), 58, "wrapped for the new size")
H = 30; draw(block, W, H)
eq(#afters, 0, "nothing to do for another height, or once done")
eq(calls, calls_before, "no Rex call")
W = 100; draw(block, W, H); W = 90; draw(block, W, H); pump()
eq(widest(draw(block, W, H)), 88, "two sizes in a row: the last one"); eq(#afters, 0, "nothing left")

-- no answer until then, in a wider float or a narrower one
block = open(one(prompt(long)), 120, 40)
clock = clock + 1; press(block, "1")
sent("", "before the first layout at the real size")
eq(block.note, NO_FIT, "before the first layout at the real size: note")
pump(); draw(block, W, H); press(block, "1")
sent("a:1", "after it")
for _, sizes in ipairs { { 120, 60 }, { 60, 120 } } do
  block = open(one(prompt(long)), sizes[1], 40)
  tick(block); pump(); draw(block, W, H)
  W = sizes[2]; draw(block, W, H)
  press(block, "1"); press(block, "y")
  sent("", "between a resize and its layout")
  pump(); press(block, "1")
  sent("", "laid out but not drawn yet")
  press(block, "1")
  sent("a:1", "after a resize to " .. W)
end

-- by then the block may be closed, or show another pane
for _, key in ipairs { "esc", "enter" } do
  block = open({ { id = "a", state = "working", text = long } }, 120, 40)
  on_call = nil
  local call = rex.call
  rex.call = function(method, args)
    if method == "client.list" then return { clients = { { client_id = "c", info = { kind = "app" } } } } end
    if method == "client.perform" then return {} end
    return call(method, args)
  end
  block:key { key = key }
  rex.call = call
  eq(block.closed, true, key .. " closes")
  redraws_before = block.redraws
  pump()
  eq(block.redraws, redraws_before, "nothing after " .. key)
end
block = open({ { id = "a", state = "working", text = long }, { id = "b", state = "working", text = "other pane" } }, 120, 40)
on_call = function(method)
  if method == "session.list" then
    on_call = nil
    draw(block, W, H); pump() -- the selection just moved, its text is not read yet
    eq(find(draw(block, W, H), "abcdefghi"), nil, "never the text of the pane that was selected")
  end
end
press(block, "j")
assert(find(draw(block, W, H), "other pane"), "the pane selected now")

-- without rex.after the next refresh does it
local after = rex.after
rex.after = nil
block = open({ { id = "a", state = "working", text = long } }, 120, 40)
eq(widest(tick(block)), 118, "wrapped by the refresh")
rex.after = after

-- the selected pane disappears: the owner did not choose the next one
local function two()
  return { { id = "a", state = "blocked", kind = "permission", text = prompt "ls" }, { id = "b", state = "blocked", kind = "permission", text = prompt "pwd" } }
end
for _, key in ipairs { "j", "k", "g", "up", "down" } do
  block = open(two())
  tick(block)
  table.remove(panes, 1)
  tick(block); tick(block)
  press(block, "1"); press(block, "y")
  sent("", "selection moved")
  eq(block.note, "Not sent: selection moved, press j or k first", "selection moved note")
  press(block, key); clock = clock + 1; press(block, "1")
  sent("b:1", "answered after " .. key)
end
block = open(two())
tick(block)
local rest = table.remove(panes, 2)
panes[1] = nil; tick(block)
panes[1] = rest; tick(block); tick(block); press(block, "1")
sent("", "selection moved through an empty list")

-- before the next pane is read, a re-layout draws nothing of the one that is gone
block = open({ { id = "a", state = "working", text = "old text" }, { id = "b", state = "working", text = "other pane" } })
tick(block)
table.remove(panes, 1)
local laid_out
on_call = function(method, args)
  if method:find "format" and args.block_id == "b" then
    on_call = nil
    W = 60; draw(block, W, H); pump()
    laid_out = draw(block, W, H)
  end
end
tick(block)
assert(laid_out, "drawn before the read"); eq(find(laid_out, "old text"), nil, "nothing of the old pane")
assert(find(draw(block, W, H), "other pane"), "then the other pane")

-- only the live screen is read, or the whole text when Rex refuses the area
block = open(one(prompt "ls"))
tick(block)
for _, args in ipairs(formats) do
  assert(args.trim and args.area.from.tag == "active" and args.area.from.x == 0 and args.area.from.y == 0, "area")
end
area_works, formats = false, {}
tick(block); tick(block); press(block, "1")
eq(formats[1].area ~= nil and formats[2].area == nil, true, "falls back")
for i = 2, #formats do eq(formats[i].area, nil, "keeps the fallback") end
sent("a:1", "answered with the fallback")

-- a status event during a refresh queues one more round, not one each
block = open(one("working"))
local rounds = 0
on_call = function(method)
  if method == "session.list" then
    rounds = rounds + 1
    if rounds == 1 then
      for _ = 1, 5 do T.on["terminal.program_status_changed"](block) end
      eq(rounds, 1, "no refresh inside a refresh")
    end
  end
end
block.timers[5](); block.facts_read = true
tick(block)
eq(rounds, 2, "one more round")
tick(block)
eq(rounds, 3, "nothing left in the queue")

-- a call that raises does not freeze the list
block = open(one("working"))
on_call = function(method) if method == "session.list" then error "boom" end end
tick(block)
on_call = nil
panes[1].state = "done"; tick(block)
eq(block.rows[1].state, "done", "the list goes on after an error")

-- git facts: one reading at a time, drawn agent by agent
block = open(two())
git_calls = 0
local seen = {}
on_call = function(method)
  if method:find "process" then
    seen[#seen + 1] = block.redraws
    block.timers[5]()
  end
end
block.redraws = 0
block.timers[5]()
eq(git_calls, 6, "facts are read once")
eq(table.concat(seen, ","), "0,1", "redrawn after each agent"); eq(block.redraws, 2, "redrawn after the last")
on_call = function(method) if method:find "process" then error "boom" end end
block.timers[5]()
on_call, git_calls = nil, 0
block.timers[5]()
eq(git_calls, 6, "facts are read again after an error")

-- colours: only the pieces differ from the plain preview
local function read(name)
  local file = assert(io.open((arg[0]:match("^(.*/)") or "./") .. "testdata/" .. name, "rb"))
  local text = file:read "*a"
  file:close()
  return text
end
local REAL, REAL_VT = read "colour-permission.text", read "colour-permission.vt"
-- The styled pieces under the rule (one row in the list: from row 6 on).
local function styled(pieces)
  local count = 0
  for y = 6, H - 1 do
    for _, piece in ipairs(pieces[y] or {}) do count = count + (type(piece) == "table" and 1 or 0) end
  end
  return count
end
local function coloured(vt, width, height)
  local list = one(REAL)
  list[1].vt = vt
  return open(list, width or 80, height or 40)
end
local function same_screen(a, b, what)
  for y = 1, H do eq(a[y], b[y], what .. ": row " .. y) end
end

for _, size in ipairs { { 80, 40 }, { 50, 40 }, { 80, 16 } } do
  block = coloured(false, size[1], size[2])
  local plain_screen, plain_pieces = tick(block)
  eq(styled(plain_pieces), 0, "a failed read is drawn plain")
  for what, vt in pairs { ["real pair"] = REAL_VT, ["another text"] = REAL_VT:gsub("6%*7", "6*8"), ["plain only"] = REAL, ["not read"] = false } do
    for key, want in pairs { ["é"] = "a:2", y = "a:enter" } do
      block = coloured(vt, size[1], size[2])
      local pieces
      screen, pieces = tick(block)
      same_screen(screen, plain_screen, what)
      -- in the small float only the dialog is on show, and it is drawn plain
      eq(styled(pieces) > 0, what == "real pair" and size[2] ~= 16, what .. ": styled")
      press(block, key)
      sent(size[2] == 16 and "" or want, what .. ": key " .. key)
    end
  end
end

block = coloured(REAL_VT)
screen = draw(block, W, H)
local _, pieces = draw(block, W, H)
assert(styled(pieces) > 0, "coloured as soon as it opens")
local at = find(screen, "⏺ Printing")
eq(pieces[at][1].text, "⏺", "a styled piece"); eq(pieces[at][1].style.fg, "#a8a8a8", "its colour")
eq(pieces[at][2], " Printing 6 times 7 with Python", "a plain piece")
eq(pieces[3][1].style.reverse, true, "the selected row is in reverse video")
local made = styles
tick(block); tick(block)
eq(styles, made, "each style is made once")

-- a dialog that can be answered is drawn plain: nothing in it can be hidden
local HIDDEN = "\27[31moutput\n" .. prompt("ls\27[30;40m; rm x\27[0m")
for _, width in ipairs { 80, 30 } do -- 30: its top line is wrapped
  local list = one((HIDDEN:gsub("\27%[[%d;]*m", "")))
  list[1].vt = HIDDEN
  block = open(list, width, 40)
  screen, pieces = tick(block)
  at = find(screen, "───────") + 1 -- the rule of the block, then the output
  eq(pieces[at][1].text, "output", "the line above the dialog"); eq(pieces[at][1].style.fg, 1, "keeps its style")
  assert(find(screen, "ls; rm x"), "the hidden text is there")
  for y = at + 1, H - 1 do
    for _, piece in ipairs(pieces[y] or {}) do eq(type(piece), "string", "the dialog is plain, row " .. y) end
  end
  press(block, "1")
  sent("a:1", "it can be answered")
end
-- without a dialog that can be answered, everything is coloured
for what, change in pairs {
  ["no prompt"] = function(p) p.state = "working" end,
  ["no dialog start"] = function(p) p.text, p.vt = p.text:gsub("─", "-"), p.vt:gsub("─", "-") end,
} do
  local list = one((HIDDEN:gsub("\27%[[%d;]*m", "")))
  list[1].vt = HIDDEN
  change(list[1])
  block = open(list, 80, 40)
  screen, pieces = tick(block)
  eq(pieces[find(screen, "; rm x")][2].style.bg, 0, what .. ": coloured")
  press(block, "1")
  sent("", what .. ": no key is sent")
end

-- the styles kept are limited
block = open({ { id = "a", state = "working", text = "x" } })
local function colours(from, to)
  local vt = {}
  for i = from, to do vt[#vt + 1] = ("\27[38;2;1;%d;%dmx"):format(math.floor(i / 256), i % 256) end
  panes[1].text, panes[1].vt = ("x"):rep(#vt), table.concat(vt)
  tick(block)
  local count = 0
  for _ in pairs(block.styles) do count = count + 1 end
  return count
end
eq(colours(1, 1500), 1500, "all kept"); eq(colours(1501, 2001), 2001, "up to the limit")
made = styles
eq(colours(2001, 2001), 2001, "a known style empties nothing"); eq(styles, made, "nor is it made again")
eq(colours(2002, 2003), 2, "emptied by the next one"); eq(colours(1, 5000), 1000, "and again, twice")

-- another size: wrapped again without Rex
block = coloured(REAL_VT); tick(block)
calls_before = calls
W = 40; draw(block, W, H); pump()
screen, pieces = draw(block, W, H)
assert(styled(pieces) > 0, "coloured after a resize"); eq(calls, calls_before, "no Rex call")
local narrow = coloured(false, 40, 40)
same_screen(screen, (tick(narrow)), "after a resize")

-- the plain preview is drawn before the coloured read, with the last colours
-- while its text is the same
block = coloured(REAL_VT)
local during
local function on_vt(what)
  during = nil
  on_call = function(_, args)
    if args.args and args.args.format == "vt" then
      on_call = nil
      local redraws = block.redraws
      screen, pieces = draw(block, W, H)
      during = { styled = styled(pieces), screen = screen, redraws = redraws }
      if what then what() end
    end
  end
end
on_vt(); tick(block)
assert(during.styled > 0, "no blink while the text is the same")
panes[1].vt = false
_, pieces = tick(block)
assert(styled(pieces) > 0, "nor when a read fails")
panes[1].text, panes[1].vt = REAL:gsub("6%*7", "6*8"), REAL_VT:gsub("6%*7", "6*8")
redraws_before = block.redraws
on_vt(); tick(block)
eq(during.styled, 0, "a new text is first drawn plain"); assert(find(during.screen, "6*8"), "the new text")
assert(during.redraws > redraws_before, "it was drawn before the read")
_, pieces = draw(block, W, H)
assert(styled(pieces) > 0, "then coloured")

-- a slow or failing coloured read holds nothing back
on_vt(function()
  panes[1].text, panes[1].vt = prompt "pwd", nil
  screen = tick(block)
  assert(find(screen, "pwd"), "a refresh during the read")
  clock = clock + 1; press(block, "1")
  sent("a:1", "an answer during the read")
end)
panes[1].text = prompt "ls"
tick(block); assert(during, "the read was made")
-- the text that came during a read gets its colours right after it
block = coloured(REAL_VT)
on_vt(function()
  panes[1].text, panes[1].vt = "new", "\27[31mnew"
  tick(block)
end)
tick(block); _, pieces = draw(block, W, H)
eq(styled(pieces), 1, "coloured without waiting for the next refresh")
block = coloured(REAL_VT)
panes[1].text = prompt "ls"
on_vt(function() error "boom" end)
tick(block); eq(block.note, nil, "an error in the read is not shown")
clock = clock + 1; press(block, "1"); sent("a:1", "nor does it stop an answer")

-- colours that arrive late are not put on another pane, or on a closed block
block = open({ { id = "a", state = "working", text = "same", vt = "\27[31msame" }, { id = "b", state = "working", text = "same", vt = false } })
on_vt(function() block:key { key = "j", text = "j" } end)
tick(block)
eq(block.sel, 2, "the other pane"); eq(styled((select(2, draw(block, W, H)))), 0, "without the first one's colours")
block = coloured(REAL_VT); block.facts_read = true -- no git facts in this tick
on_vt(function() block:key { key = "esc" }; redraws_before = block.redraws end)
tick(block); eq(block.redraws, redraws_before, "nothing after close")

-- the area: the same as the plain read, and the fallback changes only that read
block = coloured(REAL_VT); formats = {}
tick(block)
eq(#formats, 2, "two reads"); eq(formats[1].format, nil, "plain first"); eq(formats[2].format, "vt", "then coloured")
eq(formats[2].area, formats[1].area, "same area"); eq(formats[2].trim, true, "same trim")
on_call = function(_, args) area_works = not (args.args and args.args.format == "vt") end
formats = {}; panes[1].text = panes[1].text .. "\n"; tick(block)
eq(#formats, 3, "read again without the area"); eq(formats[3].format, "vt", "coloured"); eq(formats[3].area, nil, "whole text")
formats = {}; tick(block); assert(formats[1].area, "the plain read keeps its area")
area_works, on_call, formats = false, nil, {}
tick(block); tick(block)
eq(formats[#formats].format, "vt", "coloured with the fallback"); eq(formats[#formats].area, nil, "without the area")

print("ok")
