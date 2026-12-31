-- Lists the running coding agents, jumps to one, answers its prompt.
-- Gathers from Rex, draws, handles keys; every decision is in agents_core.
-- Rex callbacks may overlap while a call waits, so state is read after calls.
local core = require("agents_core")

local TERMINAL = "com.superlogical.terminal."
local FOOTER = "enter: go   1-4: answer   y: accept   j/k: move   g: refresh   esc: close"
local NO_REMOTE = "Can't switch: turn on Remote Control in Rex (Settings > General)."

local SETTLE = 0.5 -- seconds a new prompt is shown before it can be answered
local LIVE_SCREEN = { trim = true, area = { from = { tag = "active", x = 0, y = 0 } } }
local WHOLE_TEXT = { trim = true } -- with the scrollback
local LIVE_COLOURS = { format = "vt", trim = true, area = LIVE_SCREEN.area }
local WHOLE_COLOURS = { format = "vt", trim = true }
local MAX_STYLES = 2000 -- kept; a screen can have a colour per character
local ANSWERABLE = { permission = true, question = true } -- kinds of status

local T = rex.block_type{ name = "dotfiles.agents.board", title = "Agents" }
T.options = { float = "boolean?" }

local selected_style = rex.tui.style{ reverse = true }

local function terminal(row, method, args)
  return rex.call(TERMINAL .. method, { session_id = row.session_id, block_id = row.block_id, args = args or {} })
end

local function status_of(row)
  local result = terminal(row, "program_status")
  return result and result.records and result.records[1]
end

local function cwd_of(row)
  local result = terminal(row, "process")
  return result and result.foreground and result.foreground.cwd
end

-- `area` is not confirmed on this Rex: once only the call without it works, the
-- block stays with that one.
local function text_of(self, row)
  local result = terminal(row, "format", self.format_args)
  if not result and self.format_args == LIVE_SCREEN then
    result = terminal(row, "format", WHOLE_TEXT)
    if result then
      self.format_args = WHOLE_TEXT
    end
  end
  return result and result.content
end

