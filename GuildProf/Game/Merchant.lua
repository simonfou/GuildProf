local _, ns = ...

-- Learns where recipe items are sold: every merchant window is read, and a
-- recipe item on sale is kept with its vendor in the account's saved data
-- (GuildProfDB.seen). Nothing is removed: a limited item that is sold out
-- is simply absent from the window.
--   seen[recipeItemID][npcID] = { name, map (UI map ID), limited, at }
-- What the account saw is shared with the guild as the character's record
-- of Core/Seen.lua.
-- A recipe on the player's wishlist that the merchant sells is announced in
-- chat, once per vendor and session.

local Merchant = {}
ns.Merchant = Merchant

-- Unit names and GUIDs can be secret values: those are left alone.
local function plain(v)
	if issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

-- item -> the recipe item the data lists for its recipe
local listed
local function recipeItem(item)
	if not listed then
		listed = {}
		for _, main in pairs(ns.RecipeItems or {}) do
			listed[main] = main
		end
		for alt, main in pairs(ns.RecipeItemAlts or {}) do
			listed[alt] = main
		end
	end
	return listed[item]
end

function Merchant.IsRecipeItem(item)
	return recipeItem(item) ~= nil
end

Merchant.L = {
	WISHED = "%s sells %s, on your wishlist.",
}

local function wished(main)
	local id = ns.Wishes.RecipeOfItem(main)
	return id ~= nil and ns.Wishes.Has(id)
end

local told = {}  -- "npcID:itemID" -> true once announced

-- Hands the account's sightings to the sync; nothing is sent unless they
-- changed.
function Merchant.Share()
	if ns.db and ns.db.seen and next(ns.db.seen) then
		ns.Sync.SetSeen(ns.Seen.Encode(ns.db.seen))
	end
end

-- Reads the open merchant window. Returns how many recipe items it holds.
function Merchant.Scan()
	local db = ns.db
	if not db or not GetMerchantNumItems or not GetMerchantItemID then
		return 0
	end
	local guid = plain(UnitGUID("npc"))
	local npc = type(guid) == "string" and tonumber(guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
	if not npc then
		return 0
	end
	local name = plain(UnitName("npc"))
	local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player") or nil
	local found = 0
	for i = 1, GetMerchantNumItems() do
		local main = recipeItem(GetMerchantItemID(i))
		if main then
			local info = C_MerchantFrame and C_MerchantFrame.GetItemInfo and C_MerchantFrame.GetItemInfo(i)
			local stock = info and info.numAvailable
			db.seen = db.seen or {}
			db.seen[main] = db.seen[main] or {}
			db.seen[main][npc] = {
				name = type(name) == "string" and name or nil,
				map = map,
				limited = type(stock) == "number" and stock >= 0 or nil,
				at = time(),
			}
			found = found + 1
			if wished(main) and not told[npc .. ":" .. main] then
				told[npc .. ":" .. main] = true
				local link = GetMerchantItemLink and GetMerchantItemLink(i)
				ns.Print(Merchant.L.WISHED:format(type(name) == "string" and name or "?", link or ("item " .. main)))
			end
		end
	end
	if found > 0 then
		Merchant.Share()
	end
	if db.diag then
		db.diag.merchant = ("npc %d %s: %d recipe items of %d"):format(npc, tostring(name), found, GetMerchantNumItems())
	end
	return found
end
