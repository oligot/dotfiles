-- Pure logic of the agents block. Nothing here depends on Rex.
local M = {}

M.IN_PANE = "answer this one in the pane, press enter"

local GROUPS = { blocked = 1, error = 1, working = 2 }
local CHOICES = { ["&"] = 1, ["é"] = 2, ['"'] = 3, ["'"] = 4, ["1"] = 1, ["2"] = 2, ["3"] = 3, ["4"] = 4 }
local UTF8_CHAR = "[^\128-\191][\128-\191]*"
-- The solid line at the top of a dialog: only these characters (each is replaced
-- by nothing in is_rule), at least MIN_RULE of them, from the first column. All
-- that is inside the dialog is indented or dashed, a command made of ─ too.
local RULE_CHARS = { ["─"] = "", ["━"] = "" }
local MIN_RULE = 20

-- 1: waiting for you, 2: working, 3: anything else.
function M.group(state)
  return GROUPS[state] or 3
end

-- Sorts in place by group. table.sort is not stable, so ties use the old index.
function M.sort(rows)
  local index = {}
  for i, row in ipairs(rows) do
    index[row] = i
  end
  table.sort(rows, function(a, b)
    local ga, gb = M.group(a.state), M.group(b.state)
    if ga ~= gb then
      return ga < gb
    end
    return index[a] < index[b]
  end)
end

function M.reselect(rows, block_id)
  if #rows == 0 then
    return 0
  end
  for i, row in ipairs(rows) do
    if row.block_id == block_id then
      return i
    end
  end
  return 1
end

function M.choice_for_key(key)
  return CHOICES[key]
end

-- Takes the raw output of the git commands. A nil branch_out means git failed.
function M.git_facts(branch_out, status_out, ahead_out)
  if branch_out == nil then
    return nil
  end
  local dirty = 0
  for line in (status_out or ""):gmatch "[^\n]+" do
    -- The path starts at column 4; git quotes it when it has special characters.
    if not line:find('^"?docs/superpowers/', 4) then
      dirty = dirty + 1
    end
  end
  return {
    branch = branch_out:match "^%s*(.-)%s*$",
    ahead = tonumber(ahead_out or "") or 0,
    dirty = dirty,
  }
end

local function pad(text, width)
  local _, length = text:gsub(UTF8_CHAR, "")
  return text .. (" "):rep(width - length)
end

