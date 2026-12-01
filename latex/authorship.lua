-- authorship.lua -- Lua side of authorship.sty (LuaLaTeX only)
-- MIT licence, https://github.com/odv-hu/tex-authorship

local M = {}
local citation_colour = {1, 0, 0}

local attr            -- attribute register number, set by init()
local gradient = false
local UNSET = -0x7FFFFFFF

local GLYPH = node.id("glyph")
local RULE  = node.id("rule")
local HLIST = node.id("hlist")
local VLIST = node.id("vlist")
local get_attribute = node.get_attribute

-- Default colours by kind, RGB 0..1. Your own text is never touched.
local kind_colour = {
  ai        = {0.88, 0.07, 0.50},   -- punchy magenta
  human     = {0.15, 0.40, 0.85},   -- blue
  reference = {0.50, 0.50, 0.50},   -- grey
}
local prefix_kind = { ["@"] = "human", ["&"] = "ai", ["*"] = "reference" }
-- Gradient stops for AI text (cycled along each passage).
local gradient_stops = {
  {0.90, 0.08, 0.52},  -- magenta
  {0.98, 0.42, 0.10},  -- orange
  {0.55, 0.20, 0.95},  -- violet
}
local GRADIENT_PERIOD = 240   -- glyphs per full cycle
local GRADIENT_STEP   = 3     -- glyphs that share one colour step

-- \AuthorshipColor / \AuthorshipGradient settings: label / key / kind ->
--   { solid = {r,g,b} }  or  { stops = { {r,g,b}, {r,g,b}, ... } }   (the last command for a name wins)
local overrides = {}
local authors = {}            -- key -> {key, kind, label, count}
local author_order = {}
local instances = {}          -- attribute value -> {author, n}
local stack = {}

----------------------------------------------------------------------
-- helpers

local function to_hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function from_hex(h)
  return (h:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end))
end

local function warn(msg)
  texio.write_nl("term and log", "Package authorship Warning: " .. msg)
  texio.write_nl("term and log", "")
end

