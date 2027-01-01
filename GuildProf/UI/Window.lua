local _, ns = ...

-- Main window, three columns:
--   professions | members, then recipes someone in the guild knows | detail
-- The middle column opens with the guild members who have the profession
-- (skill and recipe count); clicking one filters the recipes to theirs.
-- The recipes follow, grouped by category in the profession window's
-- order; a category header folds its recipes.
-- Hovering a recipe or reagent shows its item tooltip; clicking a recipe
-- shows its reagents and who can craft it; clicking a crafter whispers them;
-- shift-click links the item in chat.
-- Work order: a box per reagent says whether the player sends it (checked
-- by default when the bags hold enough); the mail icon of a crafter row
-- prepares a mail to that crafter with the checked reagents.
-- The window also opens from a tab on the guild frame, over its content.

local Index = ns.Index
local UI = {}
ns.UI = UI

local L = {
	TITLE = "GuildProf",
	SEARCH = "Search recipes",
	REAGENTS = "Reagents",
	CRAFTERS = "Can craft it",
	NOBODY = "Nobody in the guild",
	PICK = "Pick a recipe",
	REQUIRES = "Requires %s (%s)",
	MORE = "+%s more",
	NO_GUILD = "Not in a guild",
	CRAFTER_HINT = "Click to whisper",
	SHIFT_HINT = "Shift-click: link in chat, or search the auction house",
	SEARCH_BEHIND = "auction house searched for %s: click Back there to see the results.",
	UNKNOWN_HEADER = "Not known in the guild (%s)",
	UNKNOWN_HINT = "Recipes taught by an item that no member has learned. Click to fold or unfold",
	TAUGHT_BY = "Taught by",
	WISH_TAB = "Wishlist",
	WISH_TAB_HINT = "Recipes marked with the star, yours and other members', by profession",
	WANTED_BY = "Wanted by",
	YOU = "You",
	WISH_EMPTY = "Nothing yet: click the star of a recipe to add it.",
	WISH_ADD = "Add to your wishlist",
	WISH_REMOVE = "Remove from your wishlist",
	WISH_HINT = "For recipes nobody in the guild knows yet. Guild members see your list.",
	WHERE = "Where to find it",
	WHERE_CLASSIC = "From Classic data: it may differ on this realm.",
	WHERE_UNSURE = "Not confirmed on this realm yet.",
	WHERE_UNKNOWN = "Not known yet.",
	SOLD_BY = "Sold by %s",
	DROPPED_BY = "Dropped by %s",
	WORLD_DROP = "World drop, creatures level %s to %s",
	WORLD_DROP_ANY = "Dropped by various creatures",
	QUEST = "Quest: %s",
	FOUND_IN = "Found in %s",
	PICKPOCKET = "Pickpocketed from %s",
	FISHED_IN = "Fished in %s",
	TAUGHT_BY_NPC = "Taught by %s",
	TRAINERS = "Taught by profession trainers",
	REPUTATION = "%s - %s",
	STANDINGS = { [4] = "Friendly", [5] = "Honored", [6] = "Revered", [7] = "Exalted" },
	MORE_VENDORS = "+%s more vendors",
	MORE_CREATURES = "+%s more creatures",
	DROPPED_BY_LIST = "Dropped by:",
	SHOW_ALL = "Click to list them all",
	SHOW_LESS = "Click to shorten the list",
	LIMITED = "limited stock",
	CLASSIC = "Classic data",
	SEEN = "seen in game",
	SEEN_GUILD = "seen by a guildmate",
	TAG_VENDOR = "Vendor",
	TAG_DROP = "Drop",
	TAG_WORLD = "World drop",
	TAG_QUEST = "Quest",
	TAG_CHEST = "Chest",
	TAG_TRAINER = "Trainer",
	MEMBERS = "%s members shared",
	MEMBERS_HEADER = "%s: %s members",
	RECIPES_HEADER = "Recipes (%s)",
	RECIPES_OF = "Recipes of %s (%s)",
	NO_MEMBER = "Nobody has it yet",
	MEMBER_SKILL = "Skill %s / %s",
	MEMBER_RECIPES = "%s recipes",
	MEMBER_HINT = "Click: only these recipes. Right-click: whisper",
	FOLD_HINT = "Click to fold or unfold",
	CLEAR_HINT = "Click to show every recipe",
	PROF_COUNTS = "%s members, %s recipes",
	GUILD_TAB = "GuildProf: who crafts what",
	MEMBER_VERSION = "Addon %s",
	MEMBER_OLD = "Older addon: %s",
	OLD_VERSION = "before version announcements",
	OTHER = "Other",
	REAGENT_HAVE = "%s x%s  %s(%s)|r",
	SEND_HINT = "Checked: you send it with a work order.\nUnchecked: the crafter uses their own.",
	MAIL_HINT = "Work order by mail",
	MAIL_STEPS = "With a mailbox open: prepares a mail to %s with the checked reagents. Check it, then click Send.",
}
UI.L = L

-- Professions in display order: crafting first, then gathering (listed
-- for who-has-what; Forever also gives each of them a few crafts).
ns.CRAFTING = { 171, 164, 333, 202, 165, 197, 185, 129, 186 }
ns.GATHERING = { 182, 393, 356 }
local FALLBACK = {
	[171] = "Alchemy", [164] = "Blacksmithing", [333] = "Enchanting", [202] = "Engineering",
	[165] = "Leatherworking", [197] = "Tailoring", [185] = "Cooking", [129] = "First Aid",
	[186] = "Mining", [182] = "Herbalism", [393] = "Skinning", [356] = "Fishing",
}

local tracked = {}
for _, sl in ipairs(ns.CRAFTING) do tracked[sl] = true end
for _, sl in ipairs(ns.GATHERING) do tracked[sl] = true end
function ns.IsTracked(sl)
	return tracked[sl] == true
end

function ns.ProfName(sl)
	-- The client's function raises an error on anything but a number.
	if type(sl) ~= "number" then
		return ""
	end
	local name = C_TradeSkillUI and C_TradeSkillUI.GetTradeSkillDisplayName
		and C_TradeSkillUI.GetTradeSkillDisplayName(sl)
	if type(name) == "string" and name ~= "" then
		return name
	end
	return FALLBACK[sl] or tostring(sl)
end

local ROW_H = 20
local frame, profButtons, rows, scroll, content, search, detail
local selectedProf, selectedRecipe
local filterOwner     -- show only this member's recipes
local folded = {}     -- skillLine -> true when its member section is folded
local catFolded = {}  -- categoryID -> true when its recipes are folded
local unknownOpen     -- true while the "not known in the guild" section is unfolded
local WISH = "wish"   -- selectedProf while the wishlist entry of the left column is open
local docked          -- true while the window sits on the guild frame
local guildTab
local provide = {}    -- recipeID -> item -> true/false: the player's own choice
local counts = {}     -- item -> mailable count in the bags, read at each detail refresh

---------------------------------------------------------------- helpers

local function recipeData(id)
	return ns.Recipes[id]
end

local function itemOf(id)
	local d = recipeData(id)
	return d and d[3] or 0
end

local function recipeName(id)
	return (C_Spell.GetSpellName and C_Spell.GetSpellName(id)) or ("#" .. id)
end

local function recipeIcon(id)
	local item = itemOf(id)
	if item > 0 then
		local icon = C_Item.GetItemIconByID(item)
		if icon then
			return icon
		end
	end
	return C_Spell.GetSpellTexture(id) or 134400
end

