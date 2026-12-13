local _, ns = ...

-- Pure Lua 5.1: the wishlists of guild members, one per character: the
-- recipes it marked as wanted. A replicated table like the profession
-- records (same interface, synced the same way); a record's data is an
-- EncodeIDs string, and an empty one is kept: that is how a list is
-- cleared everywhere.
--
-- SavedVariables layout:
--   GuildProfDB.guilds[guildKey].wishes[owner] = { rev = n, data = "<EncodeIDs>" }
--
-- Sample lists (Wish.Sample) are kept in memory only, never synced, and
-- shown instead of the saved list of the same character.

local Codec = ns.Codec

local MAX = 100 -- recipes in one list

local function decode(data)
	local list = type(data) == "string" and Codec.DecodeIDs(data) or nil
	if list and #list <= MAX then
		return list
	end
end

local Wish = ns.Store.New("wishes", function(data) return decode(data) ~= nil end)
ns.Wish = Wish
Wish.MAX = MAX

local samples = {} -- owner -> { rev = n, data = string }
local sampling     -- true while Put writes a sample
local wanters      -- recipeID -> sorted owners, rebuilt lazily

-- Every change goes through one of these: the lookup is rebuilt after it.
for _, name in ipairs({ "Bind", "Unbind", "Remove", "Rename" }) do
	local inner = Wish[name]
	Wish[name] = function(...)
		wanters = nil
		return inner(...)
	end
end

local put = Wish.Put
function Wish.Put(owner, rev, data)
	wanters = nil
	if not sampling then
		return put(owner, rev, data)
	end
	if type(owner) ~= "string" or owner == "" or type(rev) ~= "number" or not decode(data) then
		return false
	end
	local cur = samples[owner]
	if cur and cur.rev >= rev then
		return false
	end
	samples[owner] = { rev = rev, data = data }
	return true
end

local function build()
	wanters = {}
	local shown = {}
	for _, owner in ipairs(Wish.Owners()) do shown[owner] = Wish.Get(owner) end
	for owner, w in pairs(samples) do shown[owner] = w end
	for owner, w in pairs(shown) do
		for _, id in ipairs(decode(w.data) or {}) do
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

function Wish.Sampled(owner)
	return samples[owner]
end

function Wish.HasSamples()
	return next(samples) ~= nil
end

function Wish.ClearSamples()
	samples, wanters = {}, nil
end
