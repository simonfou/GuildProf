local _, ns = ...

-- Pure Lua 5.1: the wishlists of guild members, one per character: the
-- recipes it marked as wanted. A replicated table like the profession
-- records (same interface, synced the same way); a record's data is an
-- EncodeIDs string, and an empty one is kept: that is how a list is
-- cleared everywhere.
--
-- SavedVariables layout:
--   GuildProfDB.guilds[guildKey].wishes[owner] = { rev = n, data = "<EncodeIDs>" }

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

local wanters -- recipeID -> sorted owners, rebuilt lazily

-- Every change goes through one of these: the lookup is rebuilt after it.
for _, name in ipairs({ "Bind", "Unbind", "Put", "Remove", "Rename" }) do
	local inner = Wish[name]
	Wish[name] = function(...)
		wanters = nil
		return inner(...)
	end
end

local function build()
	wanters = {}
	for _, owner in ipairs(Wish.Owners()) do
		for _, id in ipairs(decode(Wish.Get(owner).data) or {}) do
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