local function author(key)
  local a = authors[key]
  if not a then
    local prefix, label = key:sub(1, 1), key:sub(2)
    a = { key = key, kind = prefix_kind[prefix] or "human", label = label, count = 0 }
    authors[key] = a
    author_order[#author_order + 1] = key
  end
  return a
end

-- How an author is drawn: an override for its key, label or kind (most specific first),
-- else the package-wide [gradient] option for AI authors, else the default colour of its kind.
local function style_of(a)
  local o = overrides[a.key] or overrides[a.label]
  if o then return o end
  local k = overrides[a.kind]
  if gradient and a.kind == "ai" then
    -- as in earlier versions, [gradient] wins over a kind-wide solid colour;
    -- a kind-wide \AuthorshipGradient{ai}{...} replaces the default stops
    if k and k.stops then return k end
    return { stops = gradient_stops }
  end
  return k or { solid = kind_colour[a.kind] }
end

local function lerp(c1, c2, t)
  return { c1[1] + (c2[1] - c1[1]) * t, c1[2] + (c2[2] - c1[2]) * t, c1[3] + (c2[3] - c1[3]) * t }
end

-- Colour i glyphs into a gradient that runs through the stops and back to the first.
local function gradient_colour(i, stops)
  local n = #stops
  local pos = ((i % GRADIENT_PERIOD) / GRADIENT_PERIOD) * n
  local k = math.floor(pos)
  return lerp(stops[k + 1], stops[(k + 1) % n + 1], pos - k)
end

local function pdf_colour(c)
  return string.format("%.3f %.3f %.3f rg %.3f %.3f %.3f RG", c[1], c[2], c[3], c[1], c[2], c[3])
end

local function push(c)
  local n = node.new("whatsit", "pdf_colorstack")
  n.stack, n.command, n.data = 0, 1, pdf_colour(c)
  return n
end

local function pop()
  local n = node.new("whatsit", "pdf_colorstack")
  n.stack, n.command, n.data = 0, 2, ""
  return n
end

----------------------------------------------------------------------
-- reading: turn marker comment lines into \AuthorshipOpen / \AuthorshipClose

-- Review metadata is opt-in per passage. Validate against the saved source before
-- typesetting, so even a passage spanning pages cannot briefly appear reviewed.
local review_records, source_cache = {}, {}
local function review_comment(line)
  local value = line:match("^%s*%%%s*authorship%-review:%s*(.*)$")
  return value and value:gsub("%s+$", "")
end
local function source_lines(filename)
  if source_cache[filename] then return source_cache[filename] end
  local f = io.open(filename, "rb")
  if not f then return nil end
  local text = f:read("*a"); f:close()
  local lines = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do lines[#lines+1] = line:gsub("\r$", "") end
  source_cache[filename] = lines
  return lines
end
local function checked_review(json, line, filename)
  local ok = pcall(require, "lualibs")
  if not ok or not utilities or not utilities.json or not sha2 then return nil end
  local parsed, r = pcall(utilities.json.tolua, json)
  if not parsed or type(r) ~= "table" or r.version ~= 1 or
      (r.status ~= "reviewed" and r.status ~= "revised") or type(r.by) ~= "string" or
      r.by:match("^%s*$") or r.by:find("[\r\n]") or type(r.color) ~= "string" or
      not r.color:match("^#%x%x%x%x%x%x$") or type(r.hash) ~= "string" or
      #r.hash ~= 64 or not r.hash:match("^[0-9a-f]+$") then return nil end
  r.stale = true
  local lines = source_lines(filename)
  if not lines or not lines[line] or review_comment(lines[line]) ~= json then return r end
  local label = (lines[line-1] or ""):match("^%s*%%%[&([^%]]+)%]%s*$")
  if not label then return nil end
  local key = "&" .. label:gsub("^%s+", ""):gsub("%s+$", "")
  local keys, body = {key}, {}
  for j=line+1,#lines do
    local close,prefix,name = lines[j]:match("^%s*%%%[(/?)([@&%*])([^%]]+)%]%s*$")
    if prefix then
      local k = prefix .. name:gsub("^%s+", ""):gsub("%s+$", "")
      if close == "/" then
        if keys[#keys] ~= k then return r end
        keys[#keys] = nil
        if #keys == 0 then
          r.stale = to_hex(sha2.digest256(key .. "\n" .. table.concat(body,"\n"))) ~= r.hash
          return r
        end
      else keys[#keys+1] = k end
    end
    if not review_comment(lines[j]) then body[#body+1] = lines[j] end
  end
  return r
end

local function rewrite_line(line)
  local json = review_comment(line)
  if json then
    local r = checked_review(json, tex.inputlineno, status.filename or "")
    if r then
      review_records[#review_records+1] = r
      return "\\directlua{authorship.set_review(" .. #review_records .. ")}%"
    end
    warn("invalid review metadata ignored")
    return nil
  end
  local close, prefix, label = line:match("^%s*%%%[(/?)([@&%*])([^%]]+)%]%s*$")
  if not prefix then
    -- default target for \AuthorshipVenues (ADR-0023); the line stays an ordinary comment
    if not M.venue_comment_target then
      local target = line:match("^%s*%%%s*authorship%-target%-journal:%s*(.-)%s*$")
      if target and target ~= "" then M.venue_comment_target = target end
    end
    return nil
  end
  label = label:gsub("^%s+", ""):gsub("%s+$", "")
  local cs = close == "/" and "\\AuthorshipClose" or "\\AuthorshipOpen"
  -- hex keeps any character in the label safe from TeX; the final % swallows the line end,
  -- exactly like the comment line it replaces
  return cs .. "{" .. to_hex(prefix .. label) .. "}%"
end

----------------------------------------------------------------------
-- typesetting: track the current author in an attribute

local function set_current()
  local top = stack[#stack]
  tex.setattribute("global", attr, top or UNSET)
end

function M.open(hex)
  local a = author(from_hex(hex))
  local id = #instances + 1
  instances[id] = { author = a, n = 0 }
  stack[#stack + 1] = id
  set_current()
end

function M.set_review(id)
  local inst = instances[stack[#stack]]
  if inst and inst.author.kind == "ai" then
    inst.review = review_records[id]
    inst.review.used = true
    if inst.review.stale then warn("AI passage changed since " .. inst.review.status .. " by " .. inst.review.by) end
  end
end

function M.close(hex)
  local key = from_hex(hex)
  for i = #stack, 1, -1 do
    if instances[stack[i]].author.key == key then
      for j = #stack, i, -1 do stack[j] = nil end
      set_current()
      return
    end
  end
  warn("closing marker %[/" .. key .. "] has no matching opening marker")
end

----------------------------------------------------------------------
-- shipout: colour every glyph (and rule) carrying the attribute, and count
-- characters and words per author

local DISC = node.id("disc")
local GLUE = node.id("glue")
local WHATSIT = node.id("whatsit")
local COLORSTACK = node.subtype("pdf_colorstack")
local EXCLUDED = 0x7FFFFF00     -- attribute value for text left out of the counts (the summary itself)

local stats = {}                -- key ("Mine" or author key) -> {chars, words}
-- AI-origin words by the review state of the passage they count for (ADR-0021).
-- Counted at the same moment as the author's word, so the states add up to the AI total.
local REVIEW_STATES = { "unreviewed", "reviewed", "revised", "changed" }
local review_words = { unreviewed = 0, reviewed = 0, revised = 0, changed = 0 }
local function stats_for(key)
  local s = stats[key]
  if not s then s = { chars = 0, words = 0 }; stats[key] = s end
  return s
end

-- Word state. A word is a run of glyphs between spaces; it counts once, for the author
-- of its first letter or digit. Runs of punctuation alone are not words.
local in_word, word_counted = false, false
local carry, carry_counted = false, false   -- a line ended in a hyphen: the word continues

local function end_word() in_word, word_counted = false, false end

local function wordish(ch)
  return ch and ((ch >= 48 and ch <= 57) or (ch >= 65 and ch <= 90) or (ch >= 97 and ch <= 122) or ch >= 0xC0)
end

local function count_glyph(n, key, inst)
  local s = stats_for(key)
  local chars = 0
  if n.components then for _ in node.traverse_id(GLYPH, n.components) do chars = chars + 1 end end
  s.chars = s.chars + math.max(chars, 1)        -- a ligature like "fi" counts as two
  in_word = true
  if not word_counted and wordish(n.char) then
    s.words = s.words + 1
    word_counted = true
    if inst and inst.author.kind == "ai" then
      local r = inst.review
      local state = not r and "unreviewed" or r.stale and "changed" or r.status
      review_words[state] = review_words[state] + 1
    end
  end
end

local function colour_for(n)
  local id = get_attribute(n, attr)
  if id == EXCLUDED then
    if n.id == GLYPH then end_word() end
    return nil
  end
  local citation = M.citation_attr and get_attribute(n, M.citation_attr) == 1
  local inst = id and instances[id]
  if not inst then
    if n.id == GLYPH then count_glyph(n, "Mine") end
    if citation then return "citation", citation_colour end
    return nil
  end
  local a = inst.author
  if n.id == GLYPH then count_glyph(n, a.key, inst) end
  if citation then return "citation", citation_colour end
  local style = style_of(a)
  if style.stops then
    local step = math.floor(inst.n / GRADIENT_STEP)
    inst.n = inst.n + 1
    local c = gradient_colour(step * GRADIENT_STEP, style.stops)
    if inst.review and not inst.review.stale then c = lerp(c, {1,1,1}, 0.55) end
    return id .. ":" .. step, c
  end
  if inst.review and not inst.review.stale then return id .. ":review", lerp(style.solid, {1,1,1}, 0.55) end
  return a.key, style.solid
end

-- Zero-net-width rules in the left margin of each affected text line. Added
-- after counting/colouring, so the bars themselves never enter statistics.
local function review_bars(line)
  local found, ordered = {}, {}
  local function scan(head)
    for n in node.traverse(head) do
      if n.id == GLYPH then
        local inst = instances[get_attribute(n,attr)]
        local r = inst and inst.review
        if r then
          local key = r.by .. r.color .. r.status .. tostring(r.stale)
          if not found[key] then found[key] = true; ordered[#ordered+1] = r end
        end
      elseif (n.id == HLIST or n.id == VLIST) and n.head then scan(n.head) end
    end
  end
  scan(line.head)
  for i,r in ipairs(ordered) do
    local c = {}
    for h in r.color:gmatch("%x%x") do c[#c+1] = tonumber(h,16)/255 end
    for bar=1,(r.status == "revised" and not r.stale and 2 or 1) do
      local offset, width = tex.sp((3+i*5+bar*2) .. "pt"), tex.sp("1pt")
      local first = line.head
      local back = node.new("kern"); back.kern = -offset
      local rule = node.new("rule"); rule.width = width
      rule.height = r.stale and tex.sp("2pt") or line.height
      rule.depth = r.stale and 0 or line.depth
      local forward = node.new("kern"); forward.kern = offset-width
      line.head = node.insert_before(line.head,first,back)
      line.head = node.insert_before(line.head,first,push(c))
      line.head = node.insert_before(line.head,first,rule)
      line.head = node.insert_before(line.head,first,pop())
      line.head = node.insert_before(line.head,first,forward)
    end
  end
end

-- Colour stack 0 is shared with explicit colour (\textcolor, \color), which arrives
-- as push and pop whatsits. Stack operations are last in, first out, so a passage
-- colour closed at the end of a line while explicit colour opened after it is still
-- open would pop the explicit colour instead, and the next line would lose it (#5).
-- `colour_stack` mirrors stack 0 across lines and pages: entries are
-- {ours = true} or {data = "...", explicit = true|false}. A push met inside a line of
-- text is explicit colour; pushes in vertical lists (the output routine's normal
-- colour around the page body) are not. Passage colour is not pushed while explicit
-- colour is on top, so explicit colour keeps winning on every line.
local colour_stack = {}

local function colour_op(n)
  if n.id ~= WHATSIT or n.subtype ~= COLORSTACK or n.stack ~= 0 then return nil end
  return n.command          -- 0 set, 1 push, 2 pop, 3 current
end

local function explicit_on_top()
  local top = colour_stack[#colour_stack]
  return top and top.explicit
end

local function push_ours(head, before, c)
  colour_stack[#colour_stack + 1] = { ours = true }
  return node.insert_before(head, before, push(c))
end

-- Close the passage colour. Entries pushed after it are popped with it and pushed
-- again, so they survive with the same colour.
local function pop_ours(head, before, at_end)
  local k = #colour_stack
  while k > 0 and not colour_stack[k].ours do k = k - 1 end
  local function put(n)
    if at_end then node.insert_after(head, node.tail(head), n)
    else head = node.insert_before(head, before, n) end
  end
  if k == 0 then put(pop()); return head end   -- not mirrored: behave as before
  local above = {}
  for j = k + 1, #colour_stack do above[#above + 1] = colour_stack[j] end
  for _ = k, #colour_stack do put(pop()) end
  for j = #colour_stack, k, -1 do colour_stack[j] = nil end
  for _, e in ipairs(above) do
    local n = node.new("whatsit", "pdf_colorstack")
    n.stack, n.command, n.data = 0, 1, e.data
    put(n)
    colour_stack[#colour_stack + 1] = e
  end
  return head
end

local function process(head, horizontal)
  local current = nil
  local last_content = nil      -- id of the last glyph/disc/box/rule, to spot lines ending in a hyphen
  local n = head
  while n do
    local id = n.id
    if id == GLYPH or id == RULE then
      local key, c = colour_for(n)
      if id == RULE then end_word() end
      if key ~= current and not (current == nil and explicit_on_top()) then
        if current then head = pop_ours(head, n) end
        if key and not explicit_on_top() then head = push_ours(head, n, c) else key = nil end
        current = key
      end
      last_content = id
    elseif id == GLUE then
      end_word()
    elseif id == WHATSIT then
      local op = colour_op(n)
      if op == 1 then
        colour_stack[#colour_stack + 1] = { data = n.data, explicit = horizontal or false }
      elseif op == 2 then
        if current then head = pop_ours(head, n); current = nil end
        colour_stack[#colour_stack] = nil
      elseif op == 0 and #colour_stack > 0 and not colour_stack[#colour_stack].ours then
        colour_stack[#colour_stack].data = n.data
      end
    elseif id == DISC then
      carry_counted = word_counted
      last_content = id
    elseif id == HLIST or id == VLIST then
      if current then head = pop_ours(head, n); current = nil end
      if carry then in_word, word_counted, carry = true, carry_counted, false else end_word() end
      if n.head then n.head = process(n.head, id == HLIST) end
      if id == HLIST and n.subtype == 1 and n.head then review_bars(n) end
      last_content = id
    end
    n = n.next
  end
  if current then head = pop_ours(head, nil, true) end
  if last_content == DISC then carry = true end
  return head
end

----------------------------------------------------------------------
-- summary

local function summary_string()
  local parts = {}
  local mine = stats_for("Mine")
  parts[1] = "Mine=" .. mine.chars .. "," .. mine.words
  for _, key in ipairs(author_order) do
    local s = stats[key]
    if s and s.chars > 0 then parts[#parts + 1] = key .. "=" .. s.chars .. "," .. s.words end
  end
  return table.concat(parts, "|")
end

-- "reviews=<passages with review metadata>|unreviewed=<words>|reviewed=...|revised=...|changed=..."
local function review_string()
  local used = 0
  for _, r in ipairs(review_records) do if r.used then used = used + 1 end end
  local parts = { "reviews=" .. used }
  for _, state in ipairs(REVIEW_STATES) do parts[#parts + 1] = state .. "=" .. review_words[state] end
  return table.concat(parts, "|"), used
end

function M.finish()
  if #stack > 0 then
    warn("marker %[" .. instances[stack[#stack]].author.key .. "] is never closed")
  end
  local s = summary_string()
  texio.write_nl("term and log", "authorship: characters,words per author: " .. (s:gsub("|", "; ")))
  local r, used = review_string()
  if used > 0 then
    texio.write_nl("term and log", "authorship: AI-origin words by review state: " .. (r:gsub("|", "; ")))
  end
  texio.write_nl("term and log", "")
  tex.sprint("\\AuthorshipWriteAux{")
  tex.sprint(-2, s)
  tex.sprint("}\\AuthorshipWriteReviewAux{")
  tex.sprint(-2, r)
  tex.sprint("}")
end

local function group_digits(n)
  local s = tostring(n)
  local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (out:gsub("^,", ""))
end

-- A small framed colour square for the summary table, like a legend key.
-- Your own text gets solid black; AI text in gradient mode gets the gradient in bands.
local SWATCH_BANDS = 9
local function rgb_string(c) return string.format("%.3f %.3f %.3f", c[1], c[2], c[3]) end

local function swatch(key)
  local bands = {}
  if key == "Mine" then
    bands[1] = "\\AuthorshipBand{1}{0 0 0}"
  else
    local style = style_of(author(key))
    if style.stops then
      for i = 0, SWATCH_BANDS - 1 do
        local c = gradient_colour(math.floor(i * GRADIENT_PERIOD / SWATCH_BANDS), style.stops)
        bands[#bands + 1] = string.format("\\AuthorshipBand{%.4f}{%s}", 1 / SWATCH_BANDS, rgb_string(c))
      end
    else
      bands[1] = "\\AuthorshipBand{1}{" .. rgb_string(style.solid) .. "}"
    end
  end
  return "\\AuthorshipSwatchBox{" .. table.concat(bands) .. "}"
end

local function pct(n, total)
  if total == 0 then return "--" end
  return string.format("%.1f\\,\\%%", 100 * n / total)
end

-- Placeholders printed on the first run stay out of the counts like the tables they stand
-- for, so the second run already shows correct numbers (#23).
local function excluded(text)
  return "\\begingroup\\attribute" .. attr .. "=" .. EXCLUDED .. "\\relax " .. text .. "\\endgroup"
end

-- Summary labels are TeX macros set by \\AuthorshipLabel (ADR-0022), so accents and
-- TeX markup work in them. The defaults in authorship.sty are the English labels.
local function label(key) return "\\csname authorship@label@" .. key .. "\\endcsname" end

function M.typeset_review_legend()
  local seen, rows = {}, {}
  for _,r in ipairs(review_records) do
    local key = r.by .. r.status .. r.color .. tostring(r.stale)
    if r.used and not seen[key] then seen[key] = true; rows[#rows+1] = r end
  end
  if #rows == 0 then return end
  tex.sprint("\\par\\begingroup\\attribute" .. attr .. "=" .. EXCLUDED .. "\\relax\\small\\medskip\\noindent " .. label("legend") .. ":\\par")
  for _,r in ipairs(rows) do
    local c = {}
    for h in r.color:gmatch("%x%x") do c[#c+1] = string.format("%.3f",tonumber(h,16)/255) end
    tex.sprint("\\noindent\\AuthorshipSwatchBox{\\AuthorshipBand{1}{" .. table.concat(c," ") .. "}}\\enspace ")
    tex.sprint(label(r.stale and "legendchanged" or r.status == "revised" and "legendrevised" or "legendreviewed") .. ": ")
    tex.sprint(-2, r.by)
    tex.sprint("\\par")
  end
  tex.sprint("\\endgroup")
end

-- Review progress of AI-origin words from the previous run (ADR-0021). The summary
-- appends it only when that run met review metadata, so documents without reviews keep
-- their output; \AuthorshipReviewProgress asks for it explicitly.
function M.typeset_review_progress(full_width, explicit)
  local prev = M.previous_review
  if not prev or prev == "" then
    if explicit then
      tex.sprint(excluded("\\textit{(AI review progress appears after the next LuaLaTeX run.)}"))
    end
    return
  end
  local v = {}
  for k, n in prev:gmatch("(%a+)=(%d+)") do v[k] = tonumber(n) end
  local total = 0
  for _, state in ipairs(REVIEW_STATES) do total = total + (v[state] or 0) end
  if not explicit and ((v.reviews or 0) == 0 or total == 0) then return end
  tex.sprint("\\par\\begingroup\\attribute" .. attr .. "=" .. EXCLUDED .. "\\relax\\medskip\\noindent")
  if total == 0 then
    tex.sprint("\\textit{(No AI-origin words in the typeset document.)}\\par\\endgroup")
    return
  end
  if full_width then
    tex.sprint("\\begin{tabular*}{\\linewidth}{@{}l@{\\extracolsep{\\fill}}rr@{}}")
  else
    tex.sprint("\\begin{tabular}{@{}l@{\\hspace{1.5em}}rr@{}}")
  end
  tex.sprint(label("progress") .. "&" .. label("words") .. "&\\%\\\\\\hline")
  for _, state in ipairs(REVIEW_STATES) do
    local n = v[state] or 0
    tex.sprint(string.format("%s&%s&%s\\\\", label(state), group_digits(n), pct(n, total)))
  end
  tex.sprint(string.format("\\hline %s&\\textbf{%s}&%s\\\\", label("aitotal"), group_digits(total), pct(total, total)))
  tex.sprint((full_width and "\\end{tabular*}" or "\\end{tabular}") .. "\\par\\endgroup")
end

function M.typeset_summary(full_width)
  local prev = M.previous
  if not prev or prev == "" then
    tex.sprint(excluded("\\textit{(Authorship summary appears after the next LuaLaTeX run.)}"))
    return
  end
  local rows, tc, tw, have_words = {}, 0, 0, true
  for entry in prev:gmatch("[^|]+") do
    local key, c, w = entry:match("^(.*)=(%d+),(%d+)$")
    if not key then key, c = entry:match("^(.*)=(%d+)$"); have_words = false end
    if key then
      c, w = tonumber(c), tonumber(w or 0)
      rows[#rows + 1] = { key = key, c = c, w = w }
      tc, tw = tc + c, tw + w
    end
  end
  if tc == 0 then return end
  local function words(n) return have_words and group_digits(n) or "--" end
  local function wpct(n) return have_words and pct(n, tw) or "--" end
  -- the table itself is left out of the counts, so they don't drift from run to run
  tex.sprint("\\begingroup\\attribute" .. attr .. "=" .. EXCLUDED .. "\\relax")
  if full_width then
    tex.sprint("\\begin{tabular*}{\\linewidth}{@{}l@{\\hspace{0.5em}}l@{\\extracolsep{\\fill}}rrrr@{}}")
  else
    tex.sprint("\\begin{tabular}{@{}l@{\\hspace{0.5em}}l@{\\hspace{1.5em}}rr@{\\hspace{1.5em}}rr@{}}")
  end
  tex.sprint("\\multicolumn{2}{@{}l@{\\hspace{1.5em}}}{" .. label("author") .. "}&" .. label("characters") ..
    "&\\%&" .. label("words") .. "&\\%\\\\\\hline")
  for _, r in ipairs(rows) do
    tex.sprint(swatch(r.key) .. "&")
    if r.key == "Mine" then
      tex.sprint("\\AuthorshipOwnerName")       -- set with \AuthorshipOwner{...}; TeX accents work too
    else
      tex.sprint(-2, r.key:sub(2))
    end
    tex.sprint(string.format("&%s&%s&%s&%s\\\\", group_digits(r.c), pct(r.c, tc), words(r.w), wpct(r.w)))
  end
  tex.sprint(string.format("\\hline&%s&\\textbf{%s}&%s&\\textbf{%s}&%s\\\\", label("total"), group_digits(tc), pct(tc, tc), words(tw), wpct(tw)))
  tex.sprint((full_width and "\\end{tabular*}" or "\\end{tabular}") .. "\\endgroup")
  M.typeset_review_progress(full_width, false)
  M.typeset_review_legend()
end

----------------------------------------------------------------------
-- cited-venue summary (ADR-0023): \AuthorshipVenues. Mirrors src/venues.js rule for rule;
-- test/venues.test.js runs both on the same fixture and compares the tables.

local V = {}
local NO_VENUE = "No venue given"
local RECENT_YEARS = 5
local utf8_lower = unicode and unicode.utf8 and unicode.utf8.lower or string.lower

-- BibTeX entries without executing TeX (src/bibliography.js parseBib).
function V.parse_bib(text)
  local entries, warnings, strings = {}, {}, {}
  local i, n = 1, #text
  local function ch(k) return text:sub(k, k) end
  local function skip()
    while i <= n do
      local c = ch(i)
      if c:match("%s") then i = i + 1
      elseif c == "%" then while i <= n and ch(i) ~= "\n" do i = i + 1 end
      else break end
    end
  end
  local function value()
    local result = ""
    repeat
      skip()
      if ch(i) == "#" then i = i + 1; skip() end
      local c = ch(i)
      if c == "{" or c == '"' then
        local quoted = c == '"'
        i = i + 1
        local depth, part, closed = quoted and 0 or 1, {}, false
        while i <= n do
          local d = ch(i); i = i + 1
          if d == "\\" then part[#part + 1] = d .. ch(i); i = i + 1
          elseif quoted and d == '"' and depth == 0 then closed = true; break
          else
            if d == "{" then depth = depth + 1 end
            if d == "}" then depth = depth - 1; if not quoted and depth == 0 then closed = true; break end end
            part[#part + 1] = d
          end
        end
        if not closed then error("Unterminated field", 0) end
        result = result .. table.concat(part)
      else
        local start = i
        while i <= n and not ch(i):match("[%s,#})]") do i = i + 1 end
        if i == start then error("Missing field value", 0) end
        local word = text:sub(start, i - 1)
        result = result .. (strings[word:lower()] or word)
      end
      skip()
    until ch(i) ~= "#"
    return result
  end
  while i <= n do
    skip()
    if ch(i) ~= "@" then i = i + 1 else
      local start = i
      i = i + 1
      local kind = text:match("^%a+", i)
      if kind then
        i = i + #kind; skip()
        local open = ch(i); i = i + 1
        if open == "{" or open == "(" then
          local close = open == "{" and "}" or ")"
          kind = kind:lower()
          local ok, err = pcall(function()
            if kind == "comment" then
              local depth = 1
              while i <= n and depth > 0 do
                local c = ch(i); i = i + 1
                if c == "\\" then i = i + 1 elseif c == open then depth = depth + 1 elseif c == close then depth = depth - 1 end
              end
              return
            end
            if kind == "preamble" then
              value(); skip(); if ch(i) == "," then i = i + 1 end; skip()
              if ch(i) ~= close then error("Invalid preamble", 0) end
              i = i + 1
              return
            end
            skip()
            local key = ""
            if kind ~= "string" then
              local begin = i
              while i <= n and ch(i) ~= "," and ch(i) ~= close do i = i + 1 end
              key = text:sub(begin, i - 1):match("^%s*(.-)%s*$")
              if key == "" or key:find("%s") then error("Invalid entry key", 0) end
              if ch(i) == "," then i = i + 1 end
            end
            local fields, closed = {}, false
            while i <= n do
              skip()
              if ch(i) == close then i = i + 1; closed = true; break end
              if ch(i) == "," then i = i + 1 else
                local field = text:match("^[%w_%-]+", i)
                if not field then error("Invalid field name", 0) end
                i = i + #field; skip()
                if ch(i) ~= "=" then error("Missing =", 0) end
                i = i + 1
                fields[field:lower()] = value()
                skip()
                if ch(i) ~= "," and ch(i) ~= close then error("Missing field separator", 0) end
              end
            end
            if not closed then error("Unterminated entry", 0) end
            if kind == "string" then for k, v in pairs(fields) do strings[k] = v end
            else entries[#entries + 1] = { key = key, type = kind, fields = fields } end
          end)
          if not ok then
            warnings[#warnings + 1] = tostring(err)
            local nxt = text:find("\n@", start + 1, true)
            i = nxt and nxt + 1 or n + 1
          end
        end
      end
    end
  end
  return entries, warnings
end

-- Display form: braces and TeX commands removed (src/bibliography.js display).
local function display(s)
  s = s:gsub("[{}]", "")
  local out, i, n = {}, 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if c == "\\" then
      i = i + 1
      local letters = s:match("^%a+", i)
      if letters then i = i + #letters
      elseif i <= n then
        local b = s:byte(i)
        i = i + (b >= 0xF0 and 4 or b >= 0xE0 and 3 or b >= 0xC0 and 2 or 1)
      end
      while i <= n and s:sub(i, i):match("%s") do i = i + 1 end
    else out[#out + 1] = c; i = i + 1 end
  end
  return (table.concat(out):gsub("%s+", " "):match("^%s*(.-)%s*$"))
end

function V.venue_name(s) return display((s:gsub("\\&", "&"):gsub("~", " "))) end

function V.name_key(name)
  local k = utf8_lower(V.venue_name(name)):gsub("&", " and "):gsub("[^a-z0-9\128-\255]+", " ")
  k = k:match("^%s*(.-)%s*$")
  return (k:gsub("^the ", ""))
end

local function issns(s)
  local out = {}
  for a, b in (s or ""):gmatch("(%d%d%d%d)%-?(%d%d%d[%dXx])") do out[#out + 1] = a .. "-" .. b:upper() end
  return out
end

local function nonempty(s) return s ~= nil and s ~= "" end

local function venue_of(f)
  local journal = nonempty(f.journal) and f.journal or f.journaltitle
  if nonempty(journal) and V.venue_name(journal) ~= "" then return "journal", V.venue_name(journal), issns(f.issn) end
  if nonempty(f.booktitle) and V.venue_name(f.booktitle) ~= "" then return "proceedings", V.venue_name(f.booktitle), {} end
  local other = nonempty(f.publisher) and f.publisher or nonempty(f.institution) and f.institution
    or nonempty(f.organization) and f.organization or f.school or ""
  return "other", V.venue_name(other), {}
end

local function year_of(f)
  local y = (nonempty(f.year) and f.year or f.date or ""):match("%d%d%d%d")
  return y and tonumber(y)
end

V.GROUPS = { "journal", "proceedings", "other" }

-- cited: {keys = {...}, all = bool}; options: {target, aliases = {{alias, canonical}, ...}, year}
function V.summarise(entries, cited, options)
  options = options or {}
  local current = options.year or tonumber(os.date("%Y"))
  local aliases = {}
  for _, a in ipairs(options.aliases or {}) do
    if V.name_key(a[1]) ~= "" then aliases[V.name_key(a[1])] = V.venue_name(a[2]) end
  end
  local by_key, order, warnings = {}, {}, {}
  for _, e in ipairs(entries) do
    if by_key[e.key] then
      if not warnings["dup:" .. e.key] then
        warnings["dup:" .. e.key] = true
        warnings[#warnings + 1] = "Duplicate key " .. e.key .. " in the bibliography; the first entry is used."
      end
    else by_key[e.key] = e; order[#order + 1] = e.key end
  end
  local keys = cited.keys
  if cited.all then
    keys = {}
    local seen = {}
    for _, k in ipairs(order) do keys[#keys + 1] = k; seen[k] = true end
    for _, k in ipairs(cited.keys) do if not seen[k] then keys[#keys + 1] = k; seen[k] = true end end
  end
  local parent = {}
  local function find(t)
    if parent[t] == nil then parent[t] = t end
    if parent[t] == t then return t end
    local r = find(parent[t]); parent[t] = r; return r
  end
  local function union(a, b) local ra, rb = find(a), find(b); if ra ~= rb then parent[rb] = ra end end
  local missing, items = {}, {}
  for _, key in ipairs(keys) do
    local e = by_key[key]
    if not e then missing[#missing + 1] = key else
      local group, name, ids = venue_of(e.fields)
      local k, aliased = name ~= "" and V.name_key(name) or "", false
      if name == "" then name = NO_VENUE end
      if k ~= "" and aliases[k] then name = aliases[k]; k = V.name_key(name); aliased = true end
      local token = "n:" .. group .. ":" .. k
      find(token)
      if group == "journal" then for _, id in ipairs(ids) do union(token, "i:" .. id) end end
      items[#items + 1] = { name = name, aliased = aliased, group = group, token = token, issns = ids, year = year_of(e.fields) }
    end
  end
  local total, journal_total = #items, 0
  for _, it in ipairs(items) do if it.group == "journal" then journal_total = journal_total + 1 end end
  local rows, row_order = {}, {}
  for _, it in ipairs(items) do
    local root = find(it.token)
    local r = rows[root]
    if not r then
      r = { group = it.group, count = 0, recent = 0, forms = {}, form_order = {}, issns = {}, root = root }
      rows[root] = r; row_order[#row_order + 1] = root
    end
    r.count = r.count + 1
    if it.year then
      r.latest = math.max(r.latest or it.year, it.year)
      if it.year > current - RECENT_YEARS then r.recent = r.recent + 1 end
    end
    if it.aliased and not r.canonical then r.canonical = it.name end
    if not r.forms[it.name] then r.forms[it.name] = 0; r.form_order[#r.form_order + 1] = it.name end
    r.forms[it.name] = r.forms[it.name] + 1
    for _, id in ipairs(it.issns) do r.issns[id] = true end
  end
  local target_root
  if nonempty(options.target) then
    local tk = V.name_key(options.target)
    if aliases[tk] then tk = V.name_key(aliases[tk]) end
    if parent["n:journal:" .. tk] then target_root = find("n:journal:" .. tk) end
  end
  local groups = { journal = {}, proceedings = {}, other = {} }
  for _, root in ipairs(row_order) do
    local r = rows[root]
    local name = r.canonical
    if not name then
      local best = 0
      for _, form in ipairs(r.form_order) do if r.forms[form] > best then best = r.forms[form]; name = form end end
    end
    local forms = {}
    for _, form in ipairs(r.form_order) do if form ~= name then forms[#forms + 1] = form end end
    table.insert(groups[r.group], {
      group = r.group, name = name, count = r.count, latest = r.latest, recent = r.recent, forms = forms,
      share = r.count / total, journal_share = r.group == "journal" and r.count / journal_total or nil,
      target = root == target_root,
    })
  end
  for _, g in ipairs(V.GROUPS) do
    table.sort(groups[g], function(a, b)
      if a.count ~= b.count then return a.count > b.count end
      local na, nb = a.name == NO_VENUE, b.name == NO_VENUE
      if na ~= nb then return nb end
      local ka, kb = V.name_key(a.name), V.name_key(b.name)
      if ka ~= kb then return ka < kb end
      return a.name < b.name
    end)
  end
  local target
  if nonempty(options.target) then
    for _, r in ipairs(groups.journal) do
      if r.target then
        local rank = 1
        for _, o in ipairs(groups.journal) do if o.count > r.count then rank = rank + 1 end end
        target = { name = r.name, count = r.count, rank = rank, of = #groups.journal, recent = r.recent, journal_share = r.journal_share }
      end
    end
    target = target or { name = V.venue_name(options.target), count = 0, of = #groups.journal, recent = 0,
      journal_share = journal_total > 0 and 0 or nil }
  end
  return { groups = groups, total = total, journal_total = journal_total, missing = missing, warnings = warnings,
    target = target, year = current, recent_from = current - RECENT_YEARS + 1 }
end

-- Cited keys and bibliography files from a previous run: BibTeX/natbib .aux and biblatex .aux/.bcf.
local function add_keys(state, list)
  for key in (list .. ","):gmatch("([^,]*),") do
    key = key:match("^%s*(.-)%s*$")
    if key == "*" then state.all = true
    elseif key ~= "" and not state.seen[key] then state.seen[key] = true; state.keys[#state.keys + 1] = key end
  end
end

function V.read_aux(text, state, read_input)
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local list = line:match("^\\citation{(.*)}%s*$")
    if list then add_keys(state, list) end
    local abx = line:match("^\\abx@aux@cite{%d*}{(.*)}%s*$") or line:match("^\\abx@aux@cite{([^{}]*)}%s*$")
    if abx then add_keys(state, abx) end
    local data = line:match("^\\bibdata{(.*)}%s*$")
    if data then
      for name in (data .. ","):gmatch("([^,]*),") do
        name = name:match("^%s*(.-)%s*$")
        if name ~= "" then state.bibs[#state.bibs + 1] = name:match("%.bib$") and name or name .. ".bib" end
      end
    end
    local sub = line:match("^\\@input{(.*)}%s*$")
    if sub and read_input then read_input(sub) end
  end
  return state
end

function V.read_bcf(text, state)
  for key in text:gmatch("<bcf:citekey[^>]*>%s*(.-)%s*</bcf:citekey>") do add_keys(state, key) end
  for name in text:gmatch("<bcf:datasource[^>]*>%s*(.-)%s*</bcf:datasource>") do state.bibs[#state.bibs + 1] = name end
  return state
end

M.venues = V
local venue_state, venue_aliases = nil, {}

local function read_file(name)
  local f = io.open(name, "rb")
  if not f then return nil end
  local text = f:read("*a"); f:close()
  return text
end

local function output_path(name)
  local dir = os.getenv("TEXMF_OUTPUT_DIRECTORY")
  if dir and dir ~= "" then
    local p = dir .. "/" .. name
    if lfs.isfile(p) then return p end
  end
  return name
end

-- At begindocument/before, before LaTeX overwrites the .aux file of the previous run.
function M.collect_venues()
  local ok, err = pcall(function()
    local state = { keys = {}, seen = {}, bibs = {}, all = false, found = false }
    local visited = {}
    local function read_aux(name)
      local path = output_path(name)
      if visited[path] then return end
      visited[path] = true
      local text = read_file(path)
      if not text then return end
      state.found = true
      V.read_aux(text, state, read_aux)
    end
    read_aux(tex.jobname .. ".aux")
    local bcf = read_file(output_path(tex.jobname .. ".bcf"))
    if bcf then state.found = true; V.read_bcf(bcf, state) end
    venue_state = state
  end)
  if not ok then warn("cited venues: could not read the previous run (" .. tostring(err) .. ")") end
end

function M.venue_alias(alias, canonical) venue_aliases[#venue_aliases + 1] = { alias, canonical } end

-- Venue output names package-internal @ macros: read it with LaTeX's @-letter catcodes.
local function at(text)
  local cct = luatexbase.registernumber("catcodetable@atletter")
  if cct then tex.sprint(cct, text) else tex.sprint(text) end
end

local function venue_cell(text, bold)
  at("\\authorship@venuecell{" .. (bold and "\\textbf{" or ""))
  tex.sprint(-2, text)
  at((bold and "}" or "") .. "}")
end

function M.typeset_venues(target)
  if target == "" then target = M.venue_comment_target end
  local state = venue_state
  if not state or not state.found then
    at(excluded("\\textit{(Cited venues appear after the next run.)}"))
    return
  end
  local entries, missing_files, seen = {}, {}, {}
  for _, name in ipairs(state.bibs) do
    if not seen[name] then
      seen[name] = true
      local path = kpse.find_file(name, "bib") or (lfs.isfile(name) and name)
      local text = path and read_file(path)
      if text then
        local list, problems = V.parse_bib(text)
        for _, e in ipairs(list) do entries[#entries + 1] = e end
        for _, p in ipairs(problems) do warn("cited venues: " .. name .. ": " .. p) end
      else missing_files[#missing_files + 1] = name end
    end
  end
  for _, name in ipairs(missing_files) do warn("cited venues: bibliography file " .. name .. " not found") end
  local s = V.summarise(entries, state, { target = target, aliases = venue_aliases, year = tex.year })
  for _, w in ipairs(s.warnings) do warn("cited venues: " .. w) end
  if #s.missing > 0 then warn("cited venues: not in the bibliography: " .. table.concat(s.missing, ", ")) end
  at("\\par\\begingroup\\attribute" .. attr .. "=" .. EXCLUDED .. "\\relax\\authorship@venuestart")
  if s.target then
    local t = s.target
    at("\\authorship@venuetarget{")
    tex.sprint(-2, t.name)
    at(string.format("}{%s}{%d}{%s}{%d--%d}{%d}", t.rank and (t.rank .. "\\,/\\," .. t.of) or "--",
      t.count, t.journal_share and pct(t.count, s.journal_total) or "--", s.recent_from, s.year, t.recent))
  end
  local titles = { journal = "journals", proceedings = "proceedings", other = "otherworks" }
  for _, g in ipairs(V.GROUPS) do
    local rows = s.groups[g]
    if #rows > 0 then
      local works = 0
      for _, r in ipairs(rows) do works = works + r.count end
      local journal = g == "journal"
      at(string.format("\\authorship@venuegroup{%s}{%d}", label(titles[g]), works))
      at(journal and "\\authorship@venuealignj" or "\\authorship@venuealign")
      at("\\authorship@venuecell{\\textit{" .. label("venue") .. "}}&\\textit{" .. label("cited") .. "}&\\textit{" .. label("shareall") .. "}&")
      if journal then at("\\textit{" .. label("sharejournal") .. "}&") end
      at("\\textit{" .. label("latest") .. "}\\cr\\noalign{\\smallskip\\hrule\\smallskip}")
      for _, r in ipairs(rows) do
        if r.name == NO_VENUE then at("\\authorship@venuecell{" .. label("novenue") .. "}")
        else venue_cell(r.name, r.target) end
        at(string.format("&%d&%s&", r.count, pct(r.count, s.total)))
        if journal then at(pct(r.count, s.journal_total) .. "&") end
        at((r.latest and tostring(r.latest) or "--") .. "\\cr")
      end
      at("}")
    end
  end
  if s.total == 0 then at("\\par\\noindent\\textit{" .. label("noentries") .. "}\\par") end
  if #s.missing > 0 then
    at("\\par\\smallskip\\noindent " .. label("missing") .. ": ")
    tex.sprint(-2, table.concat(s.missing, ", "))
    at("\\par")
  end
  at("\\endgroup\\par")
end

----------------------------------------------------------------------
-- setup

-- One colour: hex ("#cc0d73"; TeX hands # over doubled, so every # is stripped) or three numbers 0-1.
local function parse_colour(text)
  local hex = text:gsub("#", ""):match("^%s*(%x%x%x%x%x%x)%s*$")
  if hex then
    return { tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255 }
  end
  local r, g, b = text:match("^%s*([%d.]+)[%s,]+([%d.]+)[%s,]+([%d.]+)%s*$")
  if r then return { tonumber(r), tonumber(g), tonumber(b) } end
  return nil
end

function M.set_citation_color(rgb)
  local c = parse_colour(rgb)
  if not c or not c[1] or not c[2] or not c[3]
      or c[1] < 0 or c[1] > 1 or c[2] < 0 or c[2] > 1 or c[3] < 0 or c[3] > 1 then
    warn("\\AuthorshipCitationColor: expected hex or three numbers between 0 and 1; keeping previous colour")
    return
  end
  citation_colour = c
end

function M.set_color(name, rgb)
  local c = parse_colour(rgb)
  if not c then
    warn("\\AuthorshipColor{" .. name .. "}: expected a hex colour (#cc0d73) or three numbers between 0 and 1, got '" .. rgb:gsub("##", "#") .. "'")
    return
  end
  overrides[name] = { solid = c }
end

-- \AuthorshipGradient{name}{stop, stop, ...}: two or more colours, separated by commas,
-- or by semicolons when the colours are written as numbers with commas in them.
function M.set_gradient(name, list)
  local sep = list:find(";") and ";" or ","
  local stops = {}
  for part in (list .. sep):gmatch("(.-)" .. sep) do
    if part:match("%S") then
      local c = parse_colour(part)
      if not c then
        warn("\\AuthorshipGradient{" .. name .. "}: could not read the colour '" .. part:gsub("##", "#") .. "'")
        return
      end
      stops[#stops + 1] = c
    end
  end
  if #stops < 2 then
    warn("\\AuthorshipGradient{" .. name .. "}: needs at least two colours")
    return
  end
  overrides[name] = { stops = stops }
end

function M.init(attribute_number, use_gradient)
  attr = attribute_number
  gradient = use_gradient
  luatexbase.add_to_callback("process_input_buffer", rewrite_line, "authorship.markers")
  luatexbase.add_to_callback("pre_shipout_filter", function(head) return process(head) end, "authorship.colour")
end

M.rewrite_line = rewrite_line  -- exposed for testing
return M
