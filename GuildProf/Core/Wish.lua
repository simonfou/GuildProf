local _, ns = ...

-- Pure Lua 5.1: the wishlists of guild members, one per character: the
-- recipes it marked as wanted. A list belongs to the character that sent
-- it and is versioned by `rev`; a higher rev wins, an empty list included
-- (that is how a list is cleared).
--
-- SavedVariables layout, per guild like the records:
--   GuildProfDB.guilds[guildKey].wishes[owner] = { rev = n, ids = "<EncodeIDs>" }
--
-- Sample lists (Wish.Sample) are kept in memory only and shown instead of
-- the saved list of the same character.

local Codec = ns.Codec
local Wish = {}
ns.Wish = Wish

Wish.MAX = 100 -- recipes in one list

local saved        -- wishes table of the bound guild, or nil
local samples = {} -- owner -> list
local sampling     -- true while Put writes a sample
local wanters      -- recipeID -> sorted owners, rebuilt lazily

local function decode(ids)
	local list = type(ids) == "string" and Codec.DecodeIDs(ids) or nil
	if list and #list <= Wish.MAX then
		return list
	end
end

function Wish.Bind(db, guildKey)
	db.guilds = db.guilds or {}
	local g = db.guilds[guildKey]
	if type(g) ~= "table" then
		g = {}
		db.guilds[guildKey] = g
	end
	if type(g.wishes) ~= "table" then
		g.wishes = {}
	end
	-- Drop anything that would not survive the protocol.
	for owner, w in pairs(g.wishes) do
		if type(owner) ~= "string" or type(w) ~= "table" or type(w.rev) ~= "number" or not decode(w.ids) then
			g.wishes[owner] = nil
		end
	end
	saved = g.wishes
	wanters = nil
end

function Wish.Unbind()
	saved, wanters = nil, nil
end

-- Accepts the list when it is new or newer. Returns true when it changed.
function Wish.Put(owner, rev, ids)
	local t = sampling and samples or saved
	if not t or type(owner) ~= "string" or owner == "" or type(rev) ~= "number" then
		return false
	end
	local cur = t[owner]
	if cur and cur.rev >= rev then
		return false
	end
	if not decode(ids) then
		return false
	end
	t[owner] = { rev = rev, ids = ids }
	wanters = nil
	return true
end

function Wish.Get(owner)
	return samples[owner] or (saved and saved[owner]) or nil
end

function Wish.Remove(owner)
	if saved and saved[owner] then
		saved[owner] = nil
		wanters = nil
	end
end

-- Characters with a saved list, sorted.
function Wish.Owners()
	local list = {}
	for owner in pairs(saved or {}) do
		list[#list + 1] = owner
	end
	table.sort(list)
	return list
end

local function build()
	wanters = {}
	local owners = {}
	for owner in pairs(saved or {}) do owners[owner] = true end
	for owner in pairs(samples) do owners[owner] = true end
	for owner in pairs(owners) do
		for _, id in ipairs(decode(Wish.Get(owner).ids) or {}) do
			local l = wanters[id] or {}
			l[#l + 1] = owner
			wanters[id] = l
		end
	end
	for _, l in pairs(wanters) do
		table.sort(l)
	end
end

-- Sorted owners whose list holds the recipe.
function Wish.Wanters(id)
	if not wanters then
		build()
	end
	return wanters[id] or {}
end

-- recipeID -> sorted owners, for every recipe on a list.
function Wish.All()
	if not wanters then
		build()
	end
	return wanters
end

-- Runs fn with Put writing samples instead of the saved lists.
function Wish.Sample(fn)
	sampling = true
	local ok, err = pcall(fn)
	sampling = false
	if not ok then
		error(err, 0)
	end
end

function Wish.HasSamples()
	return next(samples) ~= nil
end

function Wish.ClearSamples()
	samples, wanters = {}, nil
end
