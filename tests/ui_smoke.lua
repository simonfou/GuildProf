-- UI smoke test: lua-5.1 tests/ui_smoke.lua (from the project root).
-- Runs the window code against a permissive fake client: every widget
-- method exists and does nothing unless modelled below. Catches runtime
-- errors (nil fields, wrong calls) in paths the headless sync tests skip.

local failures = 0
local function check(cond, msg)
	if not cond then
		failures = failures + 1
		print("FAIL: " .. msg)
	end
end

---------------------------------------------------------------- fake widgets

local Widget = {}
local created = {} -- every widget, so the test can find the window's rows
local function newWidget(kind, name, parent)
	local w = setmetatable({ _kind = kind, _shown = kind ~= "Frame" or false, _scripts = {}, _parent = parent,
		_w = 100, _h = 100, _text = "" }, Widget)
	if name then
		_G[name] = w
	end
	created[#created + 1] = w
	return w
end
Widget.__index = function(self, key)
	local m = rawget(Widget, key)
	if m then
		return m
	end
	-- Unknown methods: accept and do nothing.
	return function() return nil end
end
function Widget:Show() self._shown = true; local f = self._scripts.OnShow; if f then f(self) end end
function Widget:Hide()
	local was = self._shown
	self._shown = false
	local f = self._scripts.OnHide
	if f and was then f(self) end
end
function Widget:SetShown(v) if v then self:Show() else self:Hide() end end
function Widget:IsShown() return self._shown end
function Widget:IsVisible() return self._shown end
function Widget:SetScript(n, f) self._scripts[n] = f end
function Widget:GetScript(n) return self._scripts[n] end
function Widget:HookScript(n, f)
	local old = self._scripts[n]
	self._scripts[n] = function(...) if old then old(...) end f(...) end
end
function Widget:SetSize(w, h) self._w, self._h = w, h end
function Widget:SetWidth(w) self._w = w end
function Widget:SetHeight(h) self._h = h end
function Widget:GetWidth() return self._w end
function Widget:GetHeight() return self._h end
function Widget:SetText(t) self._text = t end
function Widget:GetText() return self._text end
function Widget:GetStringHeight()
	local _, breaks = tostring(self._text):gsub("\n", "")
	return (breaks + 1) * 12
end
function Widget:SetVerticalScroll(v) self._scrollY = v end
function Widget:GetVerticalScroll() return self._scrollY or 0 end
function Widget:SetPoint(...) self._point = { ... } end
function Widget:SetChecked(v) self._checked = v end
function Widget:GetChecked() return self._checked end
function Widget:CreateTexture() return newWidget("Texture") end
function Widget:CreateFontString() return newWidget("FontString") end
function Widget:GetFrameLevel() return 1 end
function Widget:SetFontObject(f) self._font = f end
function Widget:Click(button) local f = self._scripts.OnClick; if f then f(self, button or "LeftButton") end end

CreateFrame = function(kind, name, parent, template)
	local w = newWidget(kind, name, parent)
	w._shown = true
	if template == "BasicFrameTemplateWithInset" then
		w.TitleText = newWidget("FontString")
		w.CloseButton = newWidget("Button")
		-- The template's X closes its window as a UI panel.
		w.CloseButton:SetScript("OnClick", function() HideUIPanel(w) end)
	elseif template == "SearchBoxTemplate" then
		w.Instructions = newWidget("FontString")
	elseif template == "RightSideTabTemplate" then
		w.Icon = newWidget("Texture")
	end
	return w
end

---------------------------------------------------------------- fake API

local clock = 0
local timers = {}
UIParent = newWidget("Frame")
UISpecialFrames = {}
SlashCmdList = {}
ITEM_QUALITY_COLORS = { [1] = { r = 1, g = 1, b = 1 } }
GameTooltip = newWidget("GameTooltip")
GameTooltip_Hide = function() end
tinsert = table.insert
date = os.date
GetTime = function() return clock end
time = os.time
GetServerTime = function() return 1800000000 + math.floor(clock) end
C_Timer = {
	After = function(sec, fn) timers[#timers + 1] = { at = clock + sec, fn = fn } end,
	NewTicker = function(sec, fn)
		local t = {}
		local function tick()
			if t.cancelled then return end
			fn()
			timers[#timers + 1] = { at = clock + sec, fn = tick }
		end
		timers[#timers + 1] = { at = clock + sec, fn = tick }
		t.Cancel = function() t.cancelled = true end
		return t
	end,
}
local function runTimers(limit)
	while true do
		table.sort(timers, function(a, b) return a.at < b.at end)
		local t = timers[1]
		if not t or t.at > limit then break end
		table.remove(timers, 1)
		clock = t.at
		t.fn()
	end
	clock = limit
end
-- Item tooltips: addons add lines through a post-call, as in the client.
Enum = { TooltipDataType = { Item = 0 } }
local tooltipPostCall = {}
TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) tooltipPostCall[kind] = fn end }
ItemRefTooltip = newWidget("GameTooltip")
C_ChatInfo = { RegisterAddonMessagePrefix = function() return 0 end, SendAddonMessage = function() return 0 end }
C_GuildInfo = { GuildRoster = function() end }
IsInGuild = function() return true end
GetGuildInfo = function() return "Test Guild", "Member", 1, nil end
GetNumGuildMembers = function() return 2 end
GetGuildRosterInfo = function(i)
	if i == 1 then return "Alice Smith", "", 0, 60, "", "", "", "", true end
	return "Bob Jones", "", 0, 60, "", "", "", "", false
end
UnitName = function() return "Alice" end
UnitFullName = function() return "Alice", nil end
Ambiguate = function(n) return n end
-- The spellbook answers nothing during the first seconds, as on a first login.
GetProfessions = function()
	if clock < 5 then return end
	return 1, 2, 3
end
GetProfessionInfo = function(i)
	if i == 1 then return "Tailoring", 0, 112, 150, 0, 0, 197 end
	if i == 2 then return "Enchanting", 0, 126, 150, 0, 0, 333 end
	return "Blacksmithing", 0, 126, 150, 0, 0, 164
end
-- 2675: a Blacksmithing recipe whose data minimum (135) is above the skill.
local known = { [2963] = true, [7418] = true, [2672] = true, [2675] = true }
local spellbook = known
local claimAll
C_SpellBook = { IsSpellKnown = function(id) return claimAll or known[id] or false end }
-- As in the client: anything but a skill line number is an error.
C_TradeSkillUI = { GetTradeSkillDisplayName = function(sl)
	assert(type(sl) == "number", "bad argument #1 to GetTradeSkillDisplayName")
	return nil
end }
C_Spell = {
	GetSpellName = function(id) return "Spell " .. id end,
	GetSpellTexture = function() return 1 end,
	GetSpellLink = function() return nil end,
}
local DRESSABLE, COMPANION = {}, {} -- item ids the combat section previews
C_Item = {
	GetItemIconByID = function() return 2 end,
	GetItemQualityByID = function() return 1 end,
	GetItemNameByID = function(id) return "Item " .. id end,
	RequestLoadItemDataByID = function() end,
	GetItemInfo = function() return nil end,
	IsDressableItemByID = function(link) return DRESSABLE[tonumber(link:match("|Hitem:(%d+)"))] or false end,
}
-- In combat the client's panel functions refuse every call from addon code,
-- whether or not the frame is a panel, and return early for a frame already
-- in the asked state (UIParentPanelManager.lua, build 1.60.1.71619).
local combat = false
local refused = {} -- each "Interface action failed because of an AddOn"
InCombatLockdown = function() return combat end
function ShowUIPanel(f)
	if f:IsShown() then return end
	if combat then refused[#refused + 1] = "ShowUIPanel" return end
	f:Show()
end
function HideUIPanel(f)
	if not f:IsShown() then return end
	if combat then refused[#refused + 1] = "HideUIPanel" return end
	f:Hide()
end
DressUpFrame = newWidget("Frame")
SideDressUpFrame = newWidget("Frame")
SideDressUpFrame.parentFrame = newWidget("Frame")
local modifier -- the modified click the player holds: "CHATLINK" or "DRESSUP"
IsModifiedClick = function(action) return action == modifier end

-- The auction house: what it shows and the searches it was sent.
AuctionHouseFrame = newWidget("Frame")
AuctionHouseFrame.SearchBar = newWidget("Frame")
AuctionHouseFrame.SearchBar.SearchBox = newWidget("EditBox")
AuctionHouseFrame.SearchBar.FilterButton = newWidget("Button")
AuctionHouseFrame.CategoriesList = newWidget("Frame")
local AUCTION_VIEWS = { "BrowseResultsFrame", "ItemBuyFrame", "CommoditiesBuyFrame", "WoWTokenResults", "ItemSellFrame" }
for _, name in ipairs(AUCTION_VIEWS) do AuctionHouseFrame[name] = newWidget("Frame") end
local function auctionView(view) -- nil closes it
	AuctionHouseFrame:SetShown(view ~= nil)
	for _, name in ipairs(AUCTION_VIEWS) do AuctionHouseFrame[name]:SetShown(name == view) end
end
auctionView(nil)
local searches = {}
C_AuctionHouse = { SendBrowseQuery = function(query)
	assert(type(query.searchString) == "string" and type(query.sorts) == "table", "AuctionHouseBrowseQuery")
	searches[#searches + 1] = query
end }

-- The client's own click: a shift-clicked link goes to the open chat box,
-- else its item's name to the search box of an auction house that shows
-- something to buy (ChatFrameUtil.InsertLink); Ctrl-click previews gear,
-- companions and mounts, in the side dressing room while its window is
-- open (DressUpFrames.lua).
local chatBox = newWidget("EditBox")
chatBox:Hide()
local previewed
HandleModifiedItemClick = function(link)
	if modifier == "CHATLINK" then
		if chatBox:IsShown() then
			chatBox:SetText(chatBox:GetText() .. link)
			return true
		end
		if AuctionHouseFrame:IsVisible() and not AuctionHouseFrame.ItemSellFrame:IsShown() and link:find("item:", 1, true) then
			AuctionHouseFrame.SearchBar.SearchBox:SetText(C_Item.GetItemInfo(link))
			return true
		end
	end
	local id = tonumber(link:match("|Hitem:(%d+)"))
	if modifier == "DRESSUP" and id and (DRESSABLE[id] or COMPANION[id]) then
		ShowUIPanel(SideDressUpFrame.parentFrame:IsShown() and SideDressUpFrame or DressUpFrame)
		previewed = link
		return true
	end
	return false
end
C_PetJournal = { GetPetInfoByItemID = function(id)
	if COMPANION[id] then
		return "Companion", 1, 1, 7, "", "", false, true, false, false, true, 8, 9
	end
end }
C_MountJournal = { GetMountFromItem = function() return nil end }
local whispered
ChatFrameUtil = {
	SendTell = function(name) whispered = name end,
	GetActiveWindow = function() return chatBox:IsShown() and chatBox or nil end,
}
hooksecurefunc = function(t, name, fn)
	local old = t[name]
	t[name] = function(...) local r = old(...) fn(...) return r end
end

-- Bags, cursor and the Send Mail tab. A split dropped on an empty slot
-- lands locked and unlocks a moment later, as when the server confirms it.
local bags = { [0] = {} }      -- bag -> slot -> { itemID, stackCount, isLocked, isBound }
local BAG_SIZE = { [0] = 16 }
local cursor                   -- { stack } or { split, from, count }
local attached = {}            -- { itemID, count } per attachment
local redErrors = {}
NUM_BAG_SLOTS = 4
ATTACHMENTS_MAX_SEND = 12
C_Container = {
	GetContainerNumSlots = function(b) return BAG_SIZE[b] or 0 end,
	GetContainerNumFreeSlots = function(b)
		local n = 0
		for s = 1, BAG_SIZE[b] or 0 do
			if not (bags[b] and bags[b][s]) then n = n + 1 end
		end
		return n, 0
	end,
	GetContainerItemInfo = function(b, s)
		local i = bags[b] and bags[b][s]
		if i then
			return { itemID = i.itemID, stackCount = i.stackCount, isLocked = i.isLocked or false, isBound = i.isBound or false }
		end
	end,
	SplitContainerItem = function(b, s, n)
		local i = bags[b] and bags[b][s]
		assert(i and not cursor and n < i.stackCount, "split of a stack larger than n, empty cursor")
		cursor = { split = true, from = i, count = n }
	end,
	PickupContainerItem = function(b, s)
		local i = bags[b] and bags[b][s]
		if cursor and cursor.split then
			assert(not i, "a split goes to an empty slot")
			cursor.from.stackCount = cursor.from.stackCount - cursor.count
			local placed = { itemID = cursor.from.itemID, stackCount = cursor.count, isLocked = true }
			bags[b] = bags[b] or {}
			bags[b][s] = placed
			C_Timer.After(0.25, function() placed.isLocked = false end)
			cursor = nil
		else
			assert(not cursor, "pickup with an item on the cursor")
			assert(i and not i.isLocked, "pickup of an empty or locked slot")
			cursor = { stack = i }
		end
	end,
}
ClickSendMailItemButton = function()
	assert(cursor and cursor.stack, "attach with a whole stack on the cursor")
	cursor.stack.isLocked = true
	attached[#attached + 1] = { itemID = cursor.stack.itemID, count = cursor.stack.stackCount }
	cursor = nil
end
HasSendMailItem = function(i) return attached[i] ~= nil end
GetCursorInfo = function() if cursor then return "item" end end
ClearCursor = function() cursor = nil end
UIErrorsFrame = { AddMessage = function(_, text) redErrors[#redErrors + 1] = text end }
MailFrame = newWidget("Frame")
SendMailFrame = newWidget("Frame")
SendMailNameEditBox = newWidget("EditBox")
SendMailSubjectEditBox = newWidget("EditBox")
SendMailBodyEditBox = newWidget("EditBox")
MailFrameTab_OnClick = function(_, tab) SendMailFrame:SetShown(tab == 2) end

local tocVersion
for line in io.lines("GuildProf/GuildProf.toc") do
	tocVersion = tocVersion or line:match("^## Version: (%S+)")
end
C_AddOns = {
	GetAddOnMetadata = function(name, field)
		if name == "GuildProf" and field == "Version" then return tocVersion end
	end,
}

---------------------------------------------------------------- load

local ns = {}
local files = {}
for line in io.lines("GuildProf/GuildProf.toc") do
	local f = line:match("^([%w\\_]+%.lua)$")
	if f then
		files[#files + 1] = "GuildProf/" .. f:gsub("\\", "/")
	end
end
local onEvent
local realCreate = CreateFrame
CreateFrame = function(kind, ...)
	local w = realCreate(kind, ...)
	local set = w.SetScript
	w.SetScript = function(self, n, f) if n == "OnEvent" then onEvent = f end return set(self, n, f) end
	return w
end
for _, f in ipairs(files) do
	assert(loadfile(f))("GuildProf", ns)
end
CreateFrame = realCreate

local function event(name, ...)
	onEvent(nil, name, ...)
end

local ok, err = pcall(function()
	event("ADDON_LOADED", "GuildProf")
	event("PLAYER_LOGIN")
	runTimers(clock + 3)
	local early = ns.Store.Get(ns.me)
	check(not (early and ns.Codec.DecodeProfs(early.data)[197]), "spellbook still empty at the first scan")
	runTimers(clock + 9) -- the follow-up scan at 10 s

	-- A second member's record arrives over the guild channel.
	local C = ns.Codec
	ns.Store.Put("Bob Jones", 1800000500, C.EncodeProfs({
		[197] = { level = 150, max = 150, ids = C.EncodeIDs({ 2963, 2964, 18560 }) },
		[182] = { level = 112, max = 150 },
	}))

	-- Spellbook scan stored the player's recipes without any window.
	local own = ns.Store.Get(ns.me)
	check(own and C.DecodeProfs(own.data)[197].ids ~= nil, "a later scan stored Tailoring recipes")
	local bs = own and C.DecodeProfs(own.data)[164]
	local bsIds = bs and bs.ids and C.DecodeIDs(bs.ids) or {}
	check(#bsIds == 2, "Blacksmithing recipes kept despite a data minimum above the skill (" .. #bsIds .. ")")

	ns.UI.Toggle()
	check(GuildProfFrame:IsShown(), "window opens")
	runTimers(clock + 1)
end)
check(ok, "load and open: " .. tostring(err))

-- Collect row buttons: Buttons whose entry field is set by refreshList.
local function rows()
	local out = {}
	for _, w in ipairs(created) do
		if rawget(w, "entry") then
			out[#out + 1] = w
		end
	end
	return out
end

ok, err = pcall(function()
	-- The window opens on the first profession with members (Enchanting);
	-- switch to Tailoring like a player would.
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then
			w:Click()
		end
	end
	local kinds = {}
	for _, r in ipairs(rows()) do
		kinds[r.entry.kind] = (kinds[r.entry.kind] or 0) + 1
	end
	check((kinds.header or 0) >= 2, "two section headers")
	check((kinds.member or 0) >= 1, "member rows listed")
	check((kinds.recipe or 0) >= 1, "recipe rows listed")

	-- Hover and click every row kind.
	for _, r in ipairs(rows()) do
		if r:IsShown() then
			r._scripts.OnEnter(r)
		end
	end
	local member, foldHeader
	for _, r in ipairs(rows()) do
		if r.entry.kind == "member" and r.entry.m.owner == "Bob Jones" then member = r end
		if r.entry.kind == "header" and r.entry.key == "members" then foldHeader = r end
	end
	check(member ~= nil, "Bob listed as a tailor")
	member:Click("LeftButton") -- filter to Bob's recipes
	local recipes = 0
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "recipe" then recipes = recipes + 1 end
	end
	check(recipes == 3, "filter shows Bob's 3 recipes (" .. recipes .. ")")
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "member" and r.entry.m.owner == "Bob Jones" then
			r:Click("RightButton")
		end
	end
	check(whispered == "Bob Jones", "right-click whispers")
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "recipe" then r:Click("LeftButton") break end
	end
	foldHeader:Click("LeftButton")
	local members = 0
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "member" then members = members + 1 end
	end
	check(members == 0, "folded section hides members")
end)
check(ok, "rows: " .. tostring(err))

-- Recipe categories: in the profession window's order, foldable, and
-- unfolded while a search is set.
ok, err = pcall(function()
	local C, cats = ns.Codec, ns.RecipeCategories
	local camping, bags = cats[2591][3], cats[2578][3]
	ns.Store.Put("Dana Bags", 1800000700, C.EncodeProfs({
		[197] = { level = 100, max = 150, ids = C.EncodeIDs({ camping, bags }) },
	}))
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "header" and r.entry.key == "recipes" then r:Click("LeftButton") end
	end
	local function shown()
		local out = {}
		for _, r in ipairs(rows()) do
			if r:IsShown() then out[#out + 1] = r.entry end
		end
		return out
	end
	local names, under = {}, {}
	local current
	for _, e in ipairs(shown()) do
		if e.kind == "category" then
			current = e.text:sub(3)
			names[#names + 1] = current
		elseif e.kind == "recipe" then
			under[e.id] = current
		end
	end
	check(table.concat(names, ",") == "Camping,Reagents,Bags", "categories in window order: " .. table.concat(names, ","))
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "category" then
			check(r.text._font == "GameFontNormal" and r.band:IsShown(), "category header: normal font and band")
		elseif r:IsShown() and r.entry.kind == "recipe" then
			check(not r.band:IsShown(), "no band behind a recipe row")
		end
	end
	check(under[camping] == "Camping" and under[bags] == "Bags" and under[2963] == "Reagents", "recipes under their category")
	local function count(id)
		local n = 0
		for _, e in ipairs(shown()) do
			if e.kind == "recipe" and e.id == id then n = n + 1 end
		end
		return n
	end
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "category" and r.entry.key == 2576 then
			r._scripts.OnEnter(r)
			r:Click("LeftButton")
			break
		end
	end
	check(count(2963) == 0 and count(bags) == 1, "a folded category hides only its recipes")
	local searchBox
	for _, w in ipairs(created) do
		if rawget(w, "Instructions") then searchBox = w end
	end
	searchBox:SetText("Spell")
	ns.UI.Refresh()
	check(count(2963) == 1, "a search shows recipes of folded categories")
	searchBox:SetText("")
	ns.UI.Refresh()
	check(count(2963) == 0, "the fold returns when the search is cleared")
end)
check(ok, "categories: " .. tostring(err))

-- Detail: the required skill shows only when the data has a real minimum.
ok, err = pcall(function()
	local function texts()
		local out = {}
		for _, w in ipairs(created) do
			if w._kind == "FontString" and w._shown and type(w._text) == "string" then out[#out + 1] = w._text end
		end
		return table.concat(out, "\n")
	end
	local function pick(sl, id)
		for _, w in ipairs(created) do
			if rawget(w, "sl") == sl then w:Click() end
		end
		for _, r in ipairs(rows()) do
			if r:IsShown() and r.entry.kind == "category" and r.entry.text:sub(1, 1) == "+" then r:Click("LeftButton") end
		end
		for _, r in ipairs(rows()) do
			if r:IsShown() and r.entry.kind == "recipe" and r.entry.id == id then r:Click("LeftButton") return true end
		end
	end
	check(pick(197, 2963), "Tailoring recipe 2963 listed")
	check(not texts():find("Requires Tailoring", 1, true), "no 'Requires (1)' for a minimum of 1")
	check(pick(164, 2675), "Blacksmithing recipe 2675 listed")
	check(texts():find("Requires Blacksmithing (135)", 1, true), "a real minimum is shown")
end)
check(ok, "detail: " .. tostring(err))

-- Recipe order inside a category: the profession window's, highest grey
-- level first, then by name; not alphabetical.
ok, err = pcall(function()
	local C, greyAt = ns.Codec, ns.RecipeGreyAt
	local cat = ns.RecipeCategories[2578]
	local ids = {}
	for i = 3, #cat do ids[#ids + 1] = cat[i] end
	check(#ids >= 4, "Bags category has several recipes")
	ns.Store.Put("Erin Bags", 1800000800, C.EncodeProfs({
		[197] = { level = 150, max = 150, ids = C.EncodeIDs(ids) },
	}))
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then w:Click() end
	end
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "category" and r.entry.text:sub(1, 1) == "+" then r:Click("LeftButton") end
	end
	local shown, current = {}, nil
	for _, r in ipairs(rows()) do
		local e = r:IsShown() and r.entry
		if e and e.kind == "category" then
			current = e.key
		elseif e and e.kind == "recipe" and current == 2578 then
			shown[#shown + 1] = e
		end
	end
	check(#shown == #ids, "every Bags recipe listed (" .. #shown .. "/" .. #ids .. ")")
	local byName = true
	for i = 2, #shown do
		local a, b = shown[i - 1], shown[i]
		local ga, gb = greyAt[a.id] or 0, greyAt[b.id] or 0
		check(ga > gb or (ga == gb and a.name <= b.name),
			("order %s (%s) before %s (%s)"):format(a.id, ga, b.id, gb))
		if a.name > b.name then byName = false end
	end
	check(not byName, "Bags recipes are not in name order")
	check((greyAt[shown[1].id] or 0) >= (greyAt[shown[#shown].id] or 0), "highest level first")
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry == shown[1] then r:Click("LeftButton") break end
	end
end)
check(ok, "recipe order: " .. tostring(err))

-- Shift-click on a reagent links it in the open chat box, or with the auction
-- house open, searches for it there. The player's ask: the Hearthstone works
-- with GuildProf on. Text an addon writes in the client's search box made the
-- client refuse it, so the search must leave that box alone.
ok, err = pcall(function()
	local reagent
	for _, w in ipairs(created) do
		if rawget(w, "check") and rawget(w, "item") and w:IsShown() then reagent = w break end
	end
	check(reagent ~= nil, "a reagent row is shown")
	local realInfo, realPrint = C_Item.GetItemInfo, print
	local said = {}
	C_Item.GetItemInfo = function(item)
		local id = tonumber(item) or item:match("item:(%d+)")
		return "Item " .. id, "|Hitem:" .. id .. "|h[Item " .. id .. "]|h"
	end
	local function click(held)
		searches, said, modifier = {}, {}, held
		print = function(...) said[#said + 1] = table.concat({ ... }, " ") end
		reagent:Click("LeftButton")
		print, modifier = realPrint, nil
	end
	local ah = AuctionHouseFrame
	ah.SearchBar.GetLevelFilterRange = function() return 20, 40 end
	ah.SearchBar.FilterButton.CalculateFiltersArray = function() return { 7 } end
	ah.CategoriesList.GetCategoryFilterData = function() return { { classID = 7 } }, 2 end
	ah.GetCategorySearchContext = function() return 3 end
	ah.GetSortsForContext = function(_, context) return { { sortOrder = context, reverseSort = true } } end

	chatBox:Show()
	click()
	check(chatBox:GetText() == "", "a plain click links nothing")
	click("CHATLINK")
	check(chatBox:GetText() == "|Hitem:" .. reagent.item .. "|h[Item " .. reagent.item .. "]|h", "shift-click links the reagent: " .. chatBox:GetText())
	auctionView("BrowseResultsFrame")
	click("CHATLINK")
	check(#searches == 0, "an open chat box gets the link before the auction house")
	chatBox:Hide()
	chatBox:SetText("")

	click()
	check(#searches == 0, "a plain click searches nothing")
	click("CHATLINK")
	local q = searches[1]
	check(#searches == 1 and q.searchString == "Item " .. reagent.item, "shift-click searches the auction house: " .. tostring(q and q.searchString))
	check(q and q.minLevel == 20 and q.maxLevel == 40 and table.concat(q.filters, " ") == "7 2" and q.itemClassFilters[1].classID == 7
		and q.sorts[1].sortOrder == 3 and q.sorts[1].reverseSort, "with the filters and the sorting the player set there")
	check(#said == 0, "nothing said when the results show: " .. tostring(said[1]))
	for _, view in ipairs({ "ItemBuyFrame", "CommoditiesBuyFrame" }) do
		auctionView(view)
		click("CHATLINK")
		check(#searches == 1 and #said == 1 and said[1]:find("Back", 1, true), view .. ": searches, and says where the results are: " .. tostring(said[1]))
	end
	for _, view in ipairs({ "WoWTokenResults", "ItemSellFrame" }) do
		auctionView(view)
		click("CHATLINK")
		check(#searches == 0, view .. ": no search, its results would not show")
	end
	check(ah.SearchBar.SearchBox:GetText() == "", "nothing written in the client's search box: " .. ah.SearchBar.SearchBox:GetText())
	auctionView(nil)
	C_Item.GetItemInfo = realInfo

	-- Its tooltip says what a shift-click does.
	local hints = {}
	GameTooltip.AddLine = function(_, text) hints[#hints + 1] = text end
	reagent._scripts.OnEnter(reagent)
	GameTooltip.AddLine = nil
	check(#hints == 1 and hints[1]:find("Shift-click", 1, true), "the reagent's tooltip explains the shift-click: " .. tostring(hints[1]))
	-- No string of the window is defined twice: the later one would win.
	local source = io.open("GuildProf/UI/Window.lua"):read("*a")
	local strings = source:match("\nlocal L = (%b{})")
	local seen = {}
	for key in strings:gmatch("\n\t([%u_%d]+) = ") do
		check(not seen[key], "string defined once: " .. key)
		seen[key] = true
	end
	check(seen.SHIFT_HINT and seen.TAUGHT_BY, "the strings table was read")
end)
check(ok, "reagent link: " .. tostring(err))
ns.Store.Remove("Erin Bags")

-- A reagent whose item is not cached shows "..." until the client loads it:
-- ITEM_DATA_LOAD_RESULT, the answer to RequestLoadItemDataByID, redraws it.
ok, err = pcall(function()
	local reagent
	for _, w in ipairs(created) do
		if rawget(w, "check") and rawget(w, "item") and w:IsShown() then reagent = w break end
	end
	check(reagent ~= nil, "a reagent row is shown")
	local realName, item = C_Item.GetItemNameByID, reagent.item
	local loaded
	C_Item.GetItemNameByID = function(id)
		if id == item and not loaded then return nil end
		return realName(id)
	end
	ns.UI.Refresh()
	check(reagent.text:GetText():find("^%.%.%. x"), "uncached reagent shows ...: " .. tostring(reagent.text:GetText()))
	loaded = true
	event("ITEM_DATA_LOAD_RESULT", item, true)
	runTimers(clock + 1)
	C_Item.GetItemNameByID = realName
	check(reagent.text:GetText():find("^Item " .. item .. " x"), "name shown once loaded: " .. tostring(reagent.text:GetText()))
end)
check(ok, "reagent name load: " .. tostring(err))

-- Recipes no member knows: a folded section at the bottom of the list,
-- only recipes an item teaches, in the list's order; the detail names the
-- item and links it. Hidden under a member's filter.
ok, err = pcall(function()
	local C, items, greyAt = ns.Codec, ns.RecipeItems, ns.RecipeGreyAt
	check(items[18455] == 14510 and ns.Recipes[18455][1] == 197, "18455 is a Tailoring recipe taught by item 14510")
	check(items[2963] == nil, "a trainer recipe has no recipe item")
	ns.Store.Put("Finn Bags", 1800000900, C.EncodeProfs({
		[197] = { level = 300, max = 300, ids = C.EncodeIDs({ 18455 }) },
	}))
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then w:Click() end
	end
	local function section()
		local header, list, last = nil, {}, nil
		for _, r in ipairs(rows()) do
			local e = r:IsShown() and r.entry
			if e and e.kind == "header" and e.key == "unknown" then
				header = r
			elseif e and e.kind == "recipe" and e.unknown then
				list[#list + 1] = r
			end
			if e then last = e end
		end
		return header, list, last
	end
	local header, list, last = section()
	check(header ~= nil, "the section header is listed")
	check(#list == 0 and last == header.entry, "folded at first, at the bottom of the list")
	header._scripts.OnEnter(header)
	header:Click("LeftButton")
	header, list = section()
	local n = tonumber(header.entry.text:match("%((%d+)%)"))
	check(n == #list and n > 100, "unfolded: every unknown recipe listed (" .. tostring(n) .. ", " .. #list .. " rows)")
	for i, r in ipairs(list) do
		local e = r.entry
		check(items[e.id] ~= nil and ns.Recipes[e.id][1] == 197, "an item teaches " .. e.id .. ", a Tailoring recipe")
		check(#ns.Index.Crafters(e.id) == 0 and e.id ~= 18455, "nobody knows " .. e.id)
		check(not r.count:GetText():find("%d"), "no crafter count on an unknown recipe: " .. r.count:GetText())
		if i > 1 then
			local p = list[i - 1].entry
			local gp, ge = greyAt[p.id] or 0, greyAt[e.id] or 0
			check(gp > ge or (gp == ge and p.name <= e.name), "order " .. p.id .. " before " .. e.id)
		end
	end
	-- The detail of an unknown recipe names its item; shift-click links it.
	local pick = list[1]
	pick:Click("LeftButton")
	local taught
	for _, w in ipairs(created) do
		if rawget(w, "item") and not rawget(w, "check") and w:IsShown() then taught = w end
	end
	check(taught ~= nil and taught.item == items[pick.entry.id], "the detail shows the recipe item")
	local realInfo, realMod, realHandle = C_Item.GetItemInfo, IsModifiedClick, HandleModifiedItemClick
	local linked
	C_Item.GetItemInfo = function(id) return "Item " .. id, "|Hitem:" .. id .. "|h[Item " .. id .. "]|h" end
	IsModifiedClick = function(what) return what == "CHATLINK" end
	HandleModifiedItemClick = function(link) linked = link return true end
	taught._scripts.OnEnter(taught)
	taught:Click("LeftButton")
	C_Item.GetItemInfo, IsModifiedClick, HandleModifiedItemClick = realInfo, realMod, realHandle
	check(linked ~= nil and linked:find("item:" .. taught.item, 1, true), "shift-click links the recipe item: " .. tostring(linked))
	-- A click on the sources of a recipe dropped by many creatures lists
	-- them all, a second click shortens the list again.
	local long
	for _, r in ipairs(list) do
		local src = ns.RecipeSources[items[r.entry.id]]
		if not long and src and src.d and #src.d > 3 then long = r end
	end
	check(long ~= nil, "an unknown recipe with more than three creatures")
	long:Click("LeftButton")
	local d, L = ns.UI.detail, ns.UI.L
	local count = #ns.RecipeSources[items[long.entry.id]].d
	local function shown(text) return d.where:GetText():find(text, 1, true) ~= nil end
	check(d.whereClick:IsShown() and shown(L.SHOW_ALL) and shown(L.MORE_CREATURES:format(count - 3)) and not shown(L.DROPPED_BY_LIST),
		"three creatures, a count and the hint: " .. d.where:GetText())
	d.whereClick:Click("LeftButton")
	local _, lines = d.where:GetText():gsub("\n  ", "")
	check(shown(L.DROPPED_BY_LIST) and shown(L.SHOW_LESS) and not shown(L.SHOW_ALL) and lines == count,
		"a click lists every creature (" .. lines .. " of " .. count .. "): " .. d.where:GetText())
	d.whereClick:Click("LeftButton")
	check(shown(L.SHOW_ALL) and not shown(L.DROPPED_BY_LIST), "a second click shortens the list")
	d.whereClick:Click("LeftButton")
	local other = list[1] ~= long and list[1] or list[2]
	other:Click("LeftButton")
	check(not shown(L.DROPPED_BY_LIST), "another recipe shows its own sources, short")
	long:Click("LeftButton")
	check(shown(L.DROPPED_BY_LIST), "the listed recipe is still listed in full when selected again")
	d.whereClick:Click("LeftButton")
	-- Where the item comes from: vendors of the player's side first, zones
	-- named by the client from the world point, the origin of the data said.
	local sources = ns.RecipeSources
	check(sources[7114] and sources[7114].v and #sources[7114].v == 2, "item 7114 has two vendors in the data")
	local where
	for _, w in ipairs(created) do
		if w._kind == "FontString" and w._shown and type(w._text) == "string" and w._text:find("Classic data", 1, true) then where = w end
	end
	check(where == nil or not where._text:find("Sold by Wenna", 1, true), "another recipe's sources are not shown")
	local realC, realV, realF = C_Map, CreateVector2D, UnitFactionGroup
	CreateVector2D = function(x, y) return { x = x, y = y } end
	C_Map = {
		GetMapPosFromWorldPos = function(continent, pos, map) return map, { x = pos.x, y = pos.y } end,
		GetMapInfoAtPosition = function(map, x, y) return { name = "Zone " .. map .. " " .. x } end,
	}
	UnitFactionGroup = function() return "Alliance" end
	local azure
	for _, r in ipairs(list) do
		if r.entry.id == 3854 then azure = r end
	end
	check(azure ~= nil and items[3854] == 7114, "Azure Silk Gloves (3854, item 7114) is listed")
	check(azure.count:GetText():find(ns.UI.L.TAG_VENDOR, 1, true), "its row says Vendor: " .. tostring(azure.count:GetText()))
	azure:Click("LeftButton")
	local text
	for _, w in ipairs(created) do
		if w._kind == "FontString" and w._shown and type(w._text) == "string" and w._text:find("Sold by", 1, true) then text = w._text end
	end
	C_Map, CreateVector2D, UnitFactionGroup = realC, realV, realF
	check(text ~= nil, "the detail says where the item is sold")
	local wenna, kireena = text:find("Sold by Wenna Silkbeard, Zone 1415 -2859", 1, true), text:find("Sold by Kireena, Zone 1414 -1153", 1, true)
	check(wenna and kireena and wenna < kireena, "own side's vendor first, zones from the client: " .. text)
	check(text:find("Wenna Silkbeard, Zone 1415 -2859 (Alliance)", 1, true), "the side is noted, and no limited stock where this client showed none")
	check(text:find(ns.UI.L.WHERE_CLASSIC, 1, true) and not text:find("ForeverDB", 1, true), "the Classic caveat is said, and no source is named")
	-- The pane is as tall as what it draws, and another recipe starts at its top.
	local pane = ns.UI.detail
	local _, breaks = text:gsub("\n", "")
	check(pane:GetHeight() >= 36 + 3 * 22 + (breaks + 1) * 12 + 100, "the pane is tall enough for its lines: " .. tostring(pane:GetHeight()))
	pane.scroll:SetVerticalScroll(80)
	ns.UI.Refresh()
	check(pane.scroll:GetVerticalScroll() == 80, "a redraw of the same recipe keeps the scroll position")
	list[1]:Click("LeftButton")
	check(pane.scroll:GetVerticalScroll() == 0, "another recipe starts at the top")
	-- A known recipe shows no recipe item.
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "category" and r.entry.text:sub(1, 1) == "+" then r:Click("LeftButton") end
	end
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "recipe" and r.entry.id == 18455 then r:Click("LeftButton") break end
	end
	check(not taught:IsShown(), "no recipe item under a known recipe")
	-- A member's filter hides the section; clearing it brings it back.
	for _, r in ipairs(rows()) do
		local e = r:IsShown() and r.entry
		if e and e.kind == "header" and e.key == "members" and e.text:sub(1, 1) == "+" then r:Click("LeftButton") end
	end
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "member" and r.entry.m.owner == "Finn Bags" then r:Click("LeftButton") break end
	end
	check(section() == nil, "hidden under a member's filter")
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "member" and r.entry.m.owner == "Finn Bags" then r:Click("LeftButton") break end
	end
	header = section()
	check(header ~= nil, "back when the filter is cleared")
	header:Click("LeftButton")
	header, list = section()
	check(#list == 0, "folded again")
end)
check(ok, "unknown recipes: " .. tostring(err))

-- Merchants: a recipe item on sale is remembered with its vendor, and the
-- detail then says where it was seen, without the note on Classic data.
-- Other items, secret GUIDs and units that are not creatures leave nothing.
ok, err = pcall(function()
	local items = ns.RecipeItems
	-- The checks below need a recipe item the data says nothing about.
	ns.RecipeSources[254681] = nil
	check(items[12062] == 254681, "item 254681 teaches 12062")
	check(ns.RecipeItemAlts[18160] == 7678, "item 18160 is another item for 7678's recipe")
	local stock = { { 254681, -1 }, { 2589, -1 }, { 18160, 1 } }
	GetMerchantNumItems = function() return #stock end
	GetMerchantItemID = function(i) return stock[i][1] end
	C_MerchantFrame = { GetItemInfo = function(i) return { numAvailable = stock[i][2] } end }
	local realC, realName = C_Map, UnitName
	C_Map = {
		GetBestMapForUnit = function() return 1453 end,
		GetMapInfo = function(id) return { name = "Map " .. id } end,
	}
	UnitName = function(unit) return unit == "npc" and "Tess Threadbare" or realName(unit) end
	local secret = {}
	issecretvalue = function(v) return v == secret end
	UnitGUID = function() return secret end
	event("MERCHANT_SHOW")
	check(ns.db.seen == nil, "a secret GUID records nothing")
	UnitGUID = function() return "Player-1-0000ABCD" end
	event("MERCHANT_SHOW")
	check(ns.db.seen == nil, "a unit that is not a creature records nothing")
	UnitGUID = function() return "Creature-0-4444-0-55-90123-0000ABCDEF" end
	event("MERCHANT_SHOW")
	event("MERCHANT_UPDATE")
	local seen = ns.db.seen
	check(seen and seen[254681] and seen[254681][90123], "the recipe item is remembered under its vendor")
	local s = seen[254681][90123]
	check(s.name == "Tess Threadbare" and s.map == 1453 and s.limited == nil and type(s.at) == "number", "name, map, unlimited stock, time")
	check(seen[7678] and seen[7678][90123] and seen[7678][90123].limited == true and seen[18160] == nil,
		"another item for the recipe is kept under the listed item, limited stock noted")
	check(seen[2589] == nil, "an item that teaches no recipe is ignored")
	check(ns.db.diag.merchant == "npc 90123 Tess Threadbare: 2 recipe items of 3", "diag.merchant: " .. tostring(ns.db.diag.merchant))
	runTimers(clock + 1)
	-- What the account saw becomes the character's shared record, and a
	-- guildmate's record shows its vendors after the player's own.
	local own = ns.Seen.Get(ns.me)
	local vendors = own and ns.Seen.Decode(own.data)
	check(vendors and #vendors == 1 and vendors[1].npc == 90123 and vendors[1].name == "Tess Threadbare"
		and #vendors[1].items == 2 and vendors[1].limited[7678] and not vendors[1].limited[254681],
		"the sightings are the character's record for the guild: " .. tostring(own and own.data))
	local rev = own.rev
	event("MERCHANT_SHOW")
	check(ns.Seen.Get(ns.me).rev == rev, "the same window read again changes nothing")
	check(ns.Seen.Put("Bob Jones", 5, ns.Seen.Encode({ [254681] = { [90555] = { name = "Guild Vendor", map = 1411, limited = true },
		[90123] = { name = "Tess Threadbare", map = 1453 } } })), "a guildmate's record is stored")
	ns.Seen.Fold("Bob Jones")
	local lines = table.concat(ns.UI.SourceLines(254681), "\n")
	local mine, theirs = lines:find("Sold by Tess Threadbare, Map 1453 (|cff40c040" .. ns.UI.L.SEEN .. "|r)", 1, true),
		lines:find("Sold by Guild Vendor, Map 1411 (" .. ns.UI.L.LIMITED .. ", |cff40c040" .. ns.UI.L.SEEN_GUILD .. "|r)", 1, true)
	check(mine and theirs and mine < theirs and select(2, lines:gsub("Tess Threadbare", "")) == 1,
		"own sightings first, a guildmate's vendor after with its mark, no vendor twice: " .. lines)
	ns.db.seen[254681] = nil
	check(ns.UI.SourceTag(254681) == ns.UI.L.TAG_VENDOR
		and table.concat(ns.UI.SourceLines(254681), "\n"):find("Sold by Tess Threadbare, Map 1453 (|cff40c040" .. ns.UI.L.SEEN_GUILD, 1, true),
		"a vendor only guildmates saw: the row says Vendor, the line says who saw it")
	ns.db.seen[254681] = { [90123] = s }
	ns.Seen.Remove("Bob Jones")
	-- The list row and the detail of the recipe now name the vendor.
	local row
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then w:Click() end
	end
	for _, r in ipairs(rows()) do
		local e = r:IsShown() and r.entry
		if e and e.kind == "header" and e.key == "unknown" and e.text:sub(1, 1) == "+" then r:Click("LeftButton") end
	end
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "recipe" and r.entry.id == 12062 then row = r end
	end
	check(row ~= nil, "12062 is in the unknown section")
	check(row.count:GetText():find(ns.UI.L.TAG_VENDOR, 1, true), "its row says Vendor: " .. tostring(row.count:GetText()))
	row:Click("LeftButton")
	local text
	for _, w in ipairs(created) do
		if w._kind == "FontString" and w._shown and type(w._text) == "string" and w._text:find("Sold by", 1, true) then text = w._text end
	end
	check(text and text:find("Sold by Tess Threadbare, Map 1453 (", 1, true) and text:find(ns.UI.L.SEEN, 1, true),
		"the detail names the vendor seen in game: " .. tostring(text))
	check(text and not text:find(ns.UI.L.WHERE_CLASSIC, 1, true), "no note on Classic data for a vendor seen in game")
	for _, r in ipairs(rows()) do
		local e = r:IsShown() and r.entry
		if e and e.kind == "header" and e.key == "unknown" then r:Click("LeftButton") end
	end
	C_Map, UnitName = realC, realName
	GetMerchantNumItems, GetMerchantItemID, C_MerchantFrame, UnitGUID, issecretvalue = nil, nil, nil, nil, nil
	ns.db.seen = nil
end)
check(ok, "merchants: " .. tostring(err))

-- Every kind of source of the data reads as a line: reputation and event
-- of a vendor, a vendor of another item teaching the recipe, trainers,
-- chests with their place, pickpocketing, fishing.
ok, err = pcall(function()
	local realC, realV, realF, realLabel = C_Map, CreateVector2D, UnitFactionGroup, FACTION_STANDING_LABEL6
	CreateVector2D = function(x, y) return { x = x, y = y } end
	C_Map = {
		GetMapPosFromWorldPos = function(continent, pos, map) return map, { x = pos.x, y = pos.y } end,
		GetMapInfoAtPosition = function(map, x, y) return { name = "Zone " .. map } end,
		GetMapInfo = function(id) return { name = "Map " .. id } end,
	}
	UnitFactionGroup = function() return "Horde" end
	local function where(item)
		local lines, fromData = ns.UI.SourceLines(item)
		return table.concat(lines, "\n"), fromData
	end
	local function notes(item)
		local _, fromData = ns.UI.SourceLines(item)
		return table.concat(ns.UI.SourceNotes(item, fromData), "\n")
	end
	local function has(item, text, what)
		local got, fromData = where(item)
		check(got:find(text, 1, true) and fromData, what .. ": " .. got)
	end
	has(17017, "Sold by Lokhtos Darkbargainer, Blackrock Depths (limited stock, Thorium Brotherhood - Honored)",
		"the standing a vendor asks for, in English without the client's word")
	FACTION_STANDING_LABEL6 = "Honore"
	has(17017, "Thorium Brotherhood - Honore)", "the standing in the client's word")
	FACTION_STANDING_LABEL6 = realLabel
	has(17200, "Sold by Khole Jinglepocket, Zone 1415 (Feast of Winter Veil, Classic data)",
		"a vendor of an event says so, and that this client has not shown it")
	has(15742, "Sold by Meilosh, Zone 1414 (Timbermaw Hold - Friendly, Classic data)", "the vendor of another item teaching the recipe")
	has(15742, "Dropped by Mushgog", "next to the item's own drops")
	has(7678, "(Rogue only)", "a vendor for one class says so")
	has(7678, "Quest: Klaven's Tower", "with the quests that reward the other item")
	has(22703, "Taught by Master Craftsman Omarion, Naxxramas (Argent Dawn - Exalted)", "a recipe taught by a creature")
	has(7192, "Taught by Nixx Sprocketspring, Zone 1414\nTaught by Vazario Linkgrease, Zone 1414", "one line per trainer")
	has(4609, "Taught by Slagg, Zone 1415 (Horde)", "a trainer's side")
	local text = where(2554)
	check(text == ns.UI.L.TRAINERS, "many trainers: one line, no names: " .. text)
	has(11614, "Found in Blacksmithing Plans (Blackrock Depths)", "a chest next to the creatures, with its place")
	has(11614, "Dropped by Molten War Golem (Blackrock Depths)", "the creatures stay")
	has(2598, "Pickpocketed from Burly Rockjaw Trogg (Zone 1415)", "pickpocketing")
	has(10606, "Fished in Zul'Farrak", "fishing")
	has(10606, "Found in Gnome Engineer's Renewal Gift, Ancient Treasure", "containers without a place")
	-- What the second source adds: vendors of this client with their map and
	-- price, a faction without a standing, vendors seen on this client
	-- before the others, and what each entry says about its origin.
	has(249532, "Sold by Beneris, Map 1413 (Horde, 240 Merchant's Favor)", "a vendor of this client: map, side and price")
	local favor = where(249532)
	check(favor:find("Beneris", 1, true) < favor:find("|cff808080Sold by Alynsia, Map 1433 (Alliance, 240 Merchant's Favor)|r", 1, true),
		"the other side's vendor after, greyed: " .. favor)
	check(notes(249532) == ns.UI.L.WHERE_UNSURE, "an entry not confirmed says so: " .. notes(249532))
	has(276928, "Sold by Vayn Moongaze, Map 2521 (Nightclaw Druids)", "a faction whose standing is not known")
	check(notes(276928) == "", "an entry built for this client alone has no note: " .. notes(276928))
	local camp = where(273106)
	check(camp:find("Shadetooth (Excavation Site: Wetlands)", 1, true) and not camp:find("Sold by", 1, true),
		"a vendor of the public test realm is left out, the boss keeps its dungeon: " .. camp)
	local only = where(275586)
	check(only:find("Sold by Aendel Windspear", 1, true) and only:find("Cenarion Circle - Friendly", 1, true) and notes(275586) == "",
		"an entry of neither ForeverDB nor the Classic world has no note: " .. only .. " / " .. notes(275586))
	local gear = where(14639)
	local fradd, namdo = gear:find("Sold by Fradd Swiftgear", 1, true), gear:find("Sold by Namdo Bizzfizzle[^\n]*Classic data%)")
	check(fradd and namdo and fradd < namdo, "vendors seen on this client first, the others marked: " .. gear)
	local dawn = where(13482)
	check(dawn:find("Sold by Argent Quartermaster Hasana", 1, true) and not dawn:find("Classic data", 1, true),
		"a vendor players saw in game is not marked: " .. dawn)
	check(notes(13482) == ns.UI.L.WHERE_CLASSIC, "an entry partly from the Classic world carries the caveat: " .. notes(13482))
	check(notes(5974) == ns.UI.L.WHERE_CLASSIC, "an entry of the Classic world alone: " .. notes(5974))
	ns.RecipeSources[-1] = { w = true, s = 2 }
	check(where(-1) == ns.UI.L.WORLD_DROP_ANY, "creatures that are not named: " .. where(-1))
	ns.RecipeSources[-1] = nil
	-- A long list of creatures: three named and a count, every one on its
	-- own line when listed in full.
	local short, _, cut = ns.UI.SourceLines(251340)
	local n = ns.RecipeSources[251340].n
	check(n > 3 and #ns.RecipeSources[251340].d == n and cut and #short == 2
		and short[1]:find("^Dropped by [^,]+, [^,]+, [^,]+$") and short[2] == ns.UI.L.MORE_CREATURES:format(n - 3),
		"three creatures and a count: " .. table.concat(short, " / "))
	local long, _, still = ns.UI.SourceLines(251340, true)
	check(not still and #long == n + 1 and long[1] == ns.UI.L.DROPPED_BY_LIST and long[n + 1]:find("^  %S"),
		"listed in full, one creature per line: " .. #long .. " lines")
	-- An entry that comes from neither ForeverDB nor the Classic world: the
	-- boss with its dungeon, and no line about the data.
	has(273116, "Dropped by Nanaya (The Shaper's Terrace)", "a boss is placed in its dungeon")
	check(ns.RecipeSources[273116].s == 4 and notes(273116) == "", "no credit and no caveat on such an entry: " .. notes(273116))
	check(ns.UI.SourceTag(251340) == ns.UI.L.TAG_DROP and ns.UI.SourceTag(5974) == ns.UI.L.TAG_WORLD,
		"their row says Drop, a world drop with levels says so: " .. ns.UI.SourceTag(251340) .. ", " .. ns.UI.SourceTag(5974))
	check(where(241651) == ns.UI.L.TRAINERS .. " (Horde)", "profession trainers of one side: " .. where(241651))
	check(where(251332) == ns.UI.L.TRAINERS, "profession trainers of both sides: " .. where(251332))
	-- A vendor seen in game keeps its mark apart from the data's fields.
	ns.db.seen = { [17017] = { [12944] = { name = "Lokhtos Darkbargainer", map = 1453, limited = true, at = 1 } } }
	local seenText, fromData = where(17017)
	local _, rows = seenText:gsub("Sold by", "")
	check(rows == 1 and seenText:find("Thorium Brotherhood - Honored, |cff40c040" .. ns.UI.L.SEEN, 1, true) and fromData,
		"a vendor seen in game shows once, with the standing of the data, which counts as data: " .. seenText)
	ns.db.seen = { [7114] = { [9636] = { name = "Kireena", map = 1441, at = 1 }, [2679] = { name = "Wenna Silkbeard", map = 1437, at = 1 } } }
	check(notes(7114) == "", "no note when every vendor of the data was seen in game: " .. notes(7114))
	ns.db.seen = { [7114] = { [1] = { name = "Somebody", map = 1453, at = 1 } } }
	local _, plain = where(254681)
	check(not plain and notes(254681) == "", "an item without data has no line from the data, and no note")
	ns.db.seen = nil
	C_Map, CreateVector2D, UnitFactionGroup = realC, realV, realF
end)
check(ok, "source lines: " .. tostring(err))

-- Wishlist: the star of a recipe row puts the recipe in the character's
-- own wishlist record; only recipes no guild member knows carry the star;
-- a profession's own list gains no section; a merchant that sells a wished
-- recipe is announced once.
ok, err = pcall(function()
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then w:Click() end
	end
	local function unfold()
		for _, r in ipairs(rows()) do
			local e = r:IsShown() and r.entry
			if e and (e.kind == "category" or (e.kind == "header" and e.key == "unknown")) and e.text:sub(1, 1) == "+" then
				r:Click("LeftButton")
			end
		end
	end
	local function headers()
		local order = {}
		for _, r in ipairs(rows()) do
			local e = r:IsShown() and r.entry
			if e and e.kind == "header" then order[#order + 1] = e.key end
		end
		return table.concat(order, ",")
	end
	local function row(id)
		for _, r in ipairs(rows()) do
			if r:IsShown() and r.entry.kind == "recipe" and r.entry.id == id then return r end
		end
	end
	unfold()
	check(ns.Wish.Get(ns.me) == nil, "no wishlist record while nothing is wished")
	local before = headers()
	-- Two more recipes an item teaches and nobody knows: Tailoring, Blacksmithing.
	local cloth, smithing
	for id in pairs(ns.RecipeItems) do
		local sl = ns.Recipes[id] and ns.Recipes[id][1]
		if #ns.Index.Crafters(id) == 0 and id ~= 12062 then
			if sl == 197 and (not cloth or id < cloth) then cloth = id end
			if sl == 164 and (not smithing or id < smithing) then smithing = id end
		end
	end
	local known = row(cloth)
	check(known ~= nil and known.star:IsShown(), "a recipe nobody in the guild knows carries the star")
	check(row(18455) ~= nil and not row(18455).star:IsShown(), "a recipe another member knows does not")
	check(row(2963) ~= nil and not row(2963).star:IsShown(), "nor one the character knows")
	known.star._scripts.OnEnter(known.star)
	known.star:Click("LeftButton")
	check(ns.Wishes.Has(cloth) and ns.Codec.DecodeIDs(ns.Wish.Get(ns.me).data)[1] == cloth,
		"the star puts the recipe in the character's wishlist record")
	ns.UI.ToggleWish(12062)
	ns.UI.ToggleWish(smithing)
	check(headers() == before and before == "members,recipes,unknown", "a profession's list gains no wishlist section: " .. headers())
	local shown = 0
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "recipe" and (r.entry.id == cloth or r.entry.id == 12062) then shown = shown + 1 end
	end
	check(shown == 2, "each wished recipe shows once, in the unknown section (" .. shown .. ")")
	for _, r in ipairs(rows()) do
		local e = r:IsShown() and r.entry
		if e then
			check(r.star:IsShown() == (e.kind == "recipe" and #ns.Index.Crafters(e.id) == 0),
				"stars only on recipes nobody knows: " .. e.kind .. " " .. tostring(e.id))
		end
	end

	-- A merchant selling the wished recipe's item: one chat line.
	local stock = { { 254681, -1 } }
	GetMerchantNumItems = function() return #stock end
	GetMerchantItemID = function(i) return stock[i][1] end
	GetMerchantItemLink = function(i) return "[Item " .. stock[i][1] .. "]" end
	C_MerchantFrame = { GetItemInfo = function() return { numAvailable = -1 } end }
	UnitGUID = function() return "Creature-0-4444-0-55-90123-0000ABCDEF" end
	local realName = UnitName
	UnitName = function(unit) return unit == "npc" and "Tess Threadbare" or realName(unit) end
	local realPrint, out = print, {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	event("MERCHANT_SHOW")
	event("MERCHANT_UPDATE")
	print = realPrint
	UnitName = realName
	GetMerchantNumItems, GetMerchantItemID, GetMerchantItemLink, C_MerchantFrame, UnitGUID = nil, nil, nil, nil, nil
	check(#out == 1 and out[1]:find("Tess Threadbare sells [Item 254681], on your wishlist.", 1, true),
		"announced once: " .. #out .. " " .. tostring(out[1]))
	runTimers(clock + 1)

	-- The wishlist entry of the left column: every wish, grouped by profession.
	local tab
	for _, w in ipairs(created) do
		if rawget(w, "sl") == "wish" then tab = w end
	end
	check(tab ~= nil and tab.text:GetText():find("^Wishlist  .*3"), "the entry counts every wish: " .. tostring(tab and tab.text:GetText()))
	tab._scripts.OnEnter(tab)
	tab:Click()
	local groups, under, current = {}, {}, nil
	for _, r in ipairs(rows()) do
		local e = r:IsShown() and r.entry
		if e and e.kind == "category" then
			current = e.text:sub(3)
			groups[#groups + 1] = current .. ":" .. e.count
		elseif e and e.kind == "recipe" then
			under[e.id] = current
		elseif e then
			check(false, "only groups and recipes in the wishlist entry: " .. e.kind)
		end
	end
	check(table.concat(groups, ",") == "Blacksmithing:1,Tailoring:2", "one group per profession, in the column's order: " .. table.concat(groups, ","))
	check(under[smithing] == "Blacksmithing" and under[cloth] == "Tailoring" and under[12062] == "Tailoring", "recipes under their profession")
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "recipe" and r.entry.id == smithing then r:Click("LeftButton") r.star:Click("LeftButton") break end
	end
	check(not ns.Wishes.Has(smithing), "the star removes a wish from there too")
	ns.UI.ToggleWish(12062)
	ns.UI.ToggleWish(cloth)
	local note
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "note" then note = r.entry.text end
	end
	check(note == ns.UI.L.WISH_EMPTY, "an empty wishlist says how to fill it")
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then w:Click() end
	end
	check(next(ns.Wishes.Mine()) == nil and ns.Wish.Get(ns.me).data == "", "removing the last wish leaves an empty record")

	-- A full list takes no more.
	local many, extra = {}, nil
	for id in pairs(ns.Recipes) do
		if not spellbook[id] then
			if #many < ns.Wish.MAX then many[#many + 1] = id else extra = id break end
		end
	end
	ns.Sync.SetWish(many)
	out = {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	ns.UI.ToggleWish(extra)
	print = realPrint
	check(not ns.Wishes.Has(extra) and #out == 1 and out[1]:find("holds 100 recipes at most", 1, true), "a full wishlist refuses one more: " .. tostring(out[1]))
	ns.UI.ToggleWish(many[1])
	check(not ns.Wishes.Has(many[1]) and ns.Wishes.Has(many[2]), "and still lets one go")
	ns.Sync.SetWish({})

	-- A wish ends when a guild member knows the recipe: the character
	-- learning it, or another member's record arriving with it.
	ns.UI.ToggleWish(cloth)
	ns.UI.ToggleWish(12062)
	local unlearned = ns.Store.Get(ns.me).data
	spellbook[cloth] = true
	out = {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	event("NEW_RECIPE_LEARNED")
	runTimers(clock + 4)
	print = realPrint
	check(not ns.Wishes.Has(cloth) and ns.Wishes.Has(12062), "a learned recipe leaves the wishlist, the others stay")
	check(#out == 1 and out[1]:find("Spell " .. cloth .. " is now known in the guild: removed from your wishlist.", 1, true),
		"said once: " .. tostring(out[1]))
	check(row(cloth) ~= nil and not row(cloth).star:IsShown(), "and its row loses the star")
	-- Back to the record from before (a scan only ever adds recipes).
	spellbook[cloth] = nil
	ns.Sync.SetOwn(ns.Codec.DecodeProfs(unlearned))
	runTimers(clock + 4)
	check(row(cloth).star:IsShown(), "unknown again for the tests that follow")

	local bob = ns.Store.Get("Bob Jones")
	local profs = ns.Codec.DecodeProfs(bob.data)
	profs[197].ids = ns.Codec.EncodeIDs({ 2963, 2964, 18560, 12062 })
	out = {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	ns.Comm.OnMessage("GuildProf", "zz.1.1:RBob Jones\t" .. ns.Codec.ToB36(bob.rev + 1) .. "\t" .. ns.Codec.EncodeProfs(profs), "GUILD", "Bob Jones")
	runTimers(clock + 4)
	print = realPrint
	check(not ns.Wishes.Has(12062) and #out == 1 and out[1]:find("Spell 12062 is now known in the guild", 1, true),
		"a member's record with the recipe ends the wish: " .. tostring(out[1]))
	ns.Comm.OnMessage("GuildProf", "zy.1.1:RBob Jones\t" .. ns.Codec.ToB36(bob.rev + 2) .. "\t" .. bob.data, "GUILD", "Bob Jones")
	runTimers(clock + 4)
	check(#ns.Index.Crafters(12062) == 0, "Bob's record is back to what it was")
	ns.db.seen = nil
end)
check(ok, "wishlist: " .. tostring(err))

-- Other members' wishlists, each arriving as its owner's guild message:
-- the wishlist entry lists what anyone wants and names who; the detail,
-- the tooltip of the teaching item and a loot roll do too. A wish stops
-- showing once a member knows the recipe.
ok, err = pcall(function()
	local C = ns.Codec
	local extras = { "Gil Demo", "Hana Demo", "Ivo Demo" }
	for _, name in ipairs(extras) do
		ns.Store.Put(name, 1800001000, C.EncodeProfs({ [185] = { level = 10, max = 75 } }))
	end
	ns.UI.ToggleWish(12062)
	runTimers(clock + 3)
	local realPrint, out = print, {}
	-- Recipes an item teaches and nobody knows, besides the player's wish.
	local u = {}
	for id in pairs(ns.RecipeItems) do
		if ns.Recipes[id] and ns.IsTracked(ns.Recipes[id][1]) and #ns.Index.Crafters(id) == 0 and id ~= 12062 then u[#u + 1] = id end
	end
	table.sort(u)
	local function hear(member, rev, ids)
		for _, text in ipairs(ns.Comm.Frame("r" .. member .. "\t" .. C.ToB36(rev) .. "\t" .. C.EncodeIDs(ids))) do
			ns.Comm.OnMessage("GuildProf", text, "GUILD", member)
		end
	end
	local function wishRows()
		local list, note = {}, nil
		for _, r in ipairs(rows()) do
			local e = r:IsShown() and r.entry
			if e and e.kind == "recipe" then list[#list + 1] = r end
			if e and e.kind == "note" then note = e.text end
		end
		return list, note
	end
	local tab
	for _, w in ipairs(created) do
		if rawget(w, "sl") == "wish" then tab = w end
	end

	hear("Gil Demo", 1, { u[1], u[2], u[6] })
	hear("Hana Demo", 1, { u[6], u[3] })
	hear("Ivo Demo", 1, { u[4], 12062 })
	hear("Bob Jones", 1, { u[5] })
	hear("Bob Jones", 2, {})
	runTimers(clock + 1)
	check(table.concat(ns.Wish.Owners(), ",") == "Alice,Bob Jones,Gil Demo,Hana Demo,Ivo Demo",
		"each list is kept under its sender: " .. table.concat(ns.Wish.Owners(), ","))
	check(ns.Wish.Get("Bob Jones").data == "", "a list its owner emptied stays empty")
	local ids, two = 0, nil
	for id, list in pairs(ns.Wish.All()) do
		ids = ids + 1
		if #list == 2 and id ~= 12062 then two = id end
	end
	check(ids >= 6 and two ~= nil, "several recipes, one wanted by two members (" .. ids .. ")")
	local _, sharing = ns.Wishes.WantedBy(12062)
	check(#sharing == 1, "the player's own wish is on a member's list too")

	tab:Click()
	local list = wishRows()
	check(#list == ids and tab.text:GetText():find("  |cffaaaaaa" .. ids .. "|r", 1, true),
		"the entry lists and counts every wished recipe: " .. #list .. " rows, " .. tab.text:GetText())
	local known, unknown = 0, 0
	for _, r in ipairs(list) do
		local e = r.entry
		if e.unknown then unknown = unknown + 1 else known = known + 1 end
		check(e.wanters[1] and r.count:GetText():find(e.wanters[1], 1, true), "a row names who wants it")
		check(e.own == (e.id == 12062), "the player's own wishes are told apart")
		if e.id == two then
			check(r.count:GetText() == "|cffaaaaaa" .. e.wanters[1] .. " +1|r", "two wanters: " .. r.count:GetText())
		end
	end
	check(known == 0 and unknown == #list, ("only recipes nobody knows (%d known, %d unknown)"):format(known, unknown))
	local d = ns.UI.detail
	for _, r in ipairs(list) do
		if r.entry.id == 12062 then r:Click("LeftButton") end
	end
	local other = sharing[1]
	check(d.wantedTitle:IsShown() and d.wanted:IsShown() and d.wanted:GetText():find("^You, |c%x+" .. other .. "|r$"),
		"the detail names the player and the member: " .. tostring(d.wanted:GetText()))
	check(d.where:IsShown() and d.wantedTitle._point[2] == d.where, "under where to find the recipe")
	for _, r in ipairs(list) do
		if r.entry.id == two then r:Click("LeftButton") end
	end
	local a, b = unpack(ns.Wish.Wanters(two))
	check(d.wanted:GetText():find(a, 1, true) and d.wanted:GetText():find(b, 1, true) and not d.wanted:GetText():find("You", 1, true),
		"both members named, not the player: " .. tostring(d.wanted:GetText()))
	check(d.where:IsShown() and d.wantedTitle._point[2] == d.where, "under where to find a recipe nobody knows")

	-- The tooltip of the item that teaches a wished recipe names who wishes
	-- it; other items, other tooltips and secret IDs get no line.
	local lines = {}
	GameTooltip.AddLine = function(_, text) lines[#lines + 1] = text end
	local post = tooltipPostCall[Enum.TooltipDataType.Item]
	check(post ~= nil, "an item tooltip post-call is registered")
	post(GameTooltip, { id = 254681 })
	check(#lines == 2 and lines[1] == " " and lines[2] == "|A:auctionhouse-icon-favorite:14:14|a GuildProf wishlist: you, " .. other,
		"the tooltip line, starred and set apart: " .. tostring(lines[2]))
	post(GameTooltip, { id = 2589 })
	local another = newWidget("GameTooltip")
	another.AddLine = GameTooltip.AddLine
	post(another, { id = 254681 })
	issecretvalue = function(v) return v == 254681 end
	post(GameTooltip, { id = 254681 })
	issecretvalue = nil
	check(#lines == 2, "no line for another item, another tooltip or a secret ID (" .. #lines .. ")")
	GameTooltip.AddLine = nil

	-- A loot roll on that item: one chat line; none for another item.
	local link = "|cffffffff|Hitem:254681::::::::60:::::|h[Pattern: Bottomless Bag]|h|r"
	GetLootRollItemLink = function(rollID) return rollID == 7 and link or "|cffffffff|Hitem:2589::::|h[Linen Cloth]|h|r" end
	out = {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	event("START_LOOT_ROLL", 7, 60000)
	event("START_LOOT_ROLL", 8, 60000)
	print = realPrint
	GetLootRollItemLink = nil
	check(#out == 1 and out[1]:find(link .. " is on the wishlist of you, " .. other .. ".", 1, true), "the roll is announced: " .. tostring(out[1]))

	-- A member's record with a wished recipe: the wish no longer shows.
	local profession = ns.Recipes[two][1]
	ns.Store.Put("Hana Demo", 1800002000, C.EncodeProfs({ [profession] = { level = 300, max = 300, ids = C.EncodeIDs({ two }) } }))
	ns.UI.Refresh()
	local _, nobody = ns.Wishes.WantedBy(two)
	local still
	for _, r in ipairs(wishRows()) do
		if r.entry.id == two then still = true end
	end
	check(#nobody == 0 and not still and #ns.Wish.Wanters(two) == 2, "a wish for a recipe a member now knows is hidden, not deleted")
	lines = {}
	GameTooltip.AddLine = function(_, text) lines[#lines + 1] = text end
	post(GameTooltip, { id = ns.RecipeItems[two] })
	GameTooltip.AddLine = nil
	check(#lines == 0, "and its item's tooltip says nothing")

	-- The members' lists gone: the entry is the player's own again.
	for _, name in ipairs({ "Gil Demo", "Hana Demo", "Ivo Demo", "Bob Jones" }) do
		ns.Wish.Remove(name)
		ns.Sync.heard[name] = nil
	end
	ns.UI.Refresh()
	list = wishRows()
	check(#list == 1 and list[1].entry.id == 12062 and list[1].count:GetText() == "", "the entry is back to the player's own wish")
	list[1]:Click("LeftButton")
	check(d.wanted:IsShown() and d.wanted:GetText() == "You", "the detail names the player alone: " .. tostring(d.wanted:GetText()))
	ns.UI.ToggleWish(12062)
	local _, note = wishRows()
	check(note == ns.UI.L.WISH_EMPTY and not d.wanted:IsShown(), "nothing wished: the note, and no wanted line")

	for _, name in ipairs(extras) do ns.Store.Remove(name) end
	runTimers(clock + 3)
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then w:Click() end
	end
end)
check(ok, "members' wishlists: " .. tostring(err))

-- The left column fits the window: on the guild frame the window is
-- shorter, and its entries move closer instead of running into the member
-- count below them.
ok, err = pcall(function()
	local entries = {}
	for _, w in ipairs(created) do
		if rawget(w, "sl") then entries[#entries + 1] = w end
	end
	check(#entries == 13 and entries[1].sl == "wish", "13 entries, the wishlist first")
	local function bottom()
		local last = entries[#entries]
		return -last._point[3] + last:GetHeight()
	end
	for _, height in ipairs({ 500, 430, 400 }) do
		GuildProfFrame:SetHeight(height)
		ns.UI.Refresh()
		check(bottom() <= height - 36, ("height %d: the last entry ends at %d"):format(height, bottom()))
		for i = 2, #entries do
			check(-entries[i]._point[3] >= -entries[i - 1]._point[3] + entries[i - 1]:GetHeight(), "entries do not overlap")
		end
	end
	GuildProfFrame:SetHeight(500)
	ns.UI.Refresh()
	check(entries[2]._point[3] - entries[3]._point[3] == 26, "full spacing in the tall window")
end)
check(ok, "column: " .. tostring(err))
ns.Store.Remove("Finn Bags")

-- Work order: reagent boxes follow the bags; the mail icon fills the Send
-- Mail tab, attaches whole stacks at once and a split once it lands.
ok, err = pcall(function()
	local C, Mail = ns.Codec, ns.Mail
	-- 1292963: 3 x 274030, 2 x 14342, 16 x 14048, 8 x 14341.
	ns.Store.Put("Erin Cloth", 1800000800, C.EncodeProfs({
		[197] = { level = 150, max = 150, ids = C.EncodeIDs({ 1292963 }) },
	}))
	local function fill()
		bags[0] = {
			[1] = { itemID = 274030, stackCount = 3 },  -- exact stack
			[2] = { itemID = 14342, stackCount = 5 },   -- split 2 off
			[3] = { itemID = 14048, stackCount = 10 },  -- 10 + 6, whole
			[4] = { itemID = 14048, stackCount = 6 },
			[5] = { itemID = 14341, stackCount = 8, isBound = true }, -- not mailable
		}
		attached, redErrors, cursor = {}, {}, nil
		SendMailNameEditBox:SetText("")
	end
	fill()
	local function pick(id)
		for _, w in ipairs(created) do
			if rawget(w, "sl") == 197 then w:Click() end
		end
		for _, r in ipairs(rows()) do
			if r:IsShown() and r.entry.kind == "category" and r.entry.text:sub(1, 1) == "+" then r:Click("LeftButton") end
		end
		for _, r in ipairs(rows()) do
			if r:IsShown() and r.entry.kind == "recipe" and r.entry.id == id then r:Click("LeftButton") return true end
		end
	end
	local function boxes()
		local out = {}
		for _, w in ipairs(created) do
			if rawget(w, "check") and w._shown and rawget(w, "item") then out[w.item] = w end
		end
		return out
	end
	local function order(owner)
		for _, w in ipairs(created) do
			if rawget(w, "mail") and w._shown and rawget(w, "owner") == owner then
				check(w.mail:IsShown(), "mail icon on " .. owner)
				w.mail._scripts.OnEnter(w.mail)
				w.mail:Click()
				return true
			end
		end
	end
	local function sent(item)
		local n = 0
		for _, a in ipairs(attached) do
			if a.itemID == item then n = n + 1 end
		end
		return n
	end

	check(pick(1292963), "recipe 1292963 listed")
	local b = boxes()
	check(b[274030] and b[274030].check:GetChecked(), "box checked: bags hold 3 of 3")
	check(b[14048] and b[14048].check:GetChecked(), "box checked: 16 of 16 over two stacks")
	check(b[14341] and not b[14341].check:GetChecked(), "box unchecked: the only stack is soulbound")
	check(b[14341].text:GetText():find("(0)", 1, true), "soulbound stack counted as none: " .. b[14341].text:GetText())

	-- No mailbox: a red error and nothing filled.
	check(order("Erin Cloth"), "Erin listed as a crafter")
	check(redErrors[1] == Mail.L.NO_MAILBOX, "red error without a mailbox: " .. tostring(redErrors[1]))
	check(SendMailNameEditBox:GetText() == "" and #attached == 0, "nothing filled without a mailbox")

	-- Mailbox open on the inbox tab.
	MailFrame:Show()
	SendMailFrame:Hide()
	order("Erin Cloth")
	check(#redErrors == 1, "no error with a mailbox: " .. tostring(redErrors[2]))
	check(SendMailFrame:IsShown(), "switched to the Send Mail tab")
	check(SendMailNameEditBox:GetText() == "Erin Cloth", "recipient")
	check(SendMailSubjectEditBox:GetText() == "Work order: Spell 1292963", "subject: " .. SendMailSubjectEditBox:GetText())
	local body = SendMailBodyEditBox:GetText()
	check(body:find("Included: 3 Item 274030, 2 Item 14342, 16 Item 14048.", 1, true), "body lists the sent reagents:\n" .. body)
	check(body:find("Please use your own: 8 Item 14341.", 1, true), "body lists the crafter's reagents")
	check(#body <= 500, "body within the mail limit")
	check(#attached == 3 and Mail.Busy(), "whole stacks at once, the split waits (" .. #attached .. ")")
	runTimers(clock + 1)
	check(#attached == 4 and not Mail.Busy(), "split attached once it landed (" .. #attached .. ")")
	check(sent(274030) == 1 and sent(14342) == 1 and sent(14048) == 2, "one attachment per stack")
	check(attached[4].itemID == 14342 and attached[4].count == 2, "the split sends exactly 2")
	check(bags[0][2].stackCount == 3, "3 left of the split stack")

	-- A second order while the mail holds items: refused.
	order("Erin Cloth")
	check(redErrors[#redErrors] == Mail.L.NOT_EMPTY, "refused while the mail has items")

	-- Ticking a reagent the bags lack: every shortfall named, nothing attached.
	fill()
	pick(1292963)
	local box = boxes()[14341].check
	box:SetChecked(true)
	box:Click()
	order("Erin Cloth")
	check(redErrors[1] and redErrors[1]:find("Item 14341 (0 of 8)", 1, true), "missing reagent named: " .. tostring(redErrors[1]))
	check(#attached == 0, "nothing attached when a reagent is missing")
	box:SetChecked(false)
	box:Click()

	-- The mailbox closes while a split is on its way.
	fill()
	order("Erin Cloth")
	MailFrame:Hide()
	runTimers(clock + 1)
	check(redErrors[#redErrors] == Mail.L.CLOSED and not Mail.Busy(), "closing the mailbox ends the order")

	-- Bag changes refresh the counts.
	fill()
	MailFrame:Show()
	bags[0][5] = nil
	ns.UI.OnBagsChanged()
	runTimers(clock + 1)
	check(boxes()[14341].text:GetText():find("(0)", 1, true), "counts refreshed after a bag change")
	MailFrame:Hide()
	-- Later sections count the guild's records.
	ns.Store.Remove("Erin Cloth")
end)
check(ok, "work order: " .. tostring(err))

-- Guild frame tab.
ok, err = pcall(function()
	local cf = CreateFrame("Frame", "CommunitiesFrame", UIParent)
	cf._w = 814
	for _, k in ipairs({ "ChatTab", "RosterTab", "GuildBenefitsTab", "GuildInfoTab", "GuildPreferredPlaySettingsTab" }) do
		cf[k] = CreateFrame("CheckButton", nil, cf)
	end
	cf.GuildPreferredPlaySettingsTab._shown = false
	function cf:UpdateCommunitiesTabs() end
	function cf:SetDisplayMode() end
	ns.UI.Toggle() -- close the floating window first
	event("ADDON_LOADED", "Blizzard_Communities")
	cf:UpdateCommunitiesTabs()
	check(GuildProfGuildTab and GuildProfGuildTab:IsShown(), "guild tab shown under the guild tabs")
	GuildProfGuildTab:Click()
	check(GuildProfFrame:IsShown(), "tab opens the window on the guild frame")
	cf:SetDisplayMode(2)
	check(not GuildProfFrame:IsShown(), "a Blizzard tab takes the content back")
	GuildProfGuildTab:Click()
	cf:Hide()
	check(not GuildProfFrame:IsShown(), "closing the guild frame closes the window")
	ns.UI.Toggle()
	check(GuildProfFrame:IsShown() and GuildProfFrame:GetWidth() == 820, "/gp floats it again at full size")
end)
check(ok, "guild tab: " .. tostring(err))

-- Departed members: a roster update removes the record of a character the
-- roster no longer lists, once the roster finds the player under the
-- server's form of the name.
ok, err = pcall(function()
	local C = ns.Codec
	local gone = C.EncodeProfs({ [197] = { level = 90, max = 150, ids = C.EncodeIDs({ 2963 }) } })
	ns.Store.Put("Carol Gone", 1800000600, gone)
	ns.Wish.Put("Carol Gone", 5, C.EncodeIDs({ 2963 }))
	ns.Wish.Put("Dave Gone", 5, C.EncodeIDs({ 2963 }))
	ns.Wish.Put("Bob Jones", 5, C.EncodeIDs({ 2963 }))
	event("GUILD_ROSTER_UPDATE")
	check(ns.Store.Get("Carol Gone") ~= nil, "roster without the player's server name: nothing removed")
	check(ns.Wish.Get("Carol Gone") and ns.Wish.Get("Dave Gone"), "nor any wishlist")
	check(ns.db.diag.roster:find("trusted false"), "diag.roster: " .. tostring(ns.db.diag.roster))
	ns.Sync.OnOwnEcho("Alice Smith")
	event("GUILD_ROSTER_UPDATE")
	check(ns.Store.Get("Carol Gone") == nil, "a roster update removes the departed member")
	check(table.concat(ns.Wish.Owners(), ",") == "Alice Smith,Bob Jones", "and the wishlists of characters the roster no longer lists: "
		.. table.concat(ns.Wish.Owners(), ","))
	ns.Wish.Remove("Bob Jones")
	check(ns.Store.Get("Bob Jones") ~= nil and ns.Store.Get("Alice Smith") ~= nil, "members and own record kept")
	check(ns.db.diag.roster == "2/2 listed, trusted true, first Alice Smith", "diag.roster: " .. tostring(ns.db.diag.roster))
	check(ns.IsOnline("Alice Smith") == true and ns.IsOnline("Bob Jones") == false, "online state from the roster")
	runTimers(clock + 2)
	for _, r in ipairs(rows()) do
		check(not (r:IsShown() and r.entry.kind == "member" and r.entry.m.owner == "Carol Gone"), "departed member left the list")
	end
	local realPrint, out = print, {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	SlashCmdList.GUILDPROF("status")
	print = realPrint
	local found
	for _, l in ipairs(out) do
		if l:find("prune: removed Carol Gone", 1, true) then found = true end
	end
	check(found, "/gp status shows the last prune")

	-- A record left under the guessed name while another table was bound
	-- moves under the server's form when the guild is bound again.
	check(ns.guess == "Alice" and ns.me == "Alice Smith", "guessed name kept beside the server's form")
	local rev = ns.Store.Get(ns.me).rev
	ns.Store.Put(ns.guess, rev - 10, gone)
	IsInGuild = function() return false end
	event("PLAYER_GUILD_UPDATE")
	IsInGuild = function() return true end
	event("PLAYER_GUILD_UPDATE")
	check(ns.Store.Get("Alice") == nil and ns.Store.Get("Alice Smith").rev == rev and ns.Store.Get("Bob Jones") ~= nil,
		"guild bound again: no record under the guessed name")
	event("GUILD_ROSTER_UPDATE")
end)
check(ok, "prune: " .. tostring(err))

-- Spellbook scans: a method that calls every recipe known is rejected and
-- the record keeps its recipes; SPELLS_CHANGED rescans.
ok, err = pcall(function()
	local C = ns.Codec
	local function tailoring()
		local p = C.DecodeProfs(ns.Store.Get(ns.me).data)[197]
		return p and p.ids and C.DecodeIDs(p.ids) or {}
	end
	claimAll = true
	ns.Scan.Basic()
	claimAll = nil
	check(#tailoring() == 1, "a method claiming every recipe is rejected (" .. #tailoring() .. " kept)")
	check(ns.db.diag.basic:find("claims", 1, true), "diag names the rejection: " .. tostring(ns.db.diag.basic))
	check(ns.Recipes[2964] and ns.Recipes[2964][1] == 197, "2964 is a Tailoring recipe")
	known[2964] = true
	event("SPELLS_CHANGED")
	runTimers(clock + 2)
	check(#tailoring() == 2, "SPELLS_CHANGED rescans (" .. #tailoring() .. ")")
end)
check(ok, "scans: " .. tostring(err))

-- Versions: a member's newer V is noted and counts the older copies; the
-- addon says nothing in chat, adds no row and shows no link.
ok, err = pcall(function()
	check(ns.Version.mine == tocVersion, "version read from the TOC (" .. tostring(ns.Version.mine) .. ")")
	local realPrint, out = print, {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	ns.Sync.OnBody("V9.0.0", "GUILD", "Bob Jones")
	ns.Sync.OnBody("V9.0.0", "GUILD", "Bob Jones")
	runTimers(clock + 1)
	print = realPrint
	check(ns.Version.newest == "9.0.0", "newer version noted")
	check(#out == 0, "nothing said in chat: " .. tostring(out[1]))
	for _, r in ipairs(rows()) do
		check(not r:IsShown() or r.entry.kind ~= "update", "no update row in the list")
	end
	for _, w in ipairs(created) do
		check(not (w._kind == "EditBox" and type(w._text) == "string" and w._text:find("http", 1, true)), "no link shown: " .. tostring(w._text))
	end
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "member" then r._scripts.OnEnter(r) end
	end
	out = {}
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	SlashCmdList.GUILDPROF("update")
	check(#out == 1 and not out[1]:find("update", 1, true), "/gp update is no command: the usage line, without it: " .. tostring(out[1]))
	SlashCmdList.GUILDPROF("status")
	print = realPrint
	local line
	for _, l in ipairs(out) do
		if l:find("version:", 1, true) then line = l end
	end
	check(line and line:find("older: Alice Smith (" .. tocVersion .. ")", 1, true), "status: " .. tostring(line))
	check(not GuildProfFrame.members:GetText():find("older", 1, true), "no older-version count under the professions")
end)
check(ok, "versions: " .. tostring(err))

-- Combat (the player's ask: every interaction with GuildProf works in combat
-- as it does out of it).
ok, err = pcall(function()
	C_Item.GetItemInfo = function(id) return "Item " .. id, "|cffffffff|Hitem:" .. id .. "|h[Item " .. id .. "]|h|r" end
	DressUpFrame:Hide(); SideDressUpFrame:Hide(); SideDressUpFrame.parentFrame:Hide()
	combat = true

	if not GuildProfFrame:IsShown() then ns.UI.Toggle() end
	GuildProfFrame.CloseButton:Click()
	check(not GuildProfFrame:IsShown(), "the X closes the window in combat")

	local cf = newWidget("Frame")
	CommunitiesFrame = cf
	cf:SetSize(814, 426)
	cf.GuildInfoTab, cf.RosterTab = newWidget("Button"), newWidget("Button")
	cf.UpdateCommunitiesTabs, cf.SetDisplayMode = function() end, function() end
	event("ADDON_LOADED", "Blizzard_Communities")
	GuildProfGuildTab:Click()
	check(GuildProfFrame:IsShown(), "guild tab opens the window in combat")
	GuildProfFrame.CloseButton:Click()
	check(not GuildProfFrame:IsShown() and not GuildProfGuildTab:GetChecked(), "the X closes it on the guild frame in combat")

	ns.UI.Toggle()
	for _, w in ipairs(created) do
		if rawget(w, "sl") == 197 then w:Click() end
	end
	for _, r in ipairs(rows()) do
		if r:IsShown() and r.entry.kind == "recipe" and r.entry.id == 2963 then r:Click("LeftButton") end
	end
	local icon, product = ns.UI.detail.icon, ns.Recipes[2963][3]
	local function ctrlClick()
		previewed, modifier = nil, "DRESSUP"
		icon:Click()
		modifier = nil
	end
	DRESSABLE[product] = true
	ctrlClick()
	check(previewed and DressUpFrame:IsShown(), "Ctrl-click previews gear in combat")
	DressUpFrame:Hide(); SideDressUpFrame.parentFrame:Show()
	ctrlClick()
	check(previewed and SideDressUpFrame:IsShown() and not DressUpFrame:IsShown(),
		"with the side dressing room's window open, that one shows")
	SideDressUpFrame:Hide(); SideDressUpFrame.parentFrame:Hide()
	DRESSABLE[product], COMPANION[product] = nil, true
	ctrlClick()
	check(previewed and DressUpFrame:IsShown(), "Ctrl-click previews a companion in combat")
	DressUpFrame:Hide(); COMPANION[product] = nil
	ctrlClick()
	check(not DressUpFrame:IsShown(), "an item with nothing to preview opens no dressing room")
	check(#refused == 0, "no action refused in combat: " .. table.concat(refused, ", "))

	-- A boss fight also blocks addon messages (result 11): /gp sync says it
	-- waits instead of claiming the request went out.
	runTimers(clock + 60) -- what was queued has left
	local realSend, realPrint, out = C_ChatInfo.SendAddonMessage, print, {}
	C_ChatInfo.SendAddonMessage = function() return 11 end
	print = function(...) out[#out + 1] = table.concat({ ... }, " ") end
	SlashCmdList.GUILDPROF("sync")
	print, C_ChatInfo.SendAddonMessage = realPrint, realSend
	check(out[#out] and out[#out]:find("blocks addon messages", 1, true), "/gp sync in a boss fight: " .. tostring(out[#out]))
	combat = false
end)
check(ok, "combat: " .. tostring(err))

print(("ui smoke: %d failures"):format(failures))
os.exit(failures == 0 and 0 or 1)