local function qualityColor(item)
	if item and item > 0 then
		local q = C_Item.GetItemQualityByID(item)
		local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
		if c then
			return c.r, c.g, c.b
		end
		C_Item.RequestLoadItemDataByID(item)
	end
	return 1, 0.82, 0
end

local function itemName(item)
	local name = C_Item.GetItemNameByID(item)
	if not name then
		C_Item.RequestLoadItemDataByID(item)
	end
	return name
end

local function showRecipeTooltip(owner, id)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	local item = itemOf(id)
	if item > 0 then
		GameTooltip:SetItemByID(item)
	else
		GameTooltip:SetSpellByID(id)
	end
	GameTooltip:AddLine(L.SHIFT_HINT, 0.6, 0.6, 0.6, true)
	GameTooltip:Show()
end

-- A modified click on an item: its link goes into the open chat box, or with
-- the auction house open, the item is searched there.
local function itemLink(item)
	local link = select(2, C_Item.GetItemInfo(item))
	if not link then
		C_Item.RequestLoadItemDataByID(item)
	end
	return link
end

-- The items a Ctrl-click previews: gear, companions and mounts.
local function previews(link, item)
	if C_Item.IsDressableItemByID(link) then
		return true
	end
	if C_PetJournal and C_PetJournal.GetPetInfoByItemID and C_PetJournal.GetPetInfoByItemID(item) then
		return true
	end
	local mount = C_MountJournal and C_MountJournal.GetMountFromItem and C_MountJournal.GetMountFromItem(item)
	return mount ~= nil and mount ~= 0
end

-- The dressing room the client picks: the side one of a window that is open.
local function dressingRoom()
	for _, f in ipairs({ SideDressUpFrame, TransmogAndMountDressupFrame }) do
		if f.parentFrame and f.parentFrame:IsShown() then
			return f
		end
	end
	return DressUpFrame
end

