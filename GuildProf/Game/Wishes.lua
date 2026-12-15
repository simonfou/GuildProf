local _, ns = ...

-- The player's own wishlist: recipes no guild member knows that this
-- character would learn. It is the character's record in the wishlist
-- table, so the guild sees it. A wish only counts while nobody in the
-- guild knows the recipe: once a member does, it leaves the player's list
-- and other members' wishes for it are no longer shown.
-- The tooltip of an item that teaches a wished recipe names who wishes
-- it, and so does a chat line when such an item comes up for a loot roll.

local Codec, Wish, Index = ns.Codec, ns.Wish, ns.Index
local Wishes = {}
ns.Wishes = Wishes

local L = {
	FULL = "The wishlist holds %s recipes at most.",
	LEARNED = "%s is now known in the guild: removed from your wishlist.",
	WANTED = "GuildProf wishlist: %s",
	ROLL = "%s is on the wishlist of %s.",
	YOU = "you",
}
Wishes.L = L

-- Item IDs and links can be secret values: those are left alone.
local function plain(v)
	if issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

local cachedFor, set = nil, {}

-- The player's wished recipes, as a set.
function Wishes.Mine()
	local w = ns.me and Wish.Get(ns.me) or nil
	if w ~= cachedFor then
		cachedFor, set = w, {}
		for _, id in ipairs(w and Codec.DecodeIDs(w.data) or {}) do
			set[id] = true
		end
	end
	return set
end

function Wishes.Has(id)
	return Wishes.Mine()[id] == true
end

-- Whether a recipe can be wished: no guild member knows it.
function Wishes.Open(id)
	return #Index.Crafters(id) == 0
end

-- Every wished recipe nobody knows yet, the player's or another member's,
-- as a set.
function Wishes.All()
	local open = {}
	for id in pairs(Wish.All()) do
		if Wishes.Open(id) then
			open[id] = true
		end
	end
	return open
end

function Wishes.Toggle(id)
	local list, had = {}, false
	for wished in pairs(Wishes.Mine()) do
		if wished == id then
			had = true
		else
			list[#list + 1] = wished
		end
	end
	if not had then
		if #list >= Wish.MAX then
			ns.Print(L.FULL:format(Wish.MAX))
			return
		end
		list[#list + 1] = id
	end
	ns.Sync.SetWish(list)
end

-- Takes the recipes a guild member now knows off the player's list.
function Wishes.Prune()
	local list, learned = {}, {}
	for id in pairs(Wishes.Mine()) do
		if not Wishes.Open(id) then
			learned[#learned + 1] = id
		else
			list[#list + 1] = id
		end
	end
	if #learned == 0 then
		return
	end
	ns.Sync.SetWish(list)
	table.sort(learned)
	for _, id in ipairs(learned) do
		ns.Print(L.LEARNED:format(C_Spell.GetSpellName(id) or ("#" .. id)))
	end
end

-- Whether the player wishes the recipe, and the other members who do;
-- nobody once a member knows it.
function Wishes.WantedBy(id)
	local others = {}
	if not Wishes.Open(id) then
		return false, others
	end
	for _, owner in ipairs(Wish.Wanters(id)) do
		if owner ~= ns.me then
			others[#others + 1] = owner
		end
	end
	return Wishes.Has(id), others
end

-- item -> the recipe it teaches
local byItem
function Wishes.RecipeOfItem(item)
	if not byItem then
		byItem = {}
		for id, main in pairs(ns.RecipeItems or {}) do
			byItem[main] = id
		end
		for alt, main in pairs(ns.RecipeItemAlts or {}) do
			byItem[alt] = byItem[main]
		end
	end
	return byItem[item]
end

-- "you, Name, Name" for an item that teaches a wished recipe, else nil.
local function wishers(item)
	local id = type(item) == "number" and Wishes.RecipeOfItem(item)
	if not id then
		return nil
	end
	local own, others = Wishes.WantedBy(id)
	if own then
		table.insert(others, 1, L.YOU)
	end
	return #others > 0 and table.concat(others, ", ") or nil
end

local STAR = "|A:auctionhouse-icon-favorite:14:14|a "

local function onItemTooltip(tooltip, data)
	if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then
		return
	end
	local who = wishers(data and plain(data.id))
	if who then
		-- Set apart from the lines above, with the window's star, in a
		-- colour no item tooltip uses.
		tooltip:AddLine(" ")
		tooltip:AddLine(STAR .. L.WANTED:format(who), 1, 0.55, 0.1, true)
	end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
	TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, onItemTooltip)
end

-- A loot roll starts: one chat line when the item teaches a wished recipe.
function Wishes.OnRoll(rollID)
	local link = GetLootRollItemLink and plain(GetLootRollItemLink(rollID))
	if type(link) ~= "string" then
		return
	end
	local who = wishers(tonumber(link:match("item:(%d+)")))
	if who then
		ns.Print(L.ROLL:format(link, who))
	end
end
