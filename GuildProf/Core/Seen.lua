local _, ns = ...

-- Pure Lua 5.1: the vendors seen in game, shared within the guild. One
-- record per character: the vendors its account found selling recipe
-- items. A replicated table like the profession records (same interface,
-- synced the same way). What the records say is also kept in one set for
-- the guild, which outlives the record of a member who leaves.
--
-- A record's data is a list of vendors joined by ";", each
--   <npc>,<map>,<items>,<limited>,<name>
-- with the NPC ID and the UI map ID (0: not known) in base 36, the recipe
-- items on sale and those of them in limited stock as EncodeIDs strings,
-- and the vendor's name last: it may hold commas, never ";" or "|".
--
-- SavedVariables layout:
--   GuildProfDB.guilds[guildKey].seen[owner] = { rev = n, data = "<vendors>" }
--   GuildProfDB.guilds[guildKey].known[itemID][npcID] = { name, map, limited }

local Codec = ns.Codec

local MAX_VENDORS = 300 -- vendors in one record
local MAX_ITEMS = 200   -- recipe items of one vendor
local MAX_NAME = 60     -- bytes of a vendor's name
local MAX_BYTES = 8192  -- a whole record

-- A name as the wire carries it: no separator, no escape sequence of the
-- client's text ("|"), no control character, cut at a UTF-8 boundary.
local function cleanName(name)
	if type(name) ~= "string" then
		return ""
	end
	name = name:gsub("[|;%c]", "")
	if #name > MAX_NAME then
		local cut = MAX_NAME
		while cut > 0 and name:byte(cut + 1) >= 0x80 and name:byte(cut + 1) < 0xC0 do
			cut = cut - 1
		end
		name = name:sub(1, cut)
	end
	return name
end

-- The vendors of a record, or nil when the string is malformed:
--   { { npc = n, map = n or nil, name = s or nil, items = { id, ... },
--       limited = { [id] = true } }, ... }
local function decode(data)
	if type(data) ~= "string" or #data > MAX_BYTES then
		return nil
	end
	local vendors = {}
	if data == "" then
		return vendors
	end
	for chunk in (data .. ";"):gmatch("([^;]*);") do
		local npc, map, items, limited, name = chunk:match("^([0-9a-z]+),([0-9a-z]+),([^,]*),([^,]*),(.*)$")
		npc, map = npc and Codec.FromB36(npc), map and Codec.FromB36(map)
		items = items and Codec.DecodeIDs(items)
		limited = limited and Codec.DecodeIDs(limited)
		if not npc or not map or not items or not limited or npc == 0 or #items == 0 or #items > MAX_ITEMS
			or #limited > #items or #name > MAX_NAME or name:find("[|%c]") or #vendors >= MAX_VENDORS then
			return nil
		end
		local set = {}
		for _, id in ipairs(limited) do
			set[id] = true
		end
		vendors[#vendors + 1] = { npc = npc, map = map > 0 and map or nil, name = name ~= "" and name or nil,
			items = items, limited = set }
	end
	return vendors
end

local Seen = ns.Store.New("seen", function(data) return decode(data) ~= nil end)
ns.Seen = Seen
Seen.Decode = decode

-- The record data of an account's own sightings, as Game/Merchant.lua
-- keeps them: seen[itemID][npcID] = { name, map, limited }. Vendors and
-- items beyond the limits are left out, the lowest IDs kept.
function Seen.Encode(seen)
	local byNpc, npcs = {}, {}
	for item, vendors in pairs(seen or {}) do
		if type(item) == "number" and type(vendors) == "table" then
			for npc, s in pairs(vendors) do
				if type(npc) == "number" and npc > 0 and type(s) == "table" then
					local v = byNpc[npc]
					if not v then
						v = { items = {}, limited = {}, at = 0 }
						byNpc[npc] = v
						npcs[#npcs + 1] = npc
					end
					v.items[#v.items + 1] = item
					if s.limited then
						v.limited[#v.limited + 1] = item
					end
					-- Name and map of the latest visit.
					if (s.at or 0) >= v.at then
						v.at = s.at or 0
						v.name, v.map = s.name, s.map
					end
				end
			end
		end
	end
	table.sort(npcs)
	local parts, size = {}, 0
	for _, npc in ipairs(npcs) do
		local v = byNpc[npc]
		table.sort(v.items)
		local kept, limited = {}, {}
		for i = 1, math.min(#v.items, MAX_ITEMS) do
			kept[i] = v.items[i]
		end
		local last = kept[#kept]
		for _, id in ipairs(v.limited) do
			if id <= last then
				limited[#limited + 1] = id
			end
		end
		local map = type(v.map) == "number" and v.map > 0 and v.map or 0
		local chunk = Codec.ToB36(npc) .. "," .. Codec.ToB36(map) .. "," .. Codec.EncodeIDs(kept) .. ","
			.. Codec.EncodeIDs(limited) .. "," .. cleanName(v.name)
		if #parts >= MAX_VENDORS or size + #chunk + 1 > MAX_BYTES then
			break
		end
		parts[#parts + 1] = chunk
		size = size + #chunk + 1
	end
	return table.concat(parts, ";")
end

local known -- the guild's set, or nil
local mains -- recipe item -> true, for the items the data lists

local function isRecipeItem(item)
	if not mains then
		mains = {}
		for _, main in pairs(ns.RecipeItems or {}) do
			mains[main] = true
		end
	end
	return mains[item] == true
end

-- Adds what a character's record says to the guild's set. Items this
-- copy's data does not list are left out; the record itself stays whole.
function Seen.Fold(owner)
	local r = known and Seen.Get(owner)
	for _, v in ipairs(r and decode(r.data) or {}) do
		for _, item in ipairs(v.items) do
			if isRecipeItem(item) then
				known[item] = known[item] or {}
				local k = known[item][v.npc] or {}
				k.name = v.name or k.name
				k.map = v.map or k.map
				k.limited = v.limited[item] or nil
				known[item][v.npc] = k
			end
		end
	end
end

local bind, unbind = Seen.Bind, Seen.Unbind

function Seen.Bind(db, guildKey)
	bind(db, guildKey)
	local g = db.guilds[guildKey]
	if type(g.known) ~= "table" then
		g.known = {}
	end
	-- Drop anything the window could not show.
	for item, vendors in pairs(g.known) do
		if type(item) ~= "number" or type(vendors) ~= "table" then
			g.known[item] = nil
		else
			for npc, k in pairs(vendors) do
				if type(npc) ~= "number" or type(k) ~= "table" or (k.name ~= nil and type(k.name) ~= "string")
					or (k.map ~= nil and type(k.map) ~= "number") then
					vendors[npc] = nil
				end
			end
		end
	end
	known = g.known
	for _, owner in ipairs(Seen.Owners()) do
		Seen.Fold(owner)
	end
end

function Seen.Unbind()
	unbind()
	known = nil
end

-- The vendors the guild saw selling a recipe item:
-- { [npcID] = { name, map, limited } }, or nil.
function Seen.Known(item)
	return known and known[item] or nil
end

-- How many (item, vendor) pairs the guild's set holds.
function Seen.Count()
	local n = 0
	for _, vendors in pairs(known or {}) do
		for _ in pairs(vendors) do
			n = n + 1
		end
	end
	return n
end