local function agents(own_id)
  local rows = {}
  local list = rex.call("session.list", {})
  for _, session in ipairs(list and list.sessions or {}) do
    local view = rex.call("session.view", { session_id = session.session_id })
    for _, window in ipairs(view and view.windows or {}) do
      for _, layer in ipairs(window.layers or {}) do
        for _, block in ipairs(layer.blocks or {}) do
          local row = {
            session_id = session.session_id,
            block_id = block.block_id,
            window_id = window.window_id,
            where = (session.label or "?") .. "/" .. (window.label or "?"),
          }
          -- Blocks that are not terminals fail this call: skipped.
          local status = block.block_id ~= own_id and status_of(row)
          if status then
            row.state, row.kind, row.msg = status.state, status.kind, status.msg
            rows[#rows + 1] = row
          end
        end
      end
    end
  end
  return rows
end

-- Without optional locks: `git status` would otherwise take index.lock and make
-- the agent's own git commands fail.
local function git(cwd, ...)
  local result = rex.exec({ "git", "--no-optional-locks", "-C", cwd, ... }, { timeout = 5 })
  return result and result.ok and result.stdout or nil
end

-- Everything known about a pane's directory. jj replaces this function.
local function facts(cwd)
  local branch = cwd and git(cwd, "branch", "--show-current")
  if not branch then
    return core.git_facts(nil, nil, nil)
  end
  return core.git_facts(
    branch,
    git(cwd, "status", "--porcelain", "--untracked-files=all"),
    git(cwd, "rev-list", "--count", "main..HEAD")
  )
end

local function style_of(self, fields)
  local key = core.style_key(fields)
  if not self.styles[key] then
    if self.style_count > MAX_STYLES then
      self.styles, self.style_count = {}, 0
    end
    self.styles[key], self.style_count = rex.tui.style(fields), self.style_count + 1
  end
  return self.styles[key]
end

-- The detail lines as styled pieces, or nil when self.coloured is not the text
-- of these lines. A dialog that can be answered stays plain: a colour could hide
-- a part of what is being approved.
local function coloured_pieces(self)
  local lines = self.coloured and core.wrap_spans(self.coloured, self.detail_width)
  if not lines or #lines ~= #self.detail then
    return nil
  end
  for i, line in ipairs(lines) do
    local texts, pieces = {}, { "" } -- an empty line still prints something
    for j, span in ipairs(line) do
      texts[j], pieces[j] = span.text, span.text
      if span.style and not (self.dialog and i >= self.dialog) then
        pieces[j] = style_of(self, span.style)(span.text)
      end
    end
    if table.concat(texts) ~= self.detail[i] then
      return nil
    end
    lines[i] = pieces
  end
  return lines
end

-- Colours are for display only: whatever goes wrong, the plain lines are drawn.
local function colour(self)
  local ok, pieces = pcall(coloured_pieces, self)
  self.pieces = ok and pieces or nil
end

-- Prepares the lines `draw` prints under the rule: the prompt, or the pane's
-- screen. An answer needs all of them from `dialog` on to be on show; nil
-- means the top of the dialog was not read, so nothing can be answered. The text
-- is kept to lay it out again for another width.
local function set_detail(self, text)
  self.text = text
  local prompt, width = self.prompt, math.max(1, self.width - 2)
  self.dialog, self.detail_width, self.pieces = nil, width, nil
  self.detail = core.wrap(prompt and prompt.raw or text:gsub("%s+$", ""), width)
  if prompt then
    local lines = core.wrap(prompt.raw, math.huge)
    local start = core.dialog_start(lines, prompt.first)
    if start then
      local above = start > 1 and core.wrap(table.concat(lines, "\n", 1, start - 1), width) or {}
      self.dialog = #above + 1
    end
  end
  colour(self) -- the last colours stay on while the text is the same
end

-- Called by draw, which must not wrap: the detail is laid out again right after.
local function lay_out_soon(self)
  if self.laying_out or not self.text or self.detail_width == math.max(1, self.width - 2) then
    return
  end
  self.laying_out = true
  -- If this Rex refuses the call, the next refresh lays the detail out.
  pcall(rex.after, 0, function()
    self.laying_out = false
    if self.text and not self.gone then -- the text of the pane selected by now
      set_detail(self, self.text)
      self:redraw()
    end
  end)
end

local function close(self)
  self.gone = true
  self:close()
end

local function selected_id(self)
  local row = self.rows[self.sel]
  return row and row.block_id
end

local function read_statuses(self)
  local rows = agents(self.id)
  local known, sent = {}, {}
  for _, row in ipairs(self.rows) do
    known[row.block_id] = row.facts
  end
  for _, row in ipairs(rows) do
    row.facts = known[row.block_id]
    sent[row.block_id] = self.sent[row.block_id]
  end
  self.sent = sent -- panes that are gone are forgotten
  core.sort(rows)
  local before = selected_id(self)
  self.sel = core.reselect(rows, before)
  self.rows = rows

  local row = rows[self.sel]
  if not row or row.block_id ~= before then
    self.coloured = nil
    self.prompt, self.unknown, self.text, self.detail = nil, false, nil, {} -- never another pane's prompt
    self.moved = self.moved or before ~= nil -- the owner did not choose this row
  end
  if row then
    local text = text_of(self, row)
    if selected_id(self) == row.block_id then
      local waiting = row.state == "blocked" and ANSWERABLE[row.kind]
      local prompt = core.parse_prompt(text, row.kind)
      self.unknown = waiting and not prompt -- waiting for an answer to something else
      if prompt and prompt.raw == self.sent[row.block_id] then
        prompt = nil -- answered, the agent has not redrawn yet
      elseif text then
        self.sent[row.block_id] = nil
      end
      prompt = waiting and prompt or nil
      if prompt and not (self.prompt and self.prompt.raw == prompt.raw) then
        self.prompt_at = rex.time.now()
      end
      self.prompt = prompt
      set_detail(self, text or "")
    end
  end
  self:redraw()
end

-- A failed refresh must not end the next ones: the error is shown instead.
local function guarded(self, body)
  local ok, err = pcall(body, self)
  if not ok then
    self.note = "Refresh failed: " .. tostring(err):gsub("%s+", " ")
    self:redraw()
  end
end

-- One at a time. Calls made during a refresh are answered by one more round.
local function refresh_plain(self)
  self.refresh_again = true
  if self.refreshing then
    return
  end
  self.refreshing = true
  while self.refresh_again do
    self.refresh_again = false
    guarded(self, read_statuses)
  end
  self.refreshing = false
end

-- Never changes self.format_args, which the plain reads use.
local function vt_of(self, row)
  local live = self.format_args == LIVE_SCREEN
  local result = terminal(row, "format", live and LIVE_COLOURS or WHOLE_COLOURS)
  if not result and live then
    result = terminal(row, "format", WHOLE_COLOURS)
  end
  return result and result.content
end

-- After the plain refresh, and not a part of it: a slow read must not hold back
-- the next one. Goes on when such a refresh brought another text meanwhile.
local function read_colours(self)
  if self.colouring then
    return
  end
  self.colouring = true
  local row, text
  repeat
    row, text = self.rows[self.sel], self.text
    if not row or not text or self.gone then
      break
    end
    local ok, lines = pcall(function() return core.coloured(text, vt_of(self, row)) end)
    if ok and lines and self.text == text and selected_id(self) == row.block_id and not self.gone then
      self.coloured = lines
      colour(self)
      self:redraw()
    end
  until self.text == text
  self.colouring = false
end

local function refresh_statuses(self)
  refresh_plain(self)
  read_colours(self)
end

local function read_facts(self)
  for _, row in ipairs(self.rows) do
    local found = facts(cwd_of(row))
    -- A status refresh may have replaced the rows in the meantime.
    for _, current in ipairs(self.rows) do
      if current.block_id == row.block_id then
        current.facts = found
      end
    end
    self:redraw()
  end
end

local function refresh_facts(self)
  if self.reading_facts then
    return
  end
  self.reading_facts = true
  guarded(self, read_facts)
  self.reading_facts = false
end

local function move(self, step)
  self.moved = false
  if #self.rows > 0 then
    local sel = math.max(1, math.min(#self.rows, self.sel + step))
    if sel ~= self.sel then
      self.coloured = nil
      self.sel, self.prompt, self.unknown, self.text, self.detail = sel, nil, false, nil, {}
      self:redraw()
    end
  end
  refresh_statuses(self)
end

local function app_client()
  local result = rex.call("client.list", {})
  for _, client in ipairs(result and result.clients or {}) do
    if client.info and client.info.kind == "app" then
      return client.client_id
    end
  end
end

local function jump(self)
  local row = self.rows[self.sel]
  if not row then
    return
  end
  local app = app_client()
  local done = app and rex.call("client.perform", {
    client_id = app,
    action = "session.select",
    args = { session_id = row.session_id, window_id = row.window_id },
  })
  if not done then
    self.note = NO_REMOTE
    self:redraw()
    return
  end
  rex.call("session.focus_block", { session_id = row.session_id, block_id = row.block_id })
  close(self)
end

local function refuse(self, why)
  self.note = "Not sent: " .. why
  self:redraw()
end

-- `n` is the choice, or nil to send Enter.
local function answer(self, n)
  local row, shown = self.rows[self.sel], self.prompt
  if self.unknown then
    return refuse(self, core.IN_PANE)
  end
  if not row or not shown or self.answering then
    return
  end
  -- The key may have been meant for the prompt this one just replaced.
  if rex.time.now() - self.prompt_at < SETTLE then
    self.prompt_at = rex.time.now() -- a held key never gets through
    return refuse(self, "prompt just appeared")
  end
  if self.moved then
    return refuse(self, "selection moved, press j or k first")
  end
  if self.on_show ~= shown.raw then
    return refuse(self, "prompt does not fit, enter to read it there")
  end
  self.answering = true -- a second key press must not send twice
  local status = status_of(row)
  local text = text_of(self, row)
  local now = core.parse_prompt(text)
  local ok, why = core.may_send(shown, text, status and status.state, n, status and status.kind)
  if now and now.raw == self.sent[row.block_id] then
    self.note = "Not sent: already answered"
  elseif ok and not (ANSWERABLE[status.kind] and status.kind == shown.kind) then
    self.note = "Not sent: prompt changed"
  elseif ok then
    local part = n and { text = tostring(n) } or { key = "enter" }
    local sent, err = terminal(row, "input", { parts = { part } })
    if sent then
      self.sent[row.block_id] = shown.raw
      self.prompt = nil
      self.note = "Sent to " .. row.where
    else
      self.note = "Not sent: " .. tostring(err)
    end
  else
    self.note = "Not sent: " .. why
  end
  self.answering = false
  refresh_statuses(self)
end

function T:create()
  self.rows, self.sel, self.note = {}, 0, nil
  self.prompt, self.detail = nil, {}
  self.styles, self.style_count = {}, 0 -- by core.style_key
  self.sent = {} -- by block_id, the screen that was last answered
  self.width, self.height = 80, 24 -- until the first draw
  self.format_args = LIVE_SCREEN
  refresh_plain(self)
  self:every(1, function()
    refresh_statuses(self)
    if not self.facts_read then
      self.facts_read = true -- first tick only, then every 5 seconds
      refresh_facts(self)
    end
  end)
  self:every(5, function() refresh_facts(self) end)
  read_colours(self) -- last: a slow read must not hold back the timers
end

T.on["terminal.program_status_changed"] = function(self)
  refresh_statuses(self)
end

-- Uses only `self`: a slow draw is stopped by Rex.
function T:draw(frame)
  local width, height = frame.width, frame.height
  self.width, self.height = width, height
  lay_out_soon(self)
  frame:print(2, 1, "Agents")
  local waiting = 0
  for _, row in ipairs(self.rows) do
    waiting = waiting + (core.group(row.state) == 1 and 1 or 0)
  end
  if waiting > 0 then
    local text = waiting .. " waiting for you"
    frame:print(math.max(10, width - #text), 1, text)
  end

  -- The list scrolls when it would take more than a third of the float.
  local most = math.min(height - 14, math.floor(height / 3))
  local visible = math.min(#self.rows, math.max(1, most))
  local skipped = math.max(0, math.min(#self.rows - visible, self.sel - math.ceil(visible / 2)))
  for i = 1, visible do
    local text = core.row_text(self.rows[skipped + i], width - 2)
    frame:print(2, 2 + i, skipped + i == self.sel and selected_style(text) or text)
  end
  if #self.rows == 0 then
    frame:print(2, 3, "No agents running.")
  end

  local rule = 4 + math.max(1, visible)
  if rule < height then
    frame:print(2, rule, ("─"):rep(width - 2))
  end
  -- The last lines that fit; when a prompt is cut, the marker takes one line.
  local room, cut, y = math.max(0, height - rule - 2), 0, rule
  if not self.prompt then
    cut = math.max(0, #self.detail - room)
  elseif #self.detail > room then
    cut = #self.detail - room + 1
    if room > 0 then
      y = rule + 1
      frame:print(2, y, "↑ " .. cut .. " lines not shown: enter to read it there")
    end
  end
  for i = cut + 1, #self.detail do
    if self.pieces then
      frame:print(2, y + i - cut, unpack(self.pieces[i]))
    else
      frame:print(2, y + i - cut, self.detail[i])
    end
  end
  -- The prompt that can be answered: all of its dialog was just printed.
  local whole = self.prompt and self.dialog and self.dialog > cut and self.detail_width == width - 2
  self.on_show = whole and self.prompt.raw or nil
  frame:print(2, height, self.note or FOOTER)
end

T.key = function(self, event)
  self.note = nil
  self:redraw()
  local key = event.key
  -- A chord carries no text, or another one.
  local plain = event.text == key
  local choice = plain and core.choice_for_key(key)
  if key == "j" or key == "down" then
    move(self, 1)
  elseif key == "k" or key == "up" then
    move(self, -1)
  elseif key == "g" then
    self.moved = false
    refresh_statuses(self)
    refresh_facts(self)
  elseif key == "esc" or key == "escape" then
    close(self)
  elseif key == "enter" then
    jump(self)
  elseif choice or (plain and key == "y") then
    answer(self, choice)
  end
  return true
end

return T