local function cut(text, width)
  local chars = {}
  for char in text:gmatch(UTF8_CHAR) do
    if #chars >= width then
      break
    end
    chars[#chars + 1] = char
  end
  return table.concat(chars)
end

-- Exactly `width` characters: padded, or cut with a trailing ellipsis.
local function column(text, width)
  if cut(text, width) ~= text then
    text = cut(text, width - 1) .. "…"
  end
  return pad(text, width)
end

function M.row_text(row, width)
  local facts = row.facts or { branch = "", ahead = 0, dirty = 0 }
  local text = table.concat({
    M.group(row.state) == 1 and "▲" or "●",
    column(row.where, 16),
    column(facts.branch, 15),
    pad(facts.ahead > 0 and "+" .. facts.ahead or "", 4),
    pad(facts.dirty > 0 and "●" .. facts.dirty or "", 4),
    pad(row.state or "", 8),
    ((row.msg or ""):gsub("%s+", " ")),
  }, " ")
  return (cut(text, width):gsub("%s+$", ""))
end

-- First and last code points of the characters that take one cell; all others
-- count as two. The narrow ones are listed because a list always misses some:
-- counting too many cells only wraps early, too few hides the end of a line.
local NARROW = { { 0, 0x10FF }, { 0x2000, 0x22FF }, { 0x2500, 0x25FC } }

local function cells(char)
  if #char < 3 then
    return 1
  end
  local code = char:byte() % (#char == 3 and 16 or 8)
  for i = 2, #char do
    code = code * 64 + char:byte(i) % 64
  end
  for _, range in ipairs(NARROW) do
    if code >= range[1] and code <= range[2] then
      return 1
    end
  end
  return 2
end

-- Splits on newlines, then cuts each line into pieces of at most `width` cells.
function M.wrap(text, width)
  local lines = {}
  for line in (text .. "\n"):gmatch "([^\n]*)\n" do
    local chars, used = {}, 0
    -- A character has at least as many bytes as cells.
    for char in (#line > width and line or ""):gmatch(UTF8_CHAR) do
      local size = cells(char)
      if used + size > width and used > 0 then
        lines[#lines + 1] = table.concat(chars)
        chars, used = {}, 0
      end
      chars[#chars + 1] = char
      used = used + size
    end
    lines[#lines + 1] = #line > width and table.concat(chars) or line
  end
  return lines
end

local function is_rule(line)
  local rest, count = line:match("^(.-)%s*$"):gsub(UTF8_CHAR, RULE_CHARS)
  return rest == "" and count >= MIN_RULE
end

-- The nearest rule above the first choice. `lines` are not wrapped: that would
-- put inner lines in the first column. nil when there is none: the top of
-- the dialog is not in the text.
function M.dialog_start(lines, first_choice)
  for i = first_choice - 1, 1, -1 do
    if is_rule(lines[i]) then
      return i
    end
  end
  return nil
end

local MAX_BELOW = 2 -- lines allowed under the last choice, for the hint

-- Returns the number, the label, whether the cursor is on the line, and how many
-- characters are before the label.
local function parse_choice(line)
  local marked = line:match "^%s*❯(.*)$"
  local number, label = (marked or line):match "^%s*(%d+)%. (%S.-)%s*$"
  if number then
    local _, indent = line:match("^(.-%d+%. )"):gsub(UTF8_CHAR, "")
    return tonumber(number), label, marked ~= nil, indent
  end
end

-- "choice": one key answers the dialog. "pane": it has checkboxes or several
-- questions, text was typed in it, or it is a question in an unknown shape.
local function mode_of(lines, first, choices, kind)
  for _, label in ipairs(choices) do
    if label:find "^%[" then
      return "pane"
    end
  end
  local top = M.dialog_start(lines, first)
  local header = top and lines[top + 1] or ""
  if header:find "^%s*Ask · " then
    -- The last choice is a text field: another label is what was typed there.
    return choices[#choices]:find "^Type something" and "choice" or "pane"
  end
  return (kind == "question" or header:find "^%s*Ask") and "pane" or "choice"
end

-- Recognises Claude Code's numbered prompt, a permission or a question, at the
-- end of a pane's text. Returns nil for anything else, and whenever there is a
-- doubt. `first` is the line of the first choice in `raw`, `cursor` the choice
-- the cursor is on, `typed` the choices that need text (by number). `kind` is
-- the one in the agent's status.
function M.parse_prompt(text, kind)
  local lines = {}
  for line in ((text or "") .. "\n"):gmatch "([^\n]*)\n" do
    lines[#lines + 1] = line
  end
  while #lines > 0 and not lines[#lines]:find "%S" do
    lines[#lines] = nil
  end

  -- The last run of choice lines, with the lines their labels continue on.
  local choices, cursors, cursor, in_order, first, last, indent = {}, 0, nil, false, 0, 0, 0
  for i, line in ipairs(lines) do
    local number, label, marked, label_indent = parse_choice(line)
    if number then
      if last == 0 or last ~= i - 1 then
        choices, cursors, in_order, first = {}, 0, true, i
      end
      in_order = in_order and number == #choices + 1
      choices[#choices + 1] = label
      if marked then
        cursors, cursor = cursors + 1, number
      end
      last, indent = i, label_indent
    elseif last > 0 and last == i - 1 and line:find "%S" and #line:match "^%s*" >= indent then
      choices[#choices] = choices[#choices] .. " " .. line:match "^%s*(.-)%s*$"
      last = i
    end
  end
  if not in_order or #choices < 2 or cursors ~= 1 or #lines - last > MAX_BELOW then
    return nil
  end

  local typed = {}
  for number, label in ipairs(choices) do
    typed[number] = label:find "^Type something" and true or nil
  end

  for i = first - 1, 1, -1 do
    local title = lines[i]:match "^%s*(%S.-)%s*$"
    if title then
      return {
        raw = table.concat(lines, "\n"),
        title = title,
        choices = choices,
        first = first,
        cursor = cursor,
        typed = typed,
        kind = kind,
        mode = mode_of(lines, first, choices, kind),
      }
    end
  end
  return nil -- choices without a question
end

-- The only way to allow input into an agent's pane. `shown` is the prompt on
-- screen, the text, state and kind are the pane's, just re-read. `n` is the
-- choice, or nil for Enter.
function M.may_send(shown, text_now, state_now, n, kind_now)
  if not shown then
    return false, "no prompt shown"
  end
  if state_now ~= "blocked" then
    return false, "agent is not waiting"
  end
  local now = M.parse_prompt(text_now, kind_now)
  if not now or now.raw ~= shown.raw then
    return false, "prompt changed"
  end
  if now.mode ~= "choice" then
    return false, M.IN_PANE
  end
  -- With the cursor on such a choice, any key could be typed into it.
  if now.typed[now.cursor] or now.typed[n] then
    return false, "that choice needs typing, press enter"
  end
  if n ~= nil and not now.choices[n] then
    return false, "no such choice"
  end
  return true
end

-- The fields of a style, with the names `rex.tui.style` knows.
local STYLE_FIELDS = { "fg", "bg", "bold", "italic", "underline", "dim", "reverse", "strikethrough" }
local SGR_ON = { [1] = "bold", [2] = "dim", [3] = "italic", [4] = "underline", [7] = "reverse", [9] = "strikethrough" }
local SGR_OFF = { [0] = STYLE_FIELDS, [22] = { "bold", "dim" }, [23] = { "italic" }, [24] = { "underline" },
  [27] = { "reverse" }, [29] = { "strikethrough" }, [39] = { "fg" }, [49] = { "bg" } }
local SGR_COLOUR = { [38] = "fg", [48] = "bg", [58] = "underline colour" } -- the last one is skipped

-- Equal for equal styles only.
function M.style_key(style)
  local key = {}
  for i, field in ipairs(STYLE_FIELDS) do
    key[i] = tostring(style and style[field] or "")
  end
  return table.concat(key, ";")
end

-- Changes `style` as the parameters of one `ESC [ … m` say.
local function apply_sgr(style, params)
  local codes, i = {}, 1
  for code in (params .. ";"):gmatch "([^;]*);" do
    codes[#codes + 1] = code == "" and 0 or tonumber(code) or -1
  end
  while i <= #codes do
    local code = codes[i]
    if SGR_ON[code] then
      style[SGR_ON[code]] = true
    elseif SGR_OFF[code] then
      for _, field in ipairs(SGR_OFF[code]) do
        style[field] = nil
      end
    elseif SGR_COLOUR[code] then
      local size, colour = codes[i + 1] == 2 and 3 or codes[i + 1] == 5 and 1 or 0, nil
      local r, g, b = unpack(codes, i + 2, i + 1 + size)
      if r and math.max(r, g or 0, b or 0) <= 255 and math.min(r, g or 0, b or 0) >= 0 then
        colour = size == 1 and r or b and ("#%02x%02x%02x"):format(r, g, b)
      end
      if colour and code ~= 58 then
        style[SGR_COLOUR[code]] = colour
      end
      i = i + (size > 0 and size + 1 or 0)
    elseif code >= 30 and code <= 37 or code >= 90 and code <= 97 then
      style.fg = code % 10 + (code >= 90 and 8 or 0)
    elseif code >= 40 and code <= 47 or code >= 100 and code <= 107 then
      style.bg = code % 10 + (code >= 100 and 8 or 0)
    end
    i = i + 1
  end
end

-- Reads the escape sequence at `at`: where it ends, and for a CSI its
-- parameters and its final byte. An unfinished one never takes the line break.
local function escape(vt, at)
  local params, final, after = vt:match("^\27%[([ -?]*)([@-~])()", at)
  if final then
    return after, params, final
  end
  after = vt:match("^\27%[[ -?]*()", at)
  if after then
    return after
  end
  after = vt:match("^\27[]PX^_][^\7\27\n]*()", at) -- OSC and the like
  if after then
    return vt:match("^\7()", after) or vt:match("^\27\\()", after) or after
  end
  return vt:match("^\27[ -/]*[0-~]()", at) or at + 1
end

-- Without the trailing spaces. "^(.-) *$" is quadratic on a long run of them.
local function trim(text)
  return text:match "^.*[^ ]" or ""
end

-- Trims a line whatever the style of its end: the plain format does.
local function trim_spans(line)
  while #line > 0 do
    local span = line[#line]
    span.text = trim(span.text)
    if span.text ~= "" then
      break
    end
    line[#line] = nil
  end
  return line
end

-- Turns a screen in Rex's `vt` format into lines of spans { text, style }.
-- `style` has only the fields that are set, and is nil when there are none. Rex
-- ends the lines with CR LF: the CR is dropped, like all control characters.
function M.parse_vt(vt)
  local lines, line, style, at, last_key = {}, {}, {}, 1, nil
  local function add(text)
    local key = M.style_key(style)
    if key == last_key then
      line[#line].text = line[#line].text .. text
    elseif text ~= "" then
      local copy = {}
      for field, value in pairs(style) do
        copy[field] = value
      end
      line[#line + 1] = { text = text, style = next(copy) and copy or nil }
      last_key = key
    end
  end
  while at <= #vt do
    local text = vt:match("^%C+", at)
    if text then
      add(text)
      at = at + #text
    elseif vt:sub(at, at) == "\n" then
      lines[#lines + 1] = trim_spans(line)
      line, last_key, at = {}, nil, at + 1
    elseif vt:sub(at, at) ~= "\27" then
      at = at + 1
    else
      local after, params, final = escape(vt, at)
      if final == "m" and not params:find "[^%d:;]" then
        apply_sgr(style, params)
      elseif final == "C" and not params:find "%D" then
        add((" "):rep(math.max(1, math.min(1000, tonumber(params) or 1))))
      end
      at = after
    end
  end
  lines[#lines + 1] = trim_spans(line)
  return lines
end

local function line_text(line)
  local texts = {}
  for i, span in ipairs(line) do
    texts[i] = span.text
  end
  return trim(table.concat(texts))
end

function M.plain(lines)
  local texts = {}
  for i, line in ipairs(lines) do
    texts[i] = line_text(line)
  end
  return table.concat(texts, "\n")
end

-- M.wrap decides on the plain text, the spans are cut to its pieces.
function M.wrap_spans(lines, width)
  local wrapped = {}
  for _, line in ipairs(lines) do
    local index, from = 1, 1 -- the span being cut, and its first byte not used yet
    for _, piece in ipairs(M.wrap(line_text(line), width)) do
      local out, left = {}, #piece
      while left > 0 do
        local span = line[index]
        local text = span.text:sub(from, from + left - 1)
        out[#out + 1] = { text = text, style = span.style }
        left, from = left - #text, from + #text
        if from > #span.text then
          index, from = index + 1, 1
        end
      end
      wrapped[#wrapped + 1] = out
    end
  end
  return wrapped
end

-- The lines of `vt`, without the last blank ones. nil when it was not read, or
-- when it is not the screen `text` was read from.
function M.coloured(text, vt)
  local lines = vt and M.parse_vt(vt)
  if not lines or M.plain(lines) ~= text:gsub("[^\n]+", trim) then
    return nil
  end
  while #lines > 1 and line_text(lines[#lines]) == "" do
    lines[#lines] = nil
  end
  return lines
end

return M
