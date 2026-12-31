-- Run with: luajit dot_config/rex/agents_core_test.lua
package.path = (arg[0]:match("^(.*/)") or "./") .. "?.lua;" .. package.path

local core = require("agents_core")
local function eq(a, b, what) assert(a == b, ("%s: got %s, want %s"):format(what, tostring(a), tostring(b))) end

-- groups
eq(core.group("blocked"), 1, "blocked"); eq(core.group("error"), 1, "error")
eq(core.group("working"), 2, "working")
eq(core.group("done"), 3, "done"); eq(core.group("idle"), 3, "idle"); eq(core.group(nil), 3, "nil")

-- sort is by group and stable
local rows = {
  { block_id = "a", state = "idle" }, { block_id = "b", state = "working" },
  { block_id = "c", state = "blocked" }, { block_id = "d", state = "working" },
  { block_id = "e", state = "error" },
}
core.sort(rows)
local order = {}
for i, r in ipairs(rows) do order[i] = r.block_id end
eq(table.concat(order), "cebda", "sort")

-- selection follows the agent, not the row number
eq(core.reselect(rows, "d"), 4, "reselect d")
eq(core.reselect(rows, "gone"), 1, "reselect gone")
eq(core.reselect(rows, nil), 1, "reselect nil")
eq(core.reselect({}, "a"), 0, "reselect empty")

-- answer keys on AZERTY, and real digits
eq(core.choice_for_key("&"), 1, "&"); eq(core.choice_for_key("é"), 2, "é"); eq(core.choice_for_key('"'), 3, '"')
eq(core.choice_for_key("1"), 1, "1"); eq(core.choice_for_key("3"), 3, "3")
eq(core.choice_for_key("'"), 4, "'"); eq(core.choice_for_key("4"), 4, "4"); eq(core.choice_for_key("5"), nil, "5")
eq(core.choice_for_key("j"), nil, "j"); eq(core.choice_for_key("enter"), nil, "enter")

-- git facts
local f = core.git_facts("feat/rex\n", " M a.lua\n?? b.lua\n?? docs/superpowers/specs/x.md\n", "5\n")
eq(f.branch, "feat/rex", "branch"); eq(f.ahead, 5, "ahead"); eq(f.dirty, 2, "dirty leaves out docs/superpowers")
f = core.git_facts("main\n", "", "0\n")
eq(f.ahead, 0, "main ahead"); eq(f.dirty, 0, "clean")
f = core.git_facts("", "", "")           -- detached HEAD, no main
eq(f.branch, "", "detached branch"); eq(f.ahead, 0, "detached ahead")
eq(core.git_facts(nil, nil, nil), nil, "not a git repository")
f = core.git_facts("main\n", '?? "docs/superpowers/\\303\\251.md"\n M docs/superpowers.md\n', "0\n")
eq(f.dirty, 1, "quoted path under docs/superpowers")

-- row text
local row = { state = "blocked", where = "dotfiles/rex", msg = "May I run brew install?",
              facts = { branch = "feat/rex", ahead = 5, dirty = 3 } }
