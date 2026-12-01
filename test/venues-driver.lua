-- texlua driver for test/venues.test.js: runs the venue code of latex/authorship.lua outside
-- a TeX run (node library stubbed) and prints one tab-separated line per result.
--   texlua venues-driver.lua summary <authorship.lua> <bib> <keys,comma> <all 0|1> <target> <alias=>canonical;;...> <year>
--   texlua venues-driver.lua aux <authorship.lua> <file.aux> [<file.bcf>]
node = setmetatable({}, { __index = function() return function() return 0 end end })
local mode, lib = arg[1], arg[2]
local M = dofile(lib)
local V = M.venues
local function read(p) local f = assert(io.open(p, "rb")); local t = f:read("*a"); f:close(); return t end
local function out(...) print(table.concat({ ... }, "\t")) end
if mode == "summary" then
  local entries = V.parse_bib(read(arg[3]))
  local keys = {}
  for k in arg[4]:gmatch("[^,]+") do keys[#keys + 1] = k end
  local aliases = {}
  for a, c in (arg[7] .. ";;"):gmatch("(.-)=>(.-);;") do aliases[#aliases + 1] = { a, c } end
  local s = V.summarise(entries, { keys = keys, all = arg[5] == "1" }, { target = arg[6], aliases = aliases, year = tonumber(arg[8]) })
  out("total", s.total, s.journal_total)
  out("missing", table.concat(s.missing, ","))
  for _, g in ipairs(V.GROUPS) do
    for _, r in ipairs(s.groups[g]) do
      out("row", g, r.name, r.count, r.latest or "", r.recent, r.target and 1 or 0, table.concat(r.forms, ";"))
    end
  end
  if s.target then out("target", s.target.name, s.target.count, s.target.rank or "", s.target.of, s.target.recent) end
elseif mode == "aux" then
  local state = { keys = {}, seen = {}, bibs = {}, all = false }
  V.read_aux(read(arg[3]), state, function(name) out("input", name) end)
  if arg[4] then V.read_bcf(read(arg[4]), state) end
  out("keys", table.concat(state.keys, ","))
  out("bibs", table.concat(state.bibs, ","))
  out("all", state.all and 1 or 0)
end