-- The boxes that get a shift-clicked link before the auction house does
-- (the client's ChatFrameUtil.InsertLink).
local function typingLink()
	return ChatFrameUtil.GetActiveWindow() ~= nil
		or (MacroFrameText ~= nil and MacroFrameText:HasFocus())
		or (CommunitiesFrame ~= nil and CommunitiesFrame.ChatEditBox:HasFocus())
end

-- Searches the open auction house, with the filters and the sorting the
-- player set there. The client's own link handler would write the name in
-- its search box instead. If that text keeps the addon's taint (seen in a
-- replay of the client's code, not confirmed in game), the search that reads
-- it taints the auction house, then the bags and the bank, and the client
-- refuses what is used from a bag, the Hearthstone included. So nothing here
-- may write to the client's frames; they take the results from an event,
-- which is clean.
local function searchAuctions(link)
	local ah = AuctionHouseFrame
	local behind = ah.ItemBuyFrame:IsVisible() or ah.CommoditiesBuyFrame:IsVisible()
	local name = C_Item.GetItemInfo(link)
	if not name or not (behind or ah.BrowseResultsFrame:IsVisible()) then
		return false
	end
	local minLevel, maxLevel = ah.SearchBar:GetLevelFilterRange()
	local filters = ah.SearchBar.FilterButton:CalculateFiltersArray()
	local classes, implied = ah.CategoriesList:GetCategoryFilterData()
	filters[#filters + 1] = implied
	C_AuctionHouse.SendBrowseQuery({
		searchString = name,
		minLevel = minLevel,
		maxLevel = maxLevel,
		filters = filters,
		itemClassFilters = classes,
		sorts = ah:GetSortsForContext(ah:GetCategorySearchContext()),
	})
	if behind then
		ns.Print(L.SEARCH_BEHIND:format(name))
	end
	return true
end

-- In combat the client refuses an addon's click that opens the dressing room
-- (ShowUIPanel), but not a plain Show, and it does not try to open one that
-- is already shown. `item` is 0 for a link that is no item.
local function clickLink(link, item)
	if IsModifiedClick("CHATLINK") and item > 0 and AuctionHouseFrame and AuctionHouseFrame:IsVisible() and not typingLink() then
		return searchAuctions(link)
	end
	if InCombatLockdown() and IsModifiedClick("DRESSUP") and item > 0 and previews(link, item) then
		dressingRoom():Show()
	end
	return HandleModifiedItemClick(link)
end

local function linkItem(item)
	local link = itemLink(item)
	return link and HandleModifiedItemClick and clickLink(link, item)
end

local function linkRecipe(id)
	local item = itemOf(id)
	local link = item > 0 and itemLink(item)
	if not link and C_Spell.GetSpellLink then
		link, item = C_Spell.GetSpellLink(id), 0
	end
	return link and HandleModifiedItemClick and clickLink(link, item)
end

-- Where a recipe item comes from, from the generated data.
local CONTINENT_MAP = { [0] = 1415, [1] = 1414 }  -- world map -> its continent's UI map
local zoneNames = {}

-- A place is an instance name, a UI map ID, or a world point
-- { continent, x, y }: the client names the map, or the zone under the
-- point, in its own language.
local function placeName(place)
	if type(place) == "string" then
		return place
	end
	if type(place) == "number" then
		local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(place)
		return info and info.name or nil
	end
	if type(place) ~= "table" then
		return nil
	end
	local key = place[1] .. ":" .. place[2] .. ":" .. place[3]
	if zoneNames[key] == nil then
		zoneNames[key] = false
		local map = CONTINENT_MAP[place[1]]
		if map and C_Map and C_Map.GetMapPosFromWorldPos and C_Map.GetMapInfoAtPosition and CreateVector2D then
			local ok, _, pos = pcall(C_Map.GetMapPosFromWorldPos, place[1], CreateVector2D(place[2], place[3]), map)
			local info = ok and pos and C_Map.GetMapInfoAtPosition(map, pos.x, pos.y)
			if info and info.name then
				zoneNames[key] = info.name
			end
		end
	end
	return zoneNames[key] or nil
end

local SHOWN_VENDORS, SHOWN_CREATURES = 4, 3
local listedItem -- the recipe item whose sources are listed in full

-- Vendors seen in game, as rows shaped like the data's
-- { npcID, name, place, side, limitedStock }, marked with `seen`: those of
-- this account first, then those only guildmates saw, marked `guild` too.
local function seenVendors(item)
	local rows, own = {}, {}
	local seen = ns.db and ns.db.seen and ns.db.seen[item]
	for npc, s in pairs(seen or {}) do
		own[npc] = true
		rows[#rows + 1] = { npc, s.name or ("#" .. npc), s.map or false, false, s.limited or false, seen = true }
	end
	for npc, s in pairs(ns.Seen and ns.Seen.Known(item) or {}) do
		if not own[npc] then
			rows[#rows + 1] = { npc, s.name or ("#" .. npc), s.map or false, false, s.limited or false,
				seen = true, guild = true }
		end
	end
	table.sort(rows, function(a, b)
		if (a.guild or false) ~= (b.guild or false) then return not a.guild end
		return a[2] < b[2]
	end)
	return rows
end

-- A reputation of the data, { faction name, standing or false }, as text.
local function reputationText(rep)
	if not rep[2] then
		return rep[1]
	end
	local standing = _G["FACTION_STANDING_LABEL" .. (rep[2] + 1)] or L.STANDINGS[rep[2]] or rep[2]
	return L.REPUTATION:format(rep[1], standing)
end

local function sideName(side)
	return side == "A" and (FACTION_ALLIANCE or "Alliance") or (FACTION_HORDE or "Horde")
end

-- "name (zone), name (zone)" of rows { npcID, name, place } or { name, place }.
local function placedNames(rows, nameAt, max)
	local names = {}
	for i = 1, math.min(#rows, max or #rows) do
		local zone = placeName(rows[i][nameAt + 1])
		names[#names + 1] = rows[i][nameAt] .. (zone and (" (" .. zone .. ")") or "")
	end
	return table.concat(names, ", ")
end

-- Returns the lines, whether any of them comes from the generated data,
-- and whether a list is cut short. `all` lists every vendor and creature,
-- the creatures one per line.
local function sourceLines(item, all)
	local lines = {}
	local cut = false
	local src = ns.RecipeSources and ns.RecipeSources[item] or {}
	local fromData = false
	local list = seenVendors(item)
	local known = {}
	for _, v in ipairs(list) do known[v[1]] = v end
	-- A vendor seen in game keeps what the data says it asks for.
	for _, v in ipairs(src.v or {}) do
		local seen = known[v[1]]
		if seen then
			seen[6], seen[7] = v[6], v[7]
		end
	end
	if src.v or #list > 0 then
		local group = UnitFactionGroup and UnitFactionGroup("player")
		local mine = group == "Alliance" and "A" or group == "Horde" and "H" or nil
		-- Seen in game first, then the player's own side and neutral vendors.
		for _, v in ipairs(src.v or {}) do
			if not known[v[1]] and (not v[4] or not mine or v[4] == mine) then list[#list + 1] = v end
		end
		for _, v in ipairs(src.v or {}) do
			if not known[v[1]] and v[4] and mine and v[4] ~= mine then list[#list + 1] = v end
		end
		for i, v in ipairs(list) do
			if i > SHOWN_VENDORS and not all then
				lines[#lines + 1] = L.MORE_VENDORS:format(#list - SHOWN_VENDORS)
				cut = true
				break
			end
			local notes = {}
			if v[4] then
				notes[#notes + 1] = sideName(v[4])
			end
			if v[5] then
				notes[#notes + 1] = L.LIMITED
			end
			if v[6] then
				notes[#notes + 1] = reputationText(v[6])
			end
			if v[7] then
				notes[#notes + 1] = v[7]
			end
			if v[8] then
				notes[#notes + 1] = L.CLASSIC
			end
			if v.seen then
				notes[#notes + 1] = "|cff40c040" .. (v.guild and L.SEEN_GUILD or L.SEEN) .. "|r"
			end
			if not v.seen or v[6] or v[7] then
				fromData = true
			end
			local zone = placeName(v[3])
			local text = L.SOLD_BY:format(v[2]) .. (zone and (", " .. zone) or "")
				.. (#notes > 0 and (" (" .. table.concat(notes, ", ") .. ")") or "")
			if v[4] and mine and v[4] ~= mine then
				text = "|cff808080" .. text .. "|r"
			end
			lines[#lines + 1] = text
		end
	end
	if type(src.t) == "table" then
		for _, t in ipairs(src.t) do
			local notes = {}
			if t[4] then
				notes[#notes + 1] = sideName(t[4])
			end
			if t[5] then
				notes[#notes + 1] = reputationText(t[5])
			end
			local zone = placeName(t[3])
			lines[#lines + 1] = L.TAUGHT_BY_NPC:format(t[2]) .. (zone and (", " .. zone) or "")
				.. (#notes > 0 and (" (" .. table.concat(notes, ", ") .. ")") or "")
		end
	elseif src.t then
		lines[#lines + 1] = L.TRAINERS .. (type(src.t) == "string" and (" (" .. sideName(src.t) .. ")") or "")
	end
	if src.d then
		local shown = math.min(#src.d, SHOWN_CREATURES)
		if all and #src.d > shown then
			shown = #src.d
			lines[#lines + 1] = L.DROPPED_BY_LIST
			for i = 1, shown do
				local zone = placeName(src.d[i][3])
				lines[#lines + 1] = "  " .. src.d[i][2] .. (zone and (" (" .. zone .. ")") or "")
			end
		else
			lines[#lines + 1] = L.DROPPED_BY:format(placedNames(src.d, 2, shown))
			cut = cut or #src.d > shown
		end
		-- Creatures the data counts without naming them stay a number.
		if (src.n or 0) > shown then
			lines[#lines + 1] = L.MORE_CREATURES:format(src.n - shown)
		end
	end
	if type(src.w) == "table" then
		lines[#lines + 1] = L.WORLD_DROP:format(src.w[1], src.w[2])
	elseif src.w then
		lines[#lines + 1] = L.WORLD_DROP_ANY
	end
	if src.p then
		lines[#lines + 1] = L.PICKPOCKET:format(placedNames(src.p, 2, SHOWN_CREATURES))
	end
	for i = 1, math.min(src.q and #src.q or 0, 2) do
		lines[#lines + 1] = L.QUEST:format(src.q[i])
	end
	if src.o then
		lines[#lines + 1] = L.FOUND_IN:format(placedNames(src.o, 1))
	end
	if src.f then
		lines[#lines + 1] = L.FISHED_IN:format(table.concat(src.f, ", "))
	end
	if src.t or src.d or src.w or src.p or src.q or src.o or src.f then
		fromData = true
	end
	return lines, fromData, cut
end

UI.SourceLines = sourceLines

-- The lines under the sources: which data they come from, and whether it
-- is confirmed. `fromData` is what sourceLines returned.
local function sourceNotes(item, fromData)
	local notes = {}
	local src = ns.RecipeSources and ns.RecipeSources[item]
	if fromData and src then
		if src.u then
			notes[#notes + 1] = L.WHERE_UNSURE
		end
		-- The caveat of the Classic world: an entry built for this client
		-- alone (2 and 4) carries no line.
		if src.s ~= 2 and src.s ~= 4 then
			notes[#notes + 1] = L.WHERE_CLASSIC
		end
	end
	return notes
end

UI.SourceNotes = sourceNotes

-- One word for a list row: the easiest way to get the item.
local function sourceTag(item)
	if ns.db and ns.db.seen and ns.db.seen[item] and next(ns.db.seen[item]) then
		return L.TAG_VENDOR
	end
	local known = ns.Seen and ns.Seen.Known(item)
	if known and next(known) then
		return L.TAG_VENDOR
	end
	local src = ns.RecipeSources and ns.RecipeSources[item]
	if not src then
		return ""
	end
	return src.v and L.TAG_VENDOR or src.t and L.TAG_TRAINER or src.d and L.TAG_DROP or src.q and L.TAG_QUEST
		or src.w == true and L.TAG_DROP or src.w and L.TAG_WORLD or src.o and L.TAG_CHEST or ""
end

UI.SourceTag = sourceTag

local function colorOwner(fs, owner)
	local online = ns.IsOnline(owner)
	if online == true then
		fs:SetTextColor(0.25, 1, 0.25)
	elseif online == false then
		fs:SetTextColor(0.55, 0.55, 0.55)
	else
		fs:SetTextColor(1, 1, 1)
	end
end

-- Who has a recipe on a wishlist: whether the player does, then the
-- other members, by name.
local function wantedBy(id)
	return ns.Wishes.WantedBy(id)
end

---------------------------------------------------------------- detail pane

-- Whether the player sends a reagent: their choice, else whether the bags
-- hold enough of it.
local function sends(id, item, need)
	local choice = provide[id] and provide[id][item]
	if choice ~= nil then
		return choice
	end
	return (counts[item] or 0) >= need
end

local function workOrder(owner)
	local id = selectedRecipe
	local data = id and recipeData(id)
	if not data then
		return
	end
	local set = {}
	for i = 5, #data - 1, 2 do
		if sends(id, data[i], data[i + 1]) then
			set[data[i]] = true
		end
	end
	ns.Mail.Prepare(id, owner, set)
end

local function buildDetail(parent)
	-- The pane scrolls when a recipe needs more room than the window has;
	-- its scroll bar hides while everything fits.
	local holder = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
	holder.scrollBarHideable = true
	holder:SetPoint("TOPLEFT", parent, "TOPLEFT", 540, -32)
	holder:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -34, 12)
	local d = CreateFrame("Frame", nil, holder)
	d:SetSize(244, 1)
	holder:SetScrollChild(d)
	d.scroll = holder

	d.icon = CreateFrame("Button", nil, d)
	d.icon:SetSize(36, 36)
	d.icon:SetPoint("TOPLEFT")
	d.icon.tex = d.icon:CreateTexture(nil, "ARTWORK")
	d.icon.tex:SetAllPoints()
	d.icon:SetScript("OnEnter", function(self)
		if selectedRecipe then showRecipeTooltip(self, selectedRecipe) end
	end)
	d.icon:SetScript("OnLeave", GameTooltip_Hide)
	d.icon:SetScript("OnClick", function()
		if selectedRecipe then linkRecipe(selectedRecipe) end
	end)

	d.name = d:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	d.name:SetPoint("TOPLEFT", d.icon, "TOPRIGHT", 8, -2)
	d.name:SetPoint("RIGHT", d, "RIGHT")
	d.name:SetJustifyH("LEFT")
	d.name:SetWordWrap(true)

	d.req = d:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	d.req:SetPoint("TOPLEFT", d.icon, "BOTTOMLEFT", 0, -6)

	d.reagentsTitle = d:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	d.reagentsTitle:SetPoint("TOPLEFT", d.req, "BOTTOMLEFT", 0, -10)
	d.reagentsTitle:SetText(L.REAGENTS)

	d.reagents = {}
	for i = 1, 8 do
		local b = CreateFrame("Button", nil, d)
		b:SetSize(240, 20)
		b:SetPoint("TOPLEFT", d.reagentsTitle, "BOTTOMLEFT", 0, -4 - (i - 1) * 22)
		b.check = CreateFrame("CheckButton", nil, b, "UICheckButtonTemplate")
		b.check:SetSize(20, 20)
		b.check:SetPoint("LEFT")
		b.check:SetScript("OnClick", function(self)
			local id = selectedRecipe
			if id and b.item then
				provide[id] = provide[id] or {}
				provide[id][b.item] = self:GetChecked() and true or false
			end
		end)
		b.check:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(L.SEND_HINT, 1, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		b.check:SetScript("OnLeave", GameTooltip_Hide)
		b.tex = b:CreateTexture(nil, "ARTWORK")
		b.tex:SetSize(18, 18)
		b.tex:SetPoint("LEFT", b.check, "RIGHT", 2, 0)
		b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		b.text:SetPoint("LEFT", b.tex, "RIGHT", 6, 0)
		b.text:SetPoint("RIGHT")
		b.text:SetJustifyH("LEFT")
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetItemByID(self.item)
			GameTooltip:AddLine(L.SHIFT_HINT, 0.6, 0.6, 0.6, true)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", GameTooltip_Hide)
		b:SetScript("OnClick", function(self)
			if self.item then linkItem(self.item) end
		end)
		d.reagents[i] = b
	end

	d.craftersTitle = d:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	d.craftersTitle:SetText(L.CRAFTERS)

	d.crafters = {}
	for i = 1, 10 do
		local b = CreateFrame("Button", nil, d)
		b:SetSize(240, 16)
		b:SetPoint("TOPLEFT", d.craftersTitle, "BOTTOMLEFT", 0, -4 - (i - 1) * 17)
		b.mail = CreateFrame("Button", nil, b)
		b.mail:SetSize(16, 16)
		b.mail:SetPoint("RIGHT")
		b.mail.tex = b.mail:CreateTexture(nil, "ARTWORK")
		b.mail.tex:SetAllPoints()
		b.mail.tex:SetAtlas("ui-hud-minimap-mail-icon")
		b.mail:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b.mail:SetScript("OnClick", function()
			if b.owner then workOrder(b.owner) end
		end)
		b.mail:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(L.MAIL_HINT)
			GameTooltip:AddLine(L.MAIL_STEPS:format(b.owner or ""), 1, 1, 1, true)
			GameTooltip:Show()
		end)
		b.mail:SetScript("OnLeave", GameTooltip_Hide)
		b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		b.text:SetPoint("LEFT")
		b.text:SetPoint("RIGHT", b.mail, "LEFT", -4, 0)
		b.text:SetJustifyH("LEFT")
		b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		b:SetScript("OnClick", function(self)
			if self.owner and ChatFrameUtil and ChatFrameUtil.SendTell then
				ChatFrameUtil.SendTell(self.owner)
			end
		end)
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(self.owner or "")
			GameTooltip:AddLine(L.CRAFTER_HINT, 1, 1, 1)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", GameTooltip_Hide)
		d.crafters[i] = b
	end
	d.more = d:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")

	-- The item that teaches a recipe nobody knows.
	d.taughtTitle = d:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	d.taughtTitle:SetText(L.TAUGHT_BY)
	local t = CreateFrame("Button", nil, d)
	t:SetSize(240, 20)
	t:SetPoint("TOPLEFT", d.taughtTitle, "BOTTOMLEFT", 0, -4)
	t.tex = t:CreateTexture(nil, "ARTWORK")
	t.tex:SetSize(18, 18)
	t.tex:SetPoint("LEFT")
	t.text = t:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	t.text:SetPoint("LEFT", t.tex, "RIGHT", 6, 0)
	t.text:SetPoint("RIGHT")
	t.text:SetJustifyH("LEFT")
	t:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	t:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetItemByID(self.item)
		GameTooltip:AddLine(L.SHIFT_HINT, 0.6, 0.6, 0.6, true)
		GameTooltip:Show()
	end)
	t:SetScript("OnLeave", GameTooltip_Hide)
	t:SetScript("OnClick", function(self)
		if self.item then linkItem(self.item) end
	end)
	d.taught = t
	d.whereTitle = d:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	d.whereTitle:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -12)
	d.whereTitle:SetText(L.WHERE)
	d.where = d:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	d.where:SetPoint("TOPLEFT", d.whereTitle, "BOTTOMLEFT", 0, -4)
	d.where:SetWidth(240)
	d.where:SetJustifyH("LEFT")
	d.where:SetJustifyV("TOP")
	d.where:SetWordWrap(true)
	d.where:SetSpacing(3)
	-- A click on the sources lists every vendor and creature, or shortens
	-- the lists again.
	d.whereClick = CreateFrame("Button", nil, d)
	d.whereClick:SetAllPoints(d.where)
	d.whereClick:SetScript("OnClick", function(self)
		listedItem = listedItem ~= self.sourceItem and self.sourceItem or nil
		UI.Refresh()
	end)

	-- Who has the recipe on a wishlist.
	d.wantedTitle = d:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	d.wantedTitle:SetText(L.WANTED_BY)
	d.wanted = d:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	d.wanted:SetPoint("TOPLEFT", d.wantedTitle, "BOTTOMLEFT", 0, -4)
	d.wanted:SetWidth(240)
	d.wanted:SetJustifyH("LEFT")
	d.wanted:SetJustifyV("TOP")
	d.wanted:SetWordWrap(true)
	d.wanted:SetSpacing(3)
	return d
end

local function levelOf(owner, sl)
	for _, m in ipairs(Index.Members(sl)) do
		if m.owner == owner then
			return m.level
		end
	end
end

local shownRecipe  -- the recipe the detail pane last drew

local function refreshDetail()
	local d = detail
	local id = selectedRecipe
	if id ~= shownRecipe then
		shownRecipe = id
		d.scroll:SetVerticalScroll(0)
	end
	local shown = id ~= nil
	for _, k in ipairs({ "icon", "req", "reagentsTitle", "craftersTitle" }) do
		d[k]:SetShown(shown)
	end
	for _, b in ipairs(d.reagents) do b:Hide() end
	for _, b in ipairs(d.crafters) do b:Hide() end
	d.more:Hide()
	d.taughtTitle:Hide()
	d.taught:Hide()
	d.whereTitle:Hide()
	d.where:Hide()
	d.whereClick:Hide()
	d.wantedTitle:Hide()
	d.wanted:Hide()
	if not shown then
		d.name:SetText(L.PICK)
		d.name:SetTextColor(0.6, 0.6, 0.6)
		d:SetHeight(40)
		return
	end
	local data = recipeData(id)
	d.icon.tex:SetTexture(recipeIcon(id))
	d.name:SetText(recipeName(id))
	d.name:SetTextColor(qualityColor(itemOf(id)))
	local sl = data and data[1] or selectedProf
	-- The data's minimum is 1 for nearly every recipe: only a real one is shown.
	local min = data and data[2]
	d.req:SetText(min and min > 1 and L.REQUIRES:format(ns.ProfName(sl), min) or ns.ProfName(sl))

	local last = d.reagentsTitle
	local n = 0
	counts = ns.Mail.Counts()
	if data then
		for i = 5, #data - 1, 2 do
			n = n + 1
			local b = d.reagents[n]
			if not b then break end
			local item, need = data[i], data[i + 1]
			local have = counts[item] or 0
			b.item = item
			b.tex:SetTexture(C_Item.GetItemIconByID(item) or 134400)
			b.text:SetText(L.REAGENT_HAVE:format(itemName(item) or "...", need,
				have >= need and "|cff999999" or "|cffff5050", have))
			b.check:SetChecked(sends(id, item, need))
			b:Show()
			last = b
		end
	end
	d.craftersTitle:ClearAllPoints()
	d.craftersTitle:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, -12)

	local owners = Index.Crafters(id)
	-- Online first, then by name.
	local sorted = {}
	for _, o in ipairs(owners) do sorted[#sorted + 1] = o end
	table.sort(sorted, function(a, b)
		local oa, ob = ns.IsOnline(a) == true, ns.IsOnline(b) == true
		if oa ~= ob then return oa end
		return a < b
	end)
	-- Height of what is drawn, for the scroll range: icon, profession,
	-- reagents, then the crafters' title; more is added below.
	local used = 36 + 6 + 12 + 10 + 14 + 4 + n * 22 + 12 + 14 + 4
	local extra = 0
	local tail -- the lowest widget drawn so far
	if #sorted == 0 then
		extra = 17
		local b = d.crafters[1]
		tail = b
		b.owner = nil
		b.text:SetText(L.NOBODY)
		b.text:SetTextColor(0.55, 0.55, 0.55)
		b.mail:Hide()
		b:Show()
		local item = ns.RecipeItems and ns.RecipeItems[id]
		if item then
			d.taughtTitle:ClearAllPoints()
			d.taughtTitle:SetPoint("TOPLEFT", b, "BOTTOMLEFT", 0, -12)
			d.taught.item = item
			d.taught.tex:SetTexture(C_Item.GetItemIconByID(item) or 134400)
			d.taught.text:SetText(itemName(item) or "...")
			d.taught.text:SetTextColor(qualityColor(item))
			d.taughtTitle:Show()
			d.taught:Show()
			local lines, fromData, cut = sourceLines(item, listedItem == item)
			if cut or listedItem == item then
				lines[#lines + 1] = "|cff66bbff" .. (cut and L.SHOW_ALL or L.SHOW_LESS) .. "|r"
			end
			d.whereClick.sourceItem = item
			d.whereClick:SetShown(cut or listedItem == item)
			for _, note in ipairs(sourceNotes(item, fromData)) do
				lines[#lines + 1] = "|cff808080" .. note .. "|r"
			end
			if #lines == 0 then
				lines[1] = "|cff808080" .. L.WHERE_UNKNOWN .. "|r"
			end
			d.where:SetText(table.concat(lines, "\n"))
			d.whereTitle:Show()
			d.where:Show()
			extra = extra + 12 + 14 + 4 + 20 + 12 + 14 + 4 + (d.where:GetStringHeight() or 0)
			tail = d.where
		end
	end
	-- Rows that fit under the reagents (the window is shorter on the guild frame).
	local fit = math.max(1, math.min(#d.crafters, math.floor((d.scroll:GetHeight() - used - 16) / 17)))
	for i, owner in ipairs(sorted) do
		local b = i <= fit and d.crafters[i]
		if not b then
			d.more:SetText(L.MORE:format(#sorted - fit))
			d.more:SetPoint("TOPLEFT", d.crafters[fit], "BOTTOMLEFT", 0, -2)
			d.more:Show()
			extra = extra + 16
			tail = d.more
			break
		end
		extra = extra + 17
		tail = b
		b.owner = owner
		local lvl = levelOf(owner, sl)
		b.text:SetText(owner .. (lvl and ("  (" .. lvl .. ")") or ""))
		colorOwner(b.text, owner)
		b.mail:SetShown(owner ~= ns.me)
		b:Show()
	end
	local own, others = wantedBy(id)
	if own or #others > 0 then
		local names = {}
		if own then
			names[1] = L.YOU
		end
		for _, owner in ipairs(others) do
			local online = ns.IsOnline(owner)
			names[#names + 1] = (online == true and "|cff40ff40" or online == false and "|cff8c8c8c" or "|cffffffff")
				.. owner .. "|r"
		end
		d.wantedTitle:ClearAllPoints()
		d.wantedTitle:SetPoint("TOPLEFT", tail, "BOTTOMLEFT", 0, -12)
		d.wanted:SetText(table.concat(names, ", "))
		d.wantedTitle:Show()
		d.wanted:Show()
		extra = extra + 12 + 14 + 4 + (d.wanted:GetStringHeight() or 0)
	end
	d:SetHeight(used + extra + 8)
end

---------------------------------------------------------------- recipe list

local function craftedBy(id, owner)
	for _, o in ipairs(Index.Crafters(id)) do
		if o == owner then
			return true
		end
	end
	return false
end

local function matches(id, name, needle)
	if needle == "" or name:lower():find(needle, 1, true) then
		return true
	end
	local item = itemOf(id)
	local iname = item > 0 and C_Item.GetItemNameByID(item) or nil
	return iname ~= nil and iname:lower():find(needle, 1, true) ~= nil
end

local function filteredRecipes()
	local list = {}
	local greyAt = ns.RecipeGreyAt or {}
	if not selectedProf then
		return list
	end
	local needle = search and search:GetText():lower() or ""
	for _, id in ipairs(Index.Recipes(selectedProf)) do
		if not filterOwner or craftedBy(id, filterOwner) then
			local name = recipeName(id)
			if matches(id, name, needle) then
				list[#list + 1] = { id = id, name = name, grey = greyAt[id] or 0 }
			end
		end
	end
	-- The profession window's order: highest skill first, by the level at
	-- which a recipe turns grey (its required skill is 1 in the data for
	-- nearly every recipe). Unknown levels come last.
	table.sort(list, function(a, b)
		if a.grey ~= b.grey then return a.grey > b.grey end
		return a.name < b.name
	end)
	return list
end

-- skillLine -> recipes taught by an item, from the generated data.
local taughtByItem
local function itemRecipes(sl)
	if not taughtByItem then
		taughtByItem = {}
		for id in pairs(ns.RecipeItems or {}) do
			local data = recipeData(id)
			if data then
				local l = taughtByItem[data[1]] or {}
				l[#l + 1] = id
				taughtByItem[data[1]] = l
			end
		end
	end
	return taughtByItem[sl] or {}
end

-- Recipes of the selected profession that an item teaches and no member
-- knows, in the list's order.
local function unknownRecipes()
	local list = {}
	local greyAt = ns.RecipeGreyAt or {}
	local needle = search and search:GetText():lower() or ""
	for _, id in ipairs(itemRecipes(selectedProf)) do
		if #Index.Crafters(id) == 0 then
			local name = recipeName(id)
			if matches(id, name, needle) then
				list[#list + 1] = { id = id, name = name, grey = greyAt[id] or 0, unknown = true }
			end
		end
	end
	table.sort(list, function(a, b)
		if a.grey ~= b.grey then return a.grey > b.grey end
		return a.name < b.name
	end)
	return list
end

-- recipeSpellID -> categoryID, from the generated categories.
local categoryOf
local function categoryOfRecipe(id)
	if not categoryOf then
		categoryOf = {}
		for cid, c in pairs(ns.RecipeCategories or {}) do
			for i = 3, #c do
				categoryOf[c[i]] = cid
			end
		end
	end
	return categoryOf[id]
end

-- Recipes grouped by category, in the profession window's order; recipes
-- without a category come last, under OTHER.
local function categories(recipes)
	local groups, order = {}, {}
	for _, e in ipairs(recipes) do
		local cid = categoryOfRecipe(e.id) or 0
		local g = groups[cid]
		if not g then
			local c = cid ~= 0 and ns.RecipeCategories[cid]
			g = { cid = cid, name = c and c[1] or L.OTHER, order = c and c[2] or math.huge, list = {} }
			groups[cid] = g
			order[#order + 1] = g
		end
		g.list[#g.list + 1] = e
	end
	table.sort(order, function(a, b)
		if a.order ~= b.order then return a.order < b.order end
		return a.name < b.name
	end)
	return order
end

-- Wished recipes of one profession, the player's and the other members',
-- in the list's order; each entry names who wants it.
local function wishedRecipes(sl)
	local list = {}
	local greyAt = ns.RecipeGreyAt or {}
	local needle = search and search:GetText():lower() or ""
	for id in pairs(ns.Wishes.All()) do
		local data = recipeData(id)
		if data and data[1] == sl then
			local name = recipeName(id)
			if matches(id, name, needle) then
				local e = { id = id, name = name, grey = greyAt[id] or 0,
					unknown = #Index.Crafters(id) == 0 and ns.RecipeItems and ns.RecipeItems[id] ~= nil }
				e.own, e.wanters = wantedBy(id)
				list[#list + 1] = e
			end
		end
	end
	table.sort(list, function(a, b)
		if a.grey ~= b.grey then return a.grey > b.grey end
		return a.name < b.name
	end)
	return list
end

function UI.ToggleWish(id)
	ns.Wishes.Toggle(id)
	UI.Refresh()
end

-- The middle column: a member section, then the recipes by category. Each
-- row is one of: header, member, note, category, recipe.
local function entries()
	local list = {}
	if not selectedProf then
		return list
	end
	if selectedProf == WISH then
		-- The wishlist entry: every recipe the player or another member
		-- wishes, one foldable group per profession, in the left column's
		-- order.
		local any
		for _, group in ipairs({ ns.CRAFTING, ns.GATHERING }) do
			for _, sl in ipairs(group) do
				local wished = wishedRecipes(sl)
				if #wished > 0 then
					any = true
					local key = WISH .. sl
					list[#list + 1] = { kind = "category", key = key, count = #wished,
						text = (catFolded[key] and "+ " or "- ") .. ns.ProfName(sl) }
					if not catFolded[key] then
						for _, e in ipairs(wished) do
							e.kind = "recipe"
							list[#list + 1] = e
						end
					end
				end
			end
		end
		if not any then
			list[#list + 1] = { kind = "note", text = L.WISH_EMPTY }
		end
		return list
	end
	local members = Index.Members(selectedProf)
	list[#list + 1] = { kind = "header", key = "members",
		text = (folded[selectedProf] and "+ " or "- ") .. L.MEMBERS_HEADER:format(ns.ProfName(selectedProf), #members) }
	if not folded[selectedProf] then
		for _, m in ipairs(members) do
			list[#list + 1] = { kind = "member", m = m }
		end
		if #members == 0 then
			list[#list + 1] = { kind = "note", text = L.NO_MEMBER }
		end
	end
	local recipes = filteredRecipes()
	list[#list + 1] = { kind = "header", key = "recipes",
		text = filterOwner and L.RECIPES_OF:format(filterOwner, #recipes) or L.RECIPES_HEADER:format(#recipes) }
	-- A search shows every match: folds are ignored while it is set.
	local searching = search ~= nil and search:GetText() ~= ""
	for _, g in ipairs(categories(recipes)) do
		local shut = catFolded[g.cid] and not searching
		list[#list + 1] = { kind = "category", key = g.cid, count = #g.list,
			text = (shut and "+ " or "- ") .. g.name }
		if not shut then
			for _, e in ipairs(g.list) do
				e.kind = "recipe"
				list[#list + 1] = e
			end
		end
	end
	-- Last: what the guild cannot craft yet. Not under a member's filter.
	if not filterOwner then
		local unknown = unknownRecipes()
		if #unknown > 0 then
			local open = unknownOpen or searching
			list[#list + 1] = { kind = "header", key = "unknown",
				text = (open and "- " or "+ ") .. L.UNKNOWN_HEADER:format(#unknown) }
			if open then
				for _, e in ipairs(unknown) do
					e.kind = "recipe"
					list[#list + 1] = e
				end
			end
		end
	end
	return list
end

local function rowEnter(self)
	local e = self.entry
	if e.kind == "recipe" then
		showRecipeTooltip(self, e.id)
	elseif e.kind == "member" then
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(e.m.owner)
		GameTooltip:AddLine(L.MEMBER_SKILL:format(e.m.level, e.m.max), 1, 1, 1)
		GameTooltip:AddLine(L.MEMBER_RECIPES:format(e.m.count), 1, 1, 1)
		local Version = ns.Version
		local v = Version and Version.Of(e.m.owner)
		if v and Version.Outdated(e.m.owner) then
			GameTooltip:AddLine(L.MEMBER_OLD:format(v == Version.NONE and L.OLD_VERSION or v), 1, 0.6, 0.2)
		elseif v then
			GameTooltip:AddLine(L.MEMBER_VERSION:format(v), 0.6, 0.6, 0.6)
		end
		GameTooltip:AddLine(L.MEMBER_HINT, 0.6, 0.6, 0.6, true)
		GameTooltip:Show()
	elseif e.kind == "category" then
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(L.FOLD_HINT)
		GameTooltip:Show()
	elseif e.kind == "header" and e.key == "unknown" then
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(L.UNKNOWN_HINT, 1, 0.82, 0, 1, true)
		GameTooltip:Show()
	elseif e.kind == "header" and (e.key == "members" or filterOwner) then
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(e.key == "members" and L.FOLD_HINT or L.CLEAR_HINT)
		GameTooltip:Show()
	end
end

local function rowClick(self, button)
	local e = self.entry
	if e.kind == "recipe" then
		if IsModifiedClick("CHATLINK") and linkRecipe(e.id) then
			return
		end
		selectedRecipe = e.id
	elseif e.kind == "member" then
		if button == "RightButton" then
			if ChatFrameUtil and ChatFrameUtil.SendTell then
				ChatFrameUtil.SendTell(e.m.owner)
			end
			return
		end
		filterOwner = filterOwner ~= e.m.owner and e.m.owner or nil
	elseif e.kind == "category" then
		catFolded[e.key] = not catFolded[e.key] or nil
	elseif e.kind == "header" then
		if e.key == "members" then
			folded[selectedProf] = not folded[selectedProf] or nil
		elseif e.key == "unknown" then
			unknownOpen = not unknownOpen or nil
		else
			filterOwner = nil
		end
	else
		return
	end
	UI.Refresh()
end

local function getRow(i)
	local r = rows[i]
	if r then
		return r
	end
	r = CreateFrame("Button", nil, content)
	r:SetSize(320, ROW_H)
	r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
	r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	r.sel = r:CreateTexture(nil, "BACKGROUND")
	r.sel:SetAllPoints()
	r.sel:SetColorTexture(1, 0.82, 0, 0.18)
	-- A faint band behind category headers, like the profession window's bars.
	r.band = r:CreateTexture(nil, "BACKGROUND")
	r.band:SetAllPoints()
	r.band:SetColorTexture(1, 0.82, 0, 0.07)
	r.icon = r:CreateTexture(nil, "ARTWORK")
	r.icon:SetSize(18, 18)
	r.icon:SetPoint("LEFT", 2, 0)
	-- The wishlist star of a recipe row: gold when the recipe is on the list.
	r.star = CreateFrame("Button", nil, r)
	r.star:SetSize(14, 14)
	r.star:SetPoint("RIGHT", -2, 0)
	r.star.tex = r.star:CreateTexture(nil, "ARTWORK")
	r.star.tex:SetAllPoints()
	r.star:SetScript("OnClick", function()
		if r.entry and r.entry.kind == "recipe" then UI.ToggleWish(r.entry.id) end
	end)
	r.star:SetScript("OnEnter", function(self)
		local on = r.entry and ns.Wishes.Has(r.entry.id)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(on and L.WISH_REMOVE or L.WISH_ADD)
		GameTooltip:AddLine(L.WISH_HINT, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	r.star:SetScript("OnLeave", GameTooltip_Hide)
	r.count = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	r.count:SetPoint("RIGHT", -20, 0)
	r.text = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	r.text:SetJustifyH("LEFT")
	r.text:SetWordWrap(false)
	r:SetScript("OnEnter", rowEnter)
	r:SetScript("OnLeave", GameTooltip_Hide)
	r:SetScript("OnClick", rowClick)
	rows[i] = r
	return r
end

local function setRowText(r, indent, text)
	r.text:ClearAllPoints()
	r.text:SetPoint("LEFT", r, "LEFT", indent, 0)
	r.text:SetPoint("RIGHT", r.count, "LEFT", -4, 0)
	r.text:SetText(text)
end

local function refreshList()
	local list = entries()
	for i, e in ipairs(list) do
		local r = getRow(i)
		r.entry = e
		r.icon:SetShown(e.kind == "recipe")
		-- The star: on recipes no guild member knows.
		r.star:SetShown(e.kind == "recipe" and (ns.Wishes.Has(e.id) or ns.Wishes.Open(e.id)))
		r.count:SetPoint("RIGHT", e.kind == "recipe" and -20 or -4, 0)
		r.sel:Hide()
		r.band:SetShown(e.kind == "category")
		r.count:SetText("")
		if e.kind == "header" then
			setRowText(r, 4, e.text)
			r.text:SetFontObject("GameFontNormal")
			r.text:SetTextColor(1, 0.82, 0)
		elseif e.kind == "category" then
			setRowText(r, 8, e.text)
			r.text:SetFontObject("GameFontNormal")
			r.text:SetTextColor(1, 0.82, 0)
			r.count:SetText("|cffaaaaaa" .. e.count .. "|r")
		elseif e.kind == "note" then
			setRowText(r, 16, e.text)
			r.text:SetFontObject("GameFontNormalSmall")
			r.text:SetTextColor(0.55, 0.55, 0.55)
		elseif e.kind == "member" then
			setRowText(r, 16, e.m.owner)
			r.text:SetFontObject("GameFontNormalSmall")
			colorOwner(r.text, e.m.owner)
			r.count:SetText(e.m.level .. "  |cffaaaaaa" .. e.m.count .. "|r")
			r.sel:SetShown(e.m.owner == filterOwner)
		else
			setRowText(r, 26, e.name)
			r.text:SetFontObject("GameFontNormalSmall")
			r.icon:SetTexture(recipeIcon(e.id))
			r.text:SetTextColor(qualityColor(itemOf(e.id)))
			if e.wanters then
				-- The wishlist entry names who wants the recipe; the star
				-- stands for the player.
				local more = #e.wanters - 1
				r.count:SetText(e.wanters[1] and ("|cffaaaaaa" .. e.wanters[1]
					.. (more > 0 and (" +" .. more) or "") .. "|r") or "")
			else
				r.count:SetText(e.unknown and ("|cffaaaaaa" .. sourceTag(ns.RecipeItems[e.id]) .. "|r")
					or #Index.Crafters(e.id))
			end
			r.star.tex:SetAtlas(ns.Wishes.Has(e.id) and "auctionhouse-icon-favorite"
				or "auctionhouse-icon-favorite-off")
			r.sel:SetShown(e.id == selectedRecipe)
		end
		r:Show()
	end
	for i = #list + 1, #rows do
		rows[i]:Hide()
	end
	content:SetHeight(math.max(1, #list * ROW_H))
end

---------------------------------------------------------------- professions

-- Room the left column keeps free: the title above its entries, the
-- member count below them.
local COLUMN_TOP, COLUMN_BOTTOM, COLUMN_GAP = 32, 36, 8

local function refreshProfessions()
	-- The entries share the column's height: the window is shorter on the
	-- guild frame than on its own.
	local gaps = 2 * COLUMN_GAP
	local step = math.floor((frame:GetHeight() - COLUMN_TOP - COLUMN_BOTTOM - gaps) / #profButtons)
	step = math.max(16, math.min(26, step))
	for i, b in ipairs(profButtons) do
		local gap = (i > 1 and COLUMN_GAP or 0) + (i > 1 + #ns.CRAFTING and COLUMN_GAP or 0)
		b:SetHeight(step - 2)
		b:SetPoint("TOPLEFT", 12, -COLUMN_TOP - (i - 1) * step - gap)
		local n, name
		if b.sl == WISH then
			n, name = 0, L.WISH_TAB
			for _ in pairs(ns.Wishes.All()) do n = n + 1 end
		else
			n, name = #Index.Members(b.sl), ns.ProfName(b.sl)
		end
		b.text:SetText(name .. "  |cffaaaaaa" .. n .. "|r")
		b.sel:SetShown(b.sl == selectedProf)
		if n > 0 then
			b.text:SetTextColor(1, 0.82, 0)
		else
			b.text:SetTextColor(0.55, 0.55, 0.55)
		end
	end
end

---------------------------------------------------------------- frame

local function build()
	frame = CreateFrame("Frame", "GuildProfFrame", UIParent, "BasicFrameTemplateWithInset")
	frame:SetSize(820, 500)
	frame:SetPoint("CENTER")
	frame:SetFrameStrata("HIGH")
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function(self)
		if not docked then
			self:StartMoving()
		end
	end)
	frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
	frame.TitleText:SetText(L.TITLE)
	frame:Hide()
	tinsert(UISpecialFrames, "GuildProfFrame")
	-- The template's X calls HideUIPanel, which the client refuses to addons
	-- in combat.
	frame.CloseButton:SetScript("OnClick", function() frame:Hide() end)

	profButtons = {}
	-- The wishlist first, then the crafting and the gathering professions,
	-- a small gap between the three; refreshProfessions places them.
	local order = { WISH }
	for _, sl in ipairs(ns.CRAFTING) do order[#order + 1] = sl end
	for _, sl in ipairs(ns.GATHERING) do order[#order + 1] = sl end
	for i, sl in ipairs(order) do
		local b = CreateFrame("Button", nil, frame)
		b:SetWidth(160)
		b.sl = sl
		b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		b.sel = b:CreateTexture(nil, "BACKGROUND")
		b.sel:SetAllPoints()
		b.sel:SetColorTexture(1, 0.82, 0, 0.18)
		b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		b.text:SetPoint("LEFT", 8, 0)
		b:SetScript("OnClick", function(self)
			selectedProf, selectedRecipe, filterOwner = self.sl, nil, nil
			scroll:SetVerticalScroll(0)
			UI.Refresh()
		end)
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			if self.sl == WISH then
				GameTooltip:SetText(L.WISH_TAB)
				GameTooltip:AddLine(L.WISH_TAB_HINT, 1, 1, 1, true)
			else
				GameTooltip:SetText(ns.ProfName(self.sl))
				GameTooltip:AddLine(L.PROF_COUNTS:format(#Index.Members(self.sl), #Index.Recipes(self.sl)), 1, 1, 1)
			end
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", GameTooltip_Hide)
		profButtons[i] = b
	end

	frame.members = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	frame.members:SetPoint("BOTTOMLEFT", 16, 16)

	search = CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
	search:SetSize(320, 20)
	search:SetPoint("TOPLEFT", 190, -32)
	search.Instructions:SetText(L.SEARCH)
	search:HookScript("OnTextChanged", function() UI.Refresh() end)

	scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 186, -58)
	scroll:SetPoint("BOTTOMLEFT", 186, 12)
	scroll:SetWidth(322)
	content = CreateFrame("Frame", nil, scroll)
	content:SetSize(320, 1)
	scroll:SetScrollChild(content)
	rows = {}

	detail = buildDetail(frame)
	UI.detail = detail

	frame:SetScript("OnShow", function()
		ns.RequestRoster()
		ns.Sync.HelloIfStale(60)
		UI.Refresh()
	end)
	frame:SetScript("OnHide", function()
		if guildTab then
			guildTab:SetChecked(false)
		end
	end)
end

function UI.Refresh()
	if not frame or not frame:IsShown() then
		return
	end
	if ns.solo or not ns.Store.IsBound() then
		frame.TitleText:SetText(L.TITLE .. " - " .. L.NO_GUILD)
	else
		frame.TitleText:SetText(L.TITLE)
	end
	if not selectedProf then
		for _, list in ipairs({ ns.CRAFTING, ns.GATHERING }) do
			for _, sl in ipairs(list) do
				if not selectedProf and #Index.Members(sl) > 0 then
					selectedProf = sl
				end
			end
		end
		selectedProf = selectedProf or ns.CRAFTING[1]
	end
	refreshProfessions()
	frame.members:SetText(L.MEMBERS:format(#ns.Store.Owners()))
	frame.members:SetJustifyH("LEFT")
	refreshList()
	refreshDetail()
end

-- Item data arrives in bursts: one redraw per burst.
local planned
function UI.RefreshSoon()
	if planned or not frame or not frame:IsShown() then
		return
	end
	planned = true
	C_Timer.After(0.2, function()
		planned = false
		UI.Refresh()
	end)
end

-- Bags changed: only the detail's reagent counts and boxes depend on them.
local bagsPlanned
function UI.OnBagsChanged()
	if bagsPlanned or not frame or not frame:IsShown() or not selectedRecipe then
		return
	end
	bagsPlanned = true
	C_Timer.After(0.2, function()
		bagsPlanned = false
		if frame:IsShown() then
			refreshDetail()
		end
	end)
end

local function float()
	docked = false
	frame:ClearAllPoints()
	frame:SetSize(820, 500)
	frame:SetPoint("CENTER")
end

function UI.Toggle()
	if not frame then
		build()
	end
	if docked then
		float()
		frame:Show()
		return
	end
	frame:SetShown(not frame:IsShown())
end

---------------------------------------------------------------- guild frame tab

-- Over the guild frame's content when it is full size; beside it when the
-- guild frame is collapsed (too narrow for three columns).
local function dock(cf)
	if not frame then
		build()
	end
	docked = true
	frame:ClearAllPoints()
	if cf:GetWidth() >= 700 then
		frame:SetPoint("TOPLEFT", cf, "TOPLEFT", 0, 0)
		frame:SetPoint("BOTTOMRIGHT", cf, "BOTTOMRIGHT", 0, 0)
	else
		frame:SetSize(820, 500)
		frame:SetPoint("TOPLEFT", cf, "TOPRIGHT", 40, 0)
	end
	frame:Show()
	UI.Refresh()
	guildTab:SetChecked(true)
end

-- A side tab under the guild frame's own tabs. Blizzard's code is only
-- hooked (hooksecurefunc / HookScript), never replaced.
function UI.SetupGuildTab()
	local cf = CommunitiesFrame
	if guildTab or not cf or not cf.GuildInfoTab or not cf.UpdateCommunitiesTabs then
		return
	end
	guildTab = CreateFrame("CheckButton", "GuildProfGuildTab", cf, "RightSideTabTemplate")
	guildTab.Icon:SetTexture("Interface\\Icons\\Trade_BlackSmithing")
	guildTab.tooltip = L.GUILD_TAB
	guildTab:Hide()
	guildTab:SetScript("OnClick", function(self)
		if docked and frame and frame:IsShown() then
			frame:Hide()
		else
			dock(cf)
		end
	end)
	local function place()
		local below
		for _, key in ipairs({ "GuildPreferredPlaySettingsTab", "GuildInfoTab", "GuildBenefitsTab", "RosterTab" }) do
			local t = cf[key]
			if t and t:IsShown() then
				below = t
				break
			end
		end
		guildTab:ClearAllPoints()
		if below then
			guildTab:SetPoint("TOPLEFT", below, "BOTTOMLEFT", 0, -20)
		end
		guildTab:SetShown(below ~= nil and cf.GuildInfoTab:IsShown())
	end
	hooksecurefunc(cf, "UpdateCommunitiesTabs", place)
	-- Any of Blizzard's tabs (or another club) takes the content back.
	hooksecurefunc(cf, "SetDisplayMode", function()
		if docked and frame then
			frame:Hide()
		end
	end)
	cf:HookScript("OnHide", function()
		if docked and frame then
			frame:Hide()
		end
	end)
	place()
end
