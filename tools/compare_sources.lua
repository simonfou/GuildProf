-- Compares two generated Sources.lua files and tells what the new one
-- loses, changes and gains.
--
--   lua-5.1 tools/compare_sources.lua <old Sources.lua> <new Sources.lua>
--
-- Exits with 1 when the new file loses anything the old one had (an entry,
-- a vendor, a creature, a quest, a level range), so a regeneration can be
-- checked before its result replaces the file in place. Changes and gains
-- are counted and printed, not refused.

local function load(path)
	local ns = {}
	assert(loadfile(path))("GuildProf", ns)
	return assert(ns.RecipeSources, path .. ": no RecipeSources")
end

if not (arg[1] and arg[2]) then
	io.stderr:write("usage: lua-5.1 tools/compare_sources.lua <old Sources.lua> <new Sources.lua>\n")
	os.exit(2)
end
local old, new = load(arg[1]), load(arg[2])

local counts, examples = {}, {}
local function count(what, example)
	counts[what] = (counts[what] or 0) + 1
	if example and #examples < 12 then
		examples[#examples + 1] = what .. ": " .. example
	end
end

local function byID(rows)
	local t = {}
	for _, row in ipairs(type(rows) == "table" and rows or {}) do
		t[row[1]] = row
	end
	return t
end

local function flat(v)
	if type(v) ~= "table" then
		return v
	end
	local parts = {}
	for i = 1, #v do
		parts[i] = tostring(v[i])
	end
	return table.concat(parts, ":")
end

-- The text that identifies a row of the lists without an id: its name.
local function label(row)
	if type(row) ~= "table" then
		return row
	end
	return row[#row == 3 and 2 or 1]
end

local VENDOR_FIELDS = { "id", "name", "place", "side", "limited stock", "reputation", "note", "not confirmed" }

for item, o in pairs(old) do
	local n = new[item]
	if not n then
		count("LOST entry", tostring(item))
	else
		local vendors = byID(n.v)
		for _, row in ipairs(o.v or {}) do
			local match = vendors[row[1]]
			if not match then
				count("LOST vendor", item .. " " .. tostring(row[2]))
			else
				for i = 2, #VENDOR_FIELDS do
					if flat(row[i]) ~= flat(match[i]) then
						count("changed vendor " .. VENDOR_FIELDS[i], item .. " " .. tostring(row[2]))
					end
				end
			end
		end
		if #(n.v or {}) > #(o.v or {}) then
			count("entries with more vendors")
		end

		local creatures = byID(n.d)
		for _, row in ipairs(o.d or {}) do
			if not creatures[row[1]] then
				count("LOST creature", item .. " " .. tostring(row[2]))
			end
		end
		if o.d and n.d and #n.d > #o.d then
			count("entries with a longer creature list")
		elseif not o.d and n.d then
			count("entries that gain a creature list")
		end
		if o.n and n.n ~= o.n then
			count("changed creature count", ("%d: %s -> %s"):format(item, tostring(o.n), tostring(n.n)))
		end

		if o.w and not n.w then
			if o.w == true and n.d then
				count("various creatures replaced by names")
			else
				count("LOST world drop", tostring(item))
			end
		elseif type(o.w) == "table" and flat(o.w) ~= flat(n.w) then
			count("changed level range", tostring(item))
		end

		for _, key in ipairs({ "p", "q", "o", "f" }) do
			local have = {}
			for _, row in ipairs(n[key] or {}) do
				have[label(row)] = true
			end
			for _, row in ipairs(o[key] or {}) do
				if not have[label(row)] then
					count("LOST " .. key .. " row", item .. " " .. tostring(label(row)))
				end
			end
			if #(n[key] or {}) > #(o[key] or {}) then
				count("entries with more " .. key)
			end
		end

		if o.t ~= nil and n.t == nil then
			count("LOST trainer", tostring(item))
		elseif type(o.t) ~= "table" and o.t ~= n.t then
			count("changed trainer", tostring(item))
		end
		if o.s ~= n.s then
			count("changed origin", tostring(item))
		end
		if o.u ~= n.u then
			count("changed confirmation", tostring(item))
		end
	end
end

local total, before = 0, 0
for item, n in pairs(new) do
	total = total + 1
	if not old[item] then
		count("new entries, origin " .. tostring(n.s or 1))
	end
end
for _ in pairs(old) do
	before = before + 1
end

print(("entries: %d before, %d after"):format(before, total))
local keys, lost = {}, 0
for what, n in pairs(counts) do
	keys[#keys + 1] = what
	if what:find("^LOST") then
		lost = lost + n
	end
end
table.sort(keys)
for _, what in ipairs(keys) do
	print(("%6d  %s"):format(counts[what], what))
end
for _, example in ipairs(examples) do
	print("  " .. example)
end
print(lost == 0 and "nothing lost" or lost .. " lost")
os.exit(lost == 0 and 0 or 1)
