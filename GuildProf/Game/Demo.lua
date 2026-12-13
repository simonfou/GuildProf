local _, ns = ...

-- /gp demo: sample wishlists under the names of a few guild members, to
-- see the guild's wishlists without any member sending one. Each sample
-- enters as the member's own guild-channel message would (reassembly, the
-- sync handler), but is kept in memory only, and nothing is sent. The
-- command again, or a reload, removes the samples.

local Codec, Comm, Store, Wish = ns.Codec, ns.Comm, ns.Store, ns.Wish
local Demo = {}
ns.Demo = Demo

Demo.L = {
	ON = "demo on: sample wishlists for %s. Nothing is sent or saved; /gp demo again, or /reload, removes them.",
	OFF = "demo off: sample wishlists removed.",
	NOBODY = "demo: no other member's record yet, so no name to show a wishlist under.",
}

local MEMBERS, PICKS = 4, 6

-- The k-th of n entries spread evenly over a sorted list.
local function pick(list, k, n)
	return list[math.floor((k - 0.5) * #list / n) + 1]
end

-- Recipes a member can craft, and recipes an item teaches that nobody knows.
local function pools()
	local known, unknown = {}, {}
	for _, sl in ipairs(ns.CRAFTING) do
		for _, id in ipairs(ns.Index.Recipes(sl)) do
			if ns.Recipes[id] then
				known[#known + 1] = id
			end
		end
	end
	for id in pairs(ns.RecipeItems or {}) do
		local data = ns.Recipes[id]
		if data and ns.IsTracked(data[1]) and #ns.Index.Crafters(id) == 0 then
			unknown[#unknown + 1] = id
		end
	end
	table.sort(known)
	table.sort(unknown)
	return known, unknown
end

local function receive(sender, rev, ids)
	local body = "r" .. sender .. "\t" .. Codec.ToB36(rev) .. "\t" .. Codec.EncodeIDs(ids)
	for _, text in ipairs(Comm.Frame(body)) do
		Comm.OnMessage(Comm.PREFIX, text, "GUILD", sender)
	end
end

function Demo.Toggle()
	if Wish.HasSamples() then
		Wish.ClearSamples()
		return Demo.L.OFF
	end
	local others = {}
	for _, owner in ipairs(Store.Owners()) do
		if owner ~= ns.me and not ns.Roster.Former(owner) then
			others[#others + 1] = owner
		end
	end
	if #others == 0 then
		return Demo.L.NOBODY
	end
	local members = {}
	for k = 1, math.min(MEMBERS, #others) do
		members[k] = pick(others, k, math.min(MEMBERS, #others))
	end
	local known, unknown = pools()
	local function K(k) return pick(known, k, PICKS) end
	local function U(k) return pick(unknown, k, PICKS) end
	local own = {}
	for id in pairs(ns.db.wish or {}) do own[#own + 1] = id end
	table.sort(own)
	local shared = U(6) or K(6)
	-- One recipe wanted by two members, one the player wants too, known and
	-- unknown recipes, and a list its owner emptied afterwards.
	local lists = {
		{ { K(1), K(2), U(1), shared } },
		{ { shared, U(2), K(3) } },
		{ { K(4), U(3), U(4), own[1] } },
		{ { K(5), U(5) }, {} },
	}
	-- Hearing a member on the guild channel changes what the session
	-- accepts from them: a sample must not.
	local heard = ns.Sync.heard
	local before = {}
	for _, m in ipairs(members) do before[m] = heard[m] end
	Wish.Sample(function()
		for i, m in ipairs(members) do
			for rev, list in ipairs(lists[i]) do
				local ids = {}
				for j = 1, 4 do
					if list[j] then ids[#ids + 1] = list[j] end
				end
				receive(m, rev, ids)
			end
		end
	end)
	for _, m in ipairs(members) do heard[m] = before[m] end
	return Demo.L.ON:format(table.concat(members, ", "))
end