eq(core.row_text(row, 200), "▲ dotfiles/rex     feat/rex        +5   ●3   blocked  May I run brew install?", "row")
row = { state = "idle", where = "bb/main", msg = "", facts = { branch = "main", ahead = 0, dirty = 0 } }
eq(core.row_text(row, 200), "● bb/main          main                      idle", "row on main, clean")
row = { state = "working", where = "notes", msg = "x" }
eq(core.row_text(row, 200), "● notes                                      working  x", "row without git")
assert(#core.row_text({ state = "working", where = "w", msg = ("m"):rep(500) }, 60) <= 60 + 2, "row is cut to the width")
eq(core.row_text({ state = "idle", where = "é", msg = "" }, 200), "● é" .. (" "):rep(42) .. "idle", "padding counts characters")
eq(core.row_text({ state = "idle", where = "éééé", msg = "" }, 4), "● éé", "cutting counts characters")
row = { state = "idle", where = "dotfiles/rex-agents-block", msg = "",
        facts = { branch = "feat/rex-agents-block", ahead = 0, dirty = 0 } }
eq(core.row_text(row, 200), "● dotfiles/rex-ag… feat/rex-agent…           idle", "long names stay in their columns")
row = { state = "idle", where = ("é"):rep(16), msg = "", facts = { branch = ("b"):rep(15), ahead = 0, dirty = 0 } }
eq(core.row_text(row, 200), "● " .. ("é"):rep(16) .. " " .. ("b"):rep(15) .. "           idle", "names that just fit are not cut")
row = { state = "working", where = "notes", msg = "one\n\n  two\tthree" }
eq(core.row_text(row, 200), "● notes                                      working  one two three", "a row is one line")

local PROMPT = table.concat({
  "⏺ I'll install jj.",
  "",
  " Bash command",
  "",
  "   brew install jj",
  "   Install jj",
  "",
  " Do you want to proceed?",
  " ❯ 1. Yes",
  "   2. Yes, and don't ask again for brew install commands",
  "   3. No, and tell Claude what to do differently (esc)",
  "",
}, "\n")

local p = core.parse_prompt(PROMPT)
assert(p, "prompt is recognised")
eq(#p.choices, 3, "three choices")
eq(p.choices[1], "Yes", "choice 1"); eq(p.choices[3], "No, and tell Claude what to do differently (esc)", "choice 3")
eq(p.title, "Do you want to proceed?", "title")
assert(p.raw:find("brew install jj", 1, true), "raw holds what is being approved")

eq(core.parse_prompt("just some output\n$ ls\n"), nil, "no prompt")
eq(core.parse_prompt("1. only one numbered line\n"), nil, "one choice is not a prompt")
eq(core.parse_prompt("Steps:\n 1. a\n 2. b\nand then more text after the list\nmore\nmore\n"), nil,
   "a numbered list that is not at the end is not a prompt")
eq(core.parse_prompt(" 1. Yes\n 3. No\n"), nil, "numbers must run 1, 2, 3")
eq(core.parse_prompt(nil), nil, "nil text")

-- the send guard
eq(core.may_send(p, PROMPT, "blocked", 2), true, "same prompt, still blocked")
eq(core.may_send(p, PROMPT, "blocked", nil), true, "y on the same prompt")
eq((core.may_send(p, PROMPT, "working", 2)), false, "no longer blocked")
eq((core.may_send(p, PROMPT:gsub("brew install jj", "rm -rf /"), "blocked", 2)), false, "a different command")
eq((core.may_send(p, "nothing here\n", "blocked", 2)), false, "prompt gone")
eq((core.may_send(p, PROMPT, "blocked", 4)), false, "no such choice")
eq((core.may_send(nil, PROMPT, "blocked", 1)), false, "nothing was shown")
eq((core.may_send(p, PROMPT, "blocked", 0)), false, "choice zero")
eq((core.may_send(p, nil, "blocked", 1)), false, "pane could not be read")
eq((core.may_send(p, (PROMPT:gsub("❯ 1", "  1"):gsub("  2%.", "❯ 2.")), "blocked", nil)), false, "the cursor moved")

-- what may surround the choices
eq(#core.parse_prompt(PROMPT .. "\n Esc to cancel\n\n").choices, 3, "a blank and a hint line may follow")
eq(core.parse_prompt(PROMPT .. "\n one\n two\n"), nil, "three lines after the choices")
eq(core.parse_prompt("\n ❯ 1. Yes\n 2. No\n"), nil, "choices without a question")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n 3. No\n"), nil, "a gap in the numbers, with the cursor")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n"), nil, "one choice, with the cursor")

-- the cursor is on exactly one choice
assert(core.parse_prompt("Proceed?\n 1. Yes\n ❯ 2. No\n"), "cursor on choice 2")
eq(core.parse_prompt("Proceed?\n > 1. Yes\n   2. No\n"), nil, "> is not the cursor")
eq(core.parse_prompt("Proceed?\n 1. Yes\n 2. No\n"), nil, "no cursor")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n ❯ 2. No\n"), nil, "two cursors")

-- the whole text is compared, however far above the choices it differs
local below = ("   same line\n"):rep(20) .. PROMPT
local shown = core.parse_prompt("   rm a\n" .. below)
eq(shown.raw .. "\n", "   rm a\n" .. below, "raw is the text without its trailing blank lines")
eq(core.may_send(shown, "   rm a\n" .. below, "blocked", 1), true, "same long prompt")
eq((core.may_send(shown, "   rm b\n" .. below, "blocked", 1)), false, "a difference far above the choices")

-- wrapping counts characters and never drops one
local function wrapped(text, width) return table.concat(core.wrap(text, width), "|") end
eq(wrapped("abcdef", 3), "abc|def", "wrap at the width")
eq(wrapped("abcdefg", 3), "abc|def|g", "wrap keeps the rest")
eq(wrapped("abc", 3), "abc", "a line that just fits")
eq(wrapped("ab\n\ncd", 3), "ab||cd", "an empty line stays one empty line")
eq(wrapped("éé│é", 2), "éé|│é", "wrap counts characters, not bytes")
eq(wrapped("", 3), "", "no text"); eq(#core.wrap("", 3), 1, "no text is one empty line")
eq(#core.wrap("a\n", 3), 2, "a trailing newline starts an empty line")

-- a wide character takes two cells
eq(wrapped("ab漢c", 3), "ab|漢c", "a wide character does not straddle the edge")
eq(wrapped("漢漢", 4), "漢漢", "wide characters that just fit")
eq(wrapped("漢a", 1), "漢|a", "a wide character alone on a line that is too narrow")
local cjk = core.wrap(("漢"):rep(65), 80)
eq(#cjk, 2, "65 wide characters take two lines")
eq(cjk[1], ("漢"):rep(40), "80 cells"); eq(cjk[2], ("漢"):rep(25), "the rest")
eq(wrapped("✅⭐⌚⚡", 5), "✅⭐|⌚⚡", "symbol emoji take two cells")
eq(wrapped("a✅⭐⌚⚡", 4), "a✅|⭐⌚|⚡", "a symbol emoji does not straddle the edge")
for _, line in ipairs(core.wrap("echo " .. ("🆗"):rep(38) .. "; HIDDEN_TAIL_COMMAND", 78)) do
  local _, emoji = line:gsub("🆗", "")
  local _, characters = line:gsub("[^\128-\191]", "")
  assert(characters + emoji <= 78, "each line needs at most the width")
end
-- the edges of the narrow ranges: U+10FF, U+2000, U+22FF, U+2500, U+25FC
for char in ("a é │ ─ ╌ … \225\131\191 \226\128\128 \226\139\191 \226\148\128 \226\151\188"):gmatch "%S+" do
  eq(#core.wrap(char .. char, 3), 1, "narrow: " .. char)
end
-- their neighbours: U+1100, U+1FFF, U+2300, U+24FF, U+25FD, then others
for char in ("\225\132\128 \225\191\191 \226\140\128 \226\147\191 \226\151\189 ❯ ﹐ 가 漢 🀄 🆎 🈁 🌀 𠀀"):gmatch "%S+" do
  eq(#core.wrap(char .. char, 3), 2, "wide: " .. char)
end

-- the dialog starts at the nearest solid rule above the first choice
local RULE, DASHED = ("─"):rep(20), ("╌"):rep(40)
eq(core.dialog_start({ RULE, "a", RULE .. "─  ", "b", "1. Yes" }, 5), 3, "nearest rule, trailing spaces trimmed")
eq(core.dialog_start({ RULE, "a", " " .. RULE, "b", "1. Yes" }, 5), 1, "an indented rule is inside the dialog")
eq(core.dialog_start({ "a", " " .. RULE, "b", "1. Yes" }, 4), nil, "only an indented rule")
eq(core.dialog_start({ "a", "b", "1. Yes" }, 3), nil, "no rule")
eq(core.dialog_start({ "a", ("─"):rep(19), "1. Yes" }, 3), nil, "19 characters are not a rule")
eq(core.dialog_start({ RULE .. " x", ("-"):rep(40), "1. Yes" }, 3), nil, "only rule characters")
eq(core.dialog_start({ "a", "╭" .. RULE .. "╮", "1. Yes" }, 3), nil, "top corners")
eq(core.dialog_start({ "a", ("━"):rep(20), "1. Yes" }, 3), 2, "heavy rule")
eq(core.dialog_start({ "a", "╰" .. RULE .. "╯", "1. Yes" }, 3), nil, "bottom corners")
eq(core.dialog_start({ "a", RULE, "diff", DASHED, "1. Yes" }, 5), 2, "a dashed line inside the dialog")
eq(core.dialog_start({ "a", DASHED, "1. Yes" }, 3), nil, "only a dashed line")
eq(core.dialog_start({ "a", "1. Yes", RULE }, 2), nil, "a rule below the choices")

eq(p.first, 9, "the line of the first choice")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n 2. No\n\n hint\n").first, 2, "first with a hint below")

-- a long label continues on the next lines, indented at least as far as itself
local two_lines = core.parse_prompt("Proceed?\n ❯ 1. Yes, and\n      more  \n        still more\n   2. No\n      way\n\n hint\n")
assert(two_lines, "wrapped labels")
eq(table.concat(two_lines.choices, "|"), "Yes, and more still more|No way", "wrapped labels are joined")
eq(two_lines.first, 2, "first with wrapped labels")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n     more\n   2. No\n"), nil, "indented less than the label")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n\n      more\n   2. No\n"), nil, "a blank line ends the choices")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n      more\n   3. No\n"), nil, "a gap after a wrapped label")
eq(core.parse_prompt("Proceed?\n ❯ 1. Yes\n   2. No\n      way\n\n hint\n hint\n"), nil, "three lines after a wrapped label")
eq(core.parse_prompt("Proceed?\n   1. a\n ❯ 1. Yes\n   2. No\n"), nil, "a numbered line right above the choices")

-- real prompts, captured from Claude Code 2.1.358 in a pane of 67 columns
local function fixture(name)
  local file = assert(io.open((arg[0]:match("^(.*/)") or "./") .. "testdata/" .. name .. ".txt", "rb"))
  local text = file:read("*a")
  file:close()
  return text
end
local AUTO = "Yes, and switch to auto mode · auto mode handles these prompts for you"
for name, want in pairs({
  ["bash-short"] = { start = 11, first = 20, title = "Do you want to proceed?",
    choices = { "Yes", "Yes, and don’t ask again for: python3 *", AUTO, "No" } },
  ["bash-long"] = { start = 9, first = 25, title = "Do you want to proceed?", choices = { "Yes", AUTO, "No" } },
  ["edit"] = { start = 3, first = 14, title = "Do you want to make this edit to notes.txt?", choices = { "Yes",
    "Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session (shift+tab)", "No" } },
}) do
  local text = fixture("prompt-" .. name)
  local real = core.parse_prompt(text)
  assert(real, name .. " is recognised")
  eq(#real.choices, #want.choices, name .. " number of choices")
  eq(table.concat(real.choices, "|"), table.concat(want.choices, "|"), name .. " choices")
  eq(real.title, want.title, name .. " title")
  eq(real.first, want.first, name .. " first choice")
  eq(real.mode, "choice", name .. " mode"); eq(real.cursor, 1, name .. " cursor"); eq(next(real.typed), nil, name .. " typed")
  local as_permission = core.parse_prompt(text, "permission")
  eq(as_permission.mode, "choice", name .. " mode as a permission")
  eq(table.concat(as_permission.choices, "|"), table.concat(want.choices, "|"), name .. " choices as a permission")
  eq(core.may_send(as_permission, text, "blocked", 1, "permission"), true, name .. " can be answered as a permission")
  eq(core.dialog_start(core.wrap(text, math.huge), real.first), want.start, name .. " dialog start")
  eq(core.may_send(real, text, "blocked", #want.choices), true, name .. " can be answered")
  eq((core.may_send(real, text, "blocked", #want.choices + 1)), false, name .. " has no other choice")
end

-- a command that is itself a solid line
local ruled = core.wrap(fixture("prompt-bash-short"), math.huge)
eq(ruled[16], ' python3 -c "print(6*7)"', "the command's line")
ruled[16] = " " .. ("─"):rep(30)
eq(core.dialog_start(ruled, core.parse_prompt(table.concat(ruled, "\n")).first), 11, "a rule as the command")

-- real questions: one single choice is answerable, the rest goes to the pane
local PANE, TYPING = "answer this one in the pane, press enter", "that choice needs typing, press enter"
local function refused(text, n, why, what)
  for _, shown_as in ipairs { "question", "permission" } do -- only the kind just read counts
    local ok, reason = core.may_send(core.parse_prompt(text, shown_as), text, "blocked", n, "question")
    eq(ok, false, what); eq(reason, why, what .. ": reason")
  end
end
local single = fixture("question-single")
local q = core.parse_prompt(single, "question")
eq(table.concat(q.choices, "|"), "Apple Crisp and mildly sweet.|Banana Soft, sweet and easy to peel.|"
  .. "Cherry Small, juicy and a bit tart.|Type something else", "question choices")
eq(q.title, "Which fruit do you prefer?", "question title")
eq(q.mode, "choice", "question mode"); eq(q.cursor, 1, "question cursor")
eq(q.typed[4], true, "choice 4 needs typing"); eq(q.typed[1] or q.typed[2] or q.typed[3], nil, "the others do not")
for n = 1, 3 do eq(core.may_send(q, single, "blocked", n, "question"), true, "question choice " .. n) end
eq(core.may_send(q, single, "blocked", nil, "question"), true, "y on a question")
refused(single, 4, TYPING, "a choice that needs typing")
refused(single, 5, "no such choice", "a fifth choice")
local on_typed = single:gsub("❯ 1", "  1"):gsub("  4%.", "❯ 4.")
eq(core.parse_prompt(on_typed).cursor, 4, "cursor on choice 4")
refused(on_typed, nil, TYPING, "y with the cursor on a choice that needs typing")
for n = 1, 5 do refused(on_typed, n, TYPING, "the cursor may be in a text field, choice " .. n) end
for what, text in pairs({
  ["text typed in the last choice"] = on_typed:gsub("Type something else", "hello"),
  ["text typed, cursor moved away"] = single:gsub("Type something else", "hello"),
}) do
  for n = 1, 4 do refused(text, n, PANE, what) end
  refused(text, nil, PANE, what)
end

for name, title in pairs({ multi = "Which toppings do you want?", two = "Which colour?" }) do
  local text = fixture("question-" .. name)
  local parsed = core.parse_prompt(text, "question")
  assert(parsed, name .. " is recognised")
  eq(#parsed.choices, 4, name .. " choices"); eq(parsed.title, title, name .. " title")
  eq(parsed.mode, "pane", name .. " mode"); eq(parsed.cursor, 1, name .. " cursor")
  for n = 1, 5 do refused(text, n, PANE, name .. " choice " .. n) end
  refused(text, nil, PANE, name .. " y")
end
eq(core.parse_prompt((single:gsub("2%. Banana", "2. [x] Banana"))).mode, "pane", "one checkbox is enough")
eq(core.parse_prompt((fixture("question-two"):gsub("Colour", "Colour · tone"))).mode, "pane", "a dot in a tab's name")
eq(core.parse_prompt((fixture("question-two"):gsub("─", ""))).mode, "choice", "no top rule, refused by the block")

-- a question whose header is not recognised goes to the pane
local two = fixture("question-two")
local OLD_RULE = ("─"):rep(49) .. "\n"
for what, text in pairs({
  ["a blank line under the rule"] = two:gsub("\n", "\n\n", 1),
  ["an arrow before Ask"] = two:gsub("  Ask", "← Ask", 1),
  ["a rule under the header"] = two:gsub("Submit\n", "Submit\n" .. OLD_RULE, 1),
  ["an older rule only"] = OLD_RULE .. "  output\n" .. two:gsub("^[^\n]*\n", ""),
  ["no rule"] = two:gsub("^[^\n]*\n", ""),
}) do
  assert(text ~= two, what)
  eq(core.parse_prompt(text, "question").mode, "pane", what)
  for n = 1, 4 do refused(text, n, PANE, what) end
  refused(text, nil, PANE, what)
end

-- coloured text: each span is written as {style}text
local FIELDS = { "fg", "bg", "bold", "italic", "underline", "dim", "reverse", "strikethrough" }
local function spans(line)
  local out = {}
  for _, span in ipairs(line) do
    local set, count = {}, 0
    for _, field in ipairs(FIELDS) do
      local value = span.style and span.style[field]
      if value ~= nil then set[#set + 1] = value == true and field or field .. "=" .. value end
    end
    for _ in pairs(span.style or {}) do count = count + 1 end
    eq(count, #set, "only known fields"); assert(not span.style or count > 0, "no empty style")
    out[#out + 1] = (span.style and "{" .. table.concat(set, " ") .. "}" or "") .. span.text
  end
  return table.concat(out, "|")
end
local function parsed(vt)
  local out = {}
  for i, line in ipairs(core.parse_vt(vt)) do out[i] = spans(line) end
  return table.concat(out, "\n")
end
for params, want in pairs({
  ["1"] = "bold", ["2"] = "dim", ["3"] = "italic", ["4"] = "underline", ["7"] = "reverse", ["9"] = "strikethrough",
  ["30"] = "fg=0", ["37"] = "fg=7", ["90"] = "fg=8", ["97"] = "fg=15",
  ["40"] = "bg=0", ["47"] = "bg=7", ["100"] = "bg=8", ["107"] = "bg=15",
  ["38;5;208"] = "fg=208", ["48;5;0"] = "bg=0", ["38;2;215;119;87"] = "fg=#d77757", ["48;2;0;0;10"] = "bg=#00000a",
  ["1;38;2;1;2;3;48;5;4;9"] = "fg=#010203 bg=4 bold strikethrough",
  ["1;0;3"] = "italic", ["1;;3"] = "italic", ["5;1;58;99"] = "bold", ["38;5;256;1"] = "bold", ["4:3;1"] = "bold", ["58;5;1;3"] = "italic",
}) do
  eq(parsed("a\27[" .. params .. "mb"), "a|{" .. want .. "}b", "SGR " .. params)
end
local ALL = "\27[1;2;3;4;7;9;31;42m"
for params, want in pairs({
  ["22"] = "fg=1 bg=2 italic underline reverse strikethrough", ["23"] = "fg=1 bg=2 bold underline dim reverse strikethrough",
  ["24"] = "fg=1 bg=2 bold italic dim reverse strikethrough", ["27"] = "fg=1 bg=2 bold italic underline dim strikethrough",
  ["29"] = "fg=1 bg=2 bold italic underline dim reverse", ["39"] = "bg=2 bold italic underline dim reverse strikethrough",
  ["49"] = "fg=1 bold italic underline dim reverse strikethrough",
}) do
  eq(parsed(ALL .. "\27[" .. params .. "mb"), "{" .. want .. "}b", "reset " .. params)
end
eq(parsed(ALL .. "a\27[0mb" .. ALL .. "\27[mc"), "{fg=1 bg=2 bold italic underline dim reverse strikethrough}a|bc", "full resets")
eq(parsed("\27[31ma\27[0m\27[31mb"), "{fg=1}ab", "the same style is one span")
eq(parsed("\27[31ma\nb\n\nc\27[0md"), "{fg=1}a\n{fg=1}b\n\n{fg=1}c|d", "the style goes on after a line break")
eq(parsed("a\27[3Cb\27[Cc\27[41m\27[2Cd"), "a   b c|{bg=1}  d", "cursor forward is spaces")
eq(parsed("a\27[2Kb\27[?25lc\27[>4;2md\27[1 qe"), "abcde", "other CSI")
eq(parsed("a\27]0;title\7b\27]8;;http://x\27\\c\27Pq\27\\d"), "abcd", "OSC and DCS")
eq(parsed("a\27(Bb\0277c\27\nd\27[12\ne\27]0;x\nf\27"), "abc\nd\ne\nf", "other, lone and unfinished escapes")
eq(parsed("a \27[1m  \27[0m  \nb  \n   "), "a\nb\n", "trailing spaces")
eq(parsed("a\27[41m  \27[0m  \n\27[7m  \n\27[0;44mb  "), "a\n\n{bg=4}b", "trailing spaces, whatever their style")
eq(parsed("\27[31ma\r\n\r\nb  \r\n"), "{fg=1}a\n\n{fg=1}b\n", "lines that end with CR LF")
eq(parsed("\27[31ma\r\n\r\nb  \r\n"), parsed("\27[31ma\n\nb  \n"), "both line breaks")
eq(parsed("a\rb\7c\8\n\rd"), "abc\nd", "control bytes")
eq(core.plain(core.parse_vt("a\27[41m  \27[0m\n\n b \n")), "a\n\n b\n", "plain text, right-trimmed")
eq(core.plain(core.parse_vt("")), "", "no coloured text")

-- coloured lines are wrapped where the plain text is
local function texts(lines)
  local out = {}
  for i, line in ipairs(lines) do
    out[i] = ""
    for _, span in ipairs(line) do out[i] = out[i] .. span.text end
  end
  return table.concat(out, "|")
end
local function read(name)
  local file = assert(io.open((arg[0]:match("^(.*/)") or "./") .. "testdata/" .. name, "rb"))
  local text = file:read("*a")
  file:close()
  return text
end
local REAL, REAL_VT = read("colour-permission.text"), read("colour-permission.vt")
local real_lines = core.parse_vt(REAL_VT)
eq(core.plain(real_lines), (REAL .. "\n"):gsub(" +\n", "\n"):sub(1, -2), "a real screen")
eq(spans(real_lines[8]), "{fg=#b1b9f9} |{fg=#b1b9f9 bold}Bash command", "a real line")
eq(spans(real_lines[2]), "{bg=#323232}  |{fg=#ffffff bg=#323232}-c \"print(6*7)\"", "a real background ends with its text")
assert(REAL_VT:find("\r\n", 1, true), "the real line breaks")
local WIDE = "\27[1m漢a\27[32m漢漢b\27[0m é\27[44m🆗x   \n\n"
for _, vt in ipairs({ REAL_VT, WIDE, "" }) do
  for _, width in ipairs({ 1, 3, 20, 40, 77, 120 }) do
    local lines = core.parse_vt(vt)
    eq(texts(core.wrap_spans(lines, width)), wrapped(core.plain(lines), width), "wrapped at " .. width)
  end
end
local cut_span = core.wrap_spans(core.parse_vt("a\27[31mbcdef\27[0mg"), 3)
eq(spans(cut_span[1]) .. "/" .. spans(cut_span[2]) .. "/" .. spans(cut_span[3]), "a|{fg=1}bc/{fg=1}def/g", "a split span keeps its style")

-- the colours are used only with the text they belong to
eq(core.plain(core.coloured("a\nb", "\27[31ma \nb")), "a\nb", "the same text")
eq(core.plain(core.coloured("a \n\n", "\27[31ma\n\n")), "a", "without the last blank lines, as in the preview")
eq(core.coloured("a\nb", "a\nc"), nil, "another text"); eq(core.coloured("a", nil), nil, "not read")

-- hostile input takes no time and no memory
local started = os.clock()
eq(parsed("a\27[9999999Cx"), "a" .. (" "):rep(1000) .. "x", "cursor forward is capped")
eq(parsed("a\27[1000Cx"), "a" .. (" "):rep(1000) .. "x", "at the cap")
local BLANKS = (" "):rep(50000)
eq(parsed("a" .. BLANKS), "a", "a long run of trailing spaces"); eq(parsed(BLANKS), "", "a blank line")
eq(parsed(BLANKS .. "x"), BLANKS .. "x", "leading spaces are kept")
eq(core.plain({ { { text = BLANKS .. "x" .. BLANKS } } }), BLANKS .. "x", "plain trims it too")
eq(core.plain(core.coloured(BLANKS .. "x" .. BLANKS, BLANKS .. "x")), BLANKS .. "x", "and so does the comparison")
assert(os.clock() - started < 1, "promptly")

-- a style's key tells styles apart
eq(core.style_key(nil), core.style_key({}), "no style")
eq(core.style_key({ fg = 1, bold = true }), core.style_key({ bold = true, fg = 1 }), "same style")
for _, other in ipairs({ { bg = 1 }, { fg = 11 }, { fg = 1, dim = true }, { fg = "#000001" } }) do
  assert(core.style_key({ fg = 1 }) ~= core.style_key(other), "different styles")
end

print("ok")
