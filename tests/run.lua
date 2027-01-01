-- Headless tests: lua-5.1 tests/run.lua (from the project root).
-- Loads the pure modules once per simulated player, each in its own
-- environment, on a simulated guild channel with a virtual clock.
--
-- OLD_CORE=<dir> adds players running an earlier release next to current
-- ones: <dir> holds that release's Core files, e.g. from
--   git archive v1.2.3 GuildProf/Core | tar -x -C <tmp>   (then <tmp>/GuildProf/Core)

local ROOT = "GuildProf/Core/"
local MODULES = { "Codec", "Store", "Wish", "Seen", "Roster", "Version", "Comm", "Sync", "Index" }

-- Generated recipe data, loaded once and shared by every simulated player.
local dataNs = {}
assert(loadfile("GuildProf/Data/Recipes.lua"))("GuildProf", dataNs)

local failures, checks = 0, 0
local function check(cond, msg)
	checks = checks + 1
	if not cond then
		failures = failures + 1
		print("FAIL: " .. msg)
	end
end

-- Deterministic PRNG (the client's math.random cannot be seeded).
local seed = tonumber(os.getenv("SEED") or "") or 12345
local function rand(lo, hi)
	seed = (seed * 1103515245 + 12345) % 2147483648
	return lo + seed % (hi - lo + 1)
end

---------------------------------------------------------------- network

local clock = 0
local timers = {}      -- { at, fn, cancelled }
local nodes = {}       -- name -> node
local traffic = { GUILD = 0, WHISPER = 0, bytes = 0, sent = {} } -- sent: bodies per type and channel

local function after(sec, fn)
	local t = { at = clock + sec, fn = fn }
	timers[#timers + 1] = t
	return t
end

local function runUntil(limit)
	while true do
		table.sort(timers, function(a, b) return a.at < b.at end)
		local t = timers[1]
		if not t or t.at > limit then
			break
		end
		table.remove(timers, 1)
		clock = t.at
		if not t.cancelled then
			t.fn()
		end
	end
	clock = limit
end

local LATENCY = 0.05

local function deliver(from, text, kind, target)
	traffic[kind] = traffic[kind] + 1
	traffic.bytes = traffic.bytes + #text
	assert(#text <= 255, "message over 255 bytes")
	assert(not text:find("[%z|]"), "forbidden byte in message")
	local letter = text:match("^[0-9a-z]+%.1%.[0-9a-z]+:(.)")
	if letter then
		traffic.sent[letter .. kind] = (traffic.sent[letter .. kind] or 0) + 1
	end
	if kind == "GUILD" then
		local guild = nodes[from].guild
		for _, n in pairs(nodes) do
			if n.online and n.guild == guild then
				after(LATENCY, function()
					if n.online then
						n.ns.Comm.OnMessage("GuildProf", text, "GUILD", from)
					end
				end)
			end
		end
	else
		local n = nodes[target]
		if not n or not n.online then
			return 12 -- TargetOffline
		end
		after(LATENCY, function()
			if n.online then
				n.ns.Comm.OnMessage("GuildProf", text, "WHISPER", from)
			end
		end)
	end
	return 0
end

-- root, modules: another release's Core files and their load order.
local function newNode(name, root, modules)
	local node = { name = name, online = false, db = {}, guild = "TestGuild" }
	local ns = {}
	local env = setmetatable({}, { __index = _G })
	env.GetTime = function() return clock end
	env.GetServerTime = function() return 1800000000 + math.floor(clock) end
	env.C_Timer = {
		After = function(sec, fn) after(sec, fn) end,
		NewTicker = function(sec, fn)
			local h = { cancelled = false }
			local function tick()
				if h.cancelled then return end
				fn()
				if not h.cancelled then after(sec, tick) end
			end
			after(sec, tick)
			function h:Cancel() self.cancelled = true end
			return h
		end,
	}
	env.C_ChatInfo = {
		SendAddonMessage = function(prefix, text, kind, target)
			if not node.online then return 12 end
			if node.lockdown then return 11 end -- AddOnMessageLockdown, as in a boss fight
			return deliver(name, text, kind, target)
		end,
	}
	ns.random = rand
	ns.Debug = function() end
	ns.OnRecordChanged = function() end
	ns.Recipes = dataNs.Recipes
	ns.RecipeItems = dataNs.RecipeItems
	for _, m in ipairs(modules or MODULES) do
		local chunk = assert(loadfile((root or ROOT) .. m .. ".lua"))
		setfenv(chunk, env)
		chunk("GuildProf", ns)
	end
	ns.Version.mine = "1.0.0"
	node.ns = ns
	nodes[name] = node
	return node
end

local function login(node)
	node.online = true
	node.ns.me = node.guess or node.name
	node.ns.baseName = node.name:match("^%S+")
	node.ns.Store.Bind(node.db, node.guild)
	node.ns.Version.Bind(node.db, node.guild)
	if node.ns.Wish then
		node.ns.Wish.Bind(node.db, node.guild)
	end
	if node.ns.Seen then
		node.ns.Seen.Bind(node.db, node.guild)
	end
	node.ns.Sync.heard = {} -- a new session
	node.ns.Sync.confirmed, node.ns.Sync.other = nil, nil
	after(1, function() node.ns.Sync.Hello() end)
end

local function logout(node)
	node.online = false
end

local function randomProfs()
	local profs = {}
	for _ = 1, 2 do
		local sl = 164 + rand(0, 20) * 7
		local ids = {}
		for _ = 1, rand(40, 160) do
			ids[#ids + 1] = rand(2000, 30000)
		end
		profs[sl] = { level = rand(1, 300), max = 300, ids = codecForTests.EncodeIDs(ids) }
	end
	return profs
end

local function snapshot(node)
	local s = {}
	for _, owner in ipairs(node.ns.Store.Owners()) do
		s[#s + 1] = owner .. "=" .. node.ns.Store.Get(owner).rev
	end
	return table.concat(s, " ")
end

---------------------------------------------------------------- unit tests

local probe = newNode("Probe")
nodes.Probe = nil
local C = probe.ns.Codec
codecForTests = C

do
	for _ = 1, 200 do
		local ids, set = {}, {}
		for _ = 1, rand(0, 300) do
			local id = rand(1, 2000000)
			ids[#ids + 1] = id
			set[id] = true
		end
		local enc = C.EncodeIDs(ids)
		check(not enc:find("[^0-9A-Za-z@_]"), "EncodeIDs alphabet")
		local dec = C.DecodeIDs(enc)
		local n = 0
		for _ in pairs(set) do n = n + 1 end
		check(dec and #dec == n, "DecodeIDs count")
		for i = 2, #(dec or {}) do
			check(dec[i] > dec[i - 1], "DecodeIDs ascending")
		end
		for _, id in ipairs(dec or {}) do
			check(set[id], "DecodeIDs value")
		end
	end
	check(C.DecodeIDs("W") == nil, "DecodeIDs rejects a dangling continuation")
	check(C.DecodeIDs("!") == nil, "DecodeIDs rejects foreign bytes")
	check(C.FromB36(C.ToB36(1800000000)) == 1800000000, "B36 round trip")
	check(C.ToB36(0) == "0", "B36 zero")
	local profs = { [171] = { level = 250, max = 300, ids = C.EncodeIDs({ 2330, 2332, 3170 }) }, [186] = { level = 75, max = 150 } }
	local back = C.DecodeProfs(C.EncodeProfs(profs))
	check(back and back[171].level == 250 and back[171].ids == profs[171].ids and back[186].ids == nil,
		"EncodeProfs round trip")
	check(C.DecodeProfs("x") == nil, "DecodeProfs rejects garbage")
end

---------------------------------------------------------------- sync tests

local function reset(t)
	traffic.GUILD, traffic.WHISPER, traffic.bytes, traffic.sent = 0, 0, 0, {}
	return t
end

-- 1. Twenty players log in one by one, each with professions.
local names = {}
for i = 1, 20 do
	names[i] = "Player" .. i .. " Surname"
	newNode(names[i])
end
for i, name in ipairs(names) do
	local n = nodes[name]
	after(i * 30, function()
		login(n)
		after(3, function() n.ns.Sync.SetOwn(randomProfs()) end)
	end)
end
runUntil(20 * 30 + 120)
local ref = snapshot(nodes[names[20]])
local converged = 0
for _, name in ipairs(names) do
	if snapshot(nodes[name]) == ref then
		converged = converged + 1
	end
end
check(converged == 20, "staggered logins: all 20 hold the same table (" .. converged .. "/20)")
check(#nodes[names[1]].ns.Store.Owners() == 20, "staggered logins: 20 records")
print(("staggered logins: GUILD %d, WHISPER %d, %d bytes"):format(traffic.GUILD, traffic.WHISPER, traffic.bytes))

-- 2. Everyone in sync: a login costs four GUILD messages (V, H, h and s) and nothing else.
reset()
local n5 = nodes[names[5]]
logout(n5)
runUntil(clock + 10)
login(n5)
runUntil(clock + 60)
check(traffic.GUILD == 4 and traffic.WHISPER == 0,
	("in-sync login costs 4 messages (GUILD %d, WHISPER %d)"):format(traffic.GUILD, traffic.WHISPER))
print(("in-sync login: GUILD %d, WHISPER %d, %d bytes"):format(traffic.GUILD, traffic.WHISPER, traffic.bytes))

-- 3. Offline changes: three players log out, others change while they are
-- away, then they come back and catch up through one peer each.
for i = 1, 3 do logout(nodes[names[i]]) end
runUntil(clock + 10)
for i = 10, 14 do
	nodes[names[i]].ns.Sync.SetOwn(randomProfs())
end
runUntil(clock + 30)
-- One of the absent players changed alone on another computer.
-- (Simulated: player 2 edits offline and brings a newer own record.)
nodes[names[2]].online = true
nodes[names[2]].ns.Sync.SetOwn(randomProfs())
nodes[names[2]].online = false
reset()
for i = 1, 3 do
	local n = nodes[names[i]]
	after(i * 2, function() login(n) end)
end
runUntil(clock + 120)
ref = snapshot(nodes[names[20]])
converged = 0
for _, name in ipairs(names) do
	if snapshot(nodes[name]) == ref then
		converged = converged + 1
	end
end
check(converged == 20, "offline catch-up: all 20 converge (" .. converged .. "/20)")
print(("offline catch-up (3 logins, 6 stale records): GUILD %d, WHISPER %d, %d bytes")
	:format(traffic.GUILD, traffic.WHISPER, traffic.bytes))

-- 4. A newcomer with an empty table joins a guild of 20.
reset()
local fresh = newNode("Fresh Recruit")
login(fresh)
runUntil(clock + 120)
check(#fresh.ns.Store.Owners() == 20, "newcomer receives all 20 records ("
	.. #fresh.ns.Store.Owners() .. ")")
print(("newcomer: GUILD %d, WHISPER %d, %d bytes"):format(traffic.GUILD, traffic.WHISPER, traffic.bytes))

-- 5. A player whose guessed name differs from the server's form: the
-- echo of its first GUILD message renames its record, and the guild ends
-- up holding it under the server's form only.
reset()
local renamed = newNode("Renamed Surname")
renamed.guess = "Renamed-SomeRealm"
login(renamed)
after(0.5, function() renamed.ns.Sync.SetOwn(randomProfs()) end)
runUntil(clock + 60)
check(renamed.ns.me == "Renamed Surname", "echo teaches the server's name form (" .. tostring(renamed.ns.me) .. ")")
local holders, wrong = 0, 0
for _, n in pairs(nodes) do
	if n.online and n.ns.Store.Get("Renamed Surname") then holders = holders + 1 end
	if n.ns.Store.Get("Renamed-SomeRealm") then wrong = wrong + 1 end
end
check(holders == 22 and wrong == 0, ("renamed record held by %d/22 online, %d under the guessed name"):format(holders, wrong))

-- Another member's message can equal one the player just sent: it is not
-- the player's echo when the name only starts like the player's, nor when
-- a namesake's name shows up once after the player's own form was learned.
do
	local p1 = nodes["Player1 Surname"]
	local me, had = p1.ns.me, p1.ns.Store.Get("Player11 Surname")
	check(me == "Player1 Surname" and p1.ns.Sync.confirmed and had ~= nil, "Player1 is confirmed under its name and holds Player11's record")
	check(p1.ns.Sync.OnOwnEcho("Player11 Surname") == false and p1.ns.Sync.OnOwnEcho("Player1 Namesake") == false
		and p1.ns.me == me and p1.ns.Store.Get("Player11 Surname") == had and p1.ns.Store.Get(me) ~= nil,
		"a longer name and a namesake are not the player: nothing renamed")
	check(p1.ns.Sync.OnOwnEcho(me) == true, "the player's own form still is")
	check(p1.ns.Sync.OnOwnEcho("Player1 Namesake") == false and p1.ns.Sync.OnOwnEcho(me) == true
		and p1.ns.Sync.OnOwnEcho("Player1 Namesake") == false and p1.ns.me == me,
		"a namesake heard twice with the player's own echo in between is still not the player")
end

-- 6. Two players with stale tables log in together while nobody else is
-- online: neither answers before its own sync, then they retry and meet.
for _, n in pairs(nodes) do logout(n) end
runUntil(clock + 5)
local pa, pb = nodes[names[7]], nodes[names[8]]
pa.online = true
pa.ns.Sync.SetOwn(randomProfs())
pa.online = false
reset()
login(pa)
login(pb)
runUntil(clock + 90)
check(snapshot(pa) == snapshot(pb), "simultaneous stale logins converge after the retry")
print(("simultaneous stale logins: GUILD %d, WHISPER %d"):format(traffic.GUILD, traffic.WHISPER))

-- 7. Index: crafters per recipe and recipes per profession.
do
	local ns = nodes[names[20]].ns
	local I = ns.Index
	local alchemist = "Player20 Surname"
	local profs = { [171] = { level = 300, max = 300, ids = C.EncodeIDs({ 2329, 2330, 999999 }) } }
	ns.Store.Put(alchemist, 1900000000, C.EncodeProfs(profs))
	local crafters = I.Crafters(2329)
	local found = false
	for _, o in ipairs(crafters) do if o == alchemist then found = true end end
	check(found, "Index: the alchemist crafts 2329")
	local inAlchemy = {}
	for _, id in ipairs(I.Recipes(171)) do inAlchemy[id] = true end
	check(inAlchemy[2329] and inAlchemy[999999], "Index: recipes of Alchemy, unknown IDs keep the sender's profession")
	local m = I.Members(171)
	check(#m >= 1 and m[1].level >= m[#m].level, "Index: members sorted by level")
end

-- 8. A character leaves the guild: every player's roster stops listing it,
-- each removes the record, and a player that still holds it cannot bring
-- it back.
do
	local all = {}
	for name in pairs(nodes) do all[#all + 1] = name end
	table.sort(all)
	local leaver, holdout, back = names[3], nodes[names[15]], nodes[names[9]]
	local function setRoster(node, without, total)
		local entries = {}
		for _, name in ipairs(all) do
			if name ~= without then
				entries[#entries + 1] = { name = name, online = nodes[name].online }
			end
		end
		node.ns.Roster.Set(entries, total or #entries)
	end
	local function holders()
		local n = 0
		for _, node in pairs(nodes) do
			if node.online and node ~= holdout and node.ns.Store.Get(leaver) then n = n + 1 end
		end
		return n
	end

	-- Everyone logs in again and holds the same table, the leaver's record included.
	for _, n in pairs(nodes) do logout(n) end
	runUntil(clock + 5)
	for i, name in ipairs(all) do
		after(i * 3, function() login(nodes[name]) end)
	end
	runUntil(clock + #all * 3 + 90)
	ref = snapshot(nodes[all[1]])
	converged = 0
	for _, name in ipairs(all) do
		if snapshot(nodes[name]) == ref then converged = converged + 1 end
	end
	check(converged == #all, "before the departure: all converge (" .. converged .. "/" .. #all .. ")")
	check(nodes[all[1]].ns.Store.Get(leaver) ~= nil, "before the departure: the leaver's record is held")

	-- The leaver goes; the holdout is offline and keeps the record. Each
	-- remaining player starts a new session, without the leaver's messages.
	logout(nodes[leaver])
	logout(holdout)
	for _, n in pairs(nodes) do n.ns.Sync.heard = {} end

	-- Guards, on one player.
	local obs = nodes[names[20]]
	local R = obs.ns.Roster
	check(not R.Trusted(), "no roster read yet: not trusted")
	setRoster(obs, leaver, #all)
	local n, why = R.Prune()
	check(n == 0 and obs.ns.Store.Get(leaver), "roster missing members: nothing removed (" .. why .. ")")
	setRoster(obs, obs.name)
	n, why = R.Prune()
	check(n == 0 and why == "roster not trusted", "roster without the player: nothing removed (" .. why .. ")")
	obs.ns.Roster.Set({ { name = obs.name, online = true }, { name = names[1], online = false } }, 2)
	n, why = R.Prune()
	check(n == 0 and obs.ns.Store.Get(leaver), "most records would go: nothing removed (" .. why .. ")")
	setRoster(obs, leaver)
	obs.ns.Sync.heard[leaver] = true
	n, why = R.Prune()
	check(n == 0 and why == "nobody left", "heard on the guild channel this session: kept (" .. why .. ")")
	obs.ns.Sync.heard = {}
	local suffixed = {}
	for _, name in ipairs(all) do
		suffixed[#suffixed + 1] = { name = name .. "-SomeRealm", online = false }
	end
	R.Set(suffixed, #suffixed)
	check(R.Trusted() and R.Has(leaver) and R.Online(names[1]) == false, "roster names with a realm suffix match")
	R.Set({ { name = "Player1-Surname", online = true } }, 1)
	check(R.Online(names[1]) == true, "roster names with a hyphen match")

	-- The departure on every remaining player.
	for _, node in pairs(nodes) do
		if node.online then
			setRoster(node, leaver)
			node.ns.Roster.Prune()
		end
	end
	check(holders() == 0, "departure: no online player holds the record (" .. holders() .. ")")
	check(obs.ns.Store.Get(obs.name) ~= nil, "departure: own record kept")

	-- The holdout comes back with the record and no roster yet: its sync
	-- pushes the record, and the others drop it.
	local lines = {}
	for _, node in pairs(nodes) do
		node.ns.Log = function(t) lines[#lines + 1] = node.name .. ": " .. t end
	end
	local function logged(pattern)
		for _, l in ipairs(lines) do
			if l:find(pattern) then return true end
		end
		return false
	end
	holdout.ns.Roster.Clear()
	reset()
	login(holdout)
	runUntil(clock + 60)
	check(holdout.ns.Store.Get(leaver) ~= nil, "holdout without a roster keeps the record")
	check(logged("for " .. leaver .. " left the guild: dropped"), "the holdout pushed the record in its sync")
	check(holders() == 0, "relayed record of a former member dropped (" .. holders() .. " holders)")

	-- A player who already removed it syncs with the holdout: the record
	-- is listed by the holdout but not requested.
	logout(back)
	runUntil(clock + 5)
	setRoster(back, leaver)
	login(back)
	runUntil(clock + 60)
	check(logged("^" .. back.name .. ": M from " .. holdout.name .. " %-> need 0"), "the holdout listed the record to a pruned player")
	check(back.ns.Store.Get(leaver) == nil, "former member's record not requested in a sync")

	-- Once the holdout reads the roster, everyone holds the same table again.
	setRoster(holdout, leaver)
	holdout.ns.Roster.Prune()
	ref = snapshot(obs)
	converged = 0
	local total = 0
	for _, node in pairs(nodes) do
		if node.online then
			total = total + 1
			if snapshot(node) == ref then converged = converged + 1 end
		end
	end
	check(converged == total, "after the departure: all online converge (" .. converged .. "/" .. total .. ")")
	print(("departure (holdout sync + one login): GUILD %d, WHISPER %d"):format(traffic.GUILD, traffic.WHISPER))
end

-- 8b. A member's record also held under another spelling of the name
-- ("Player7-Surname" next to "Player7 Surname", the form the roster and
-- the sender use): a player holding the copy cannot spread it in a sync,
-- and the copy goes on its own roster read.
do
	local member, holder = names[7], nodes[names[8]]
	local alias = member:gsub(" ", "-")
	local entries = {}
	for name, n in pairs(nodes) do
		if n.guild == "TestGuild" and name ~= names[3] then
			entries[#entries + 1] = { name = name, online = n.online }
		end
	end
	local lines = {}
	for _, node in pairs(nodes) do
		node.ns.Log = function(t) lines[#lines + 1] = node.name .. ": " .. t end
	end
	logout(holder)
	runUntil(clock + 5)
	holder.ns.Store.Bind(holder.db, holder.guild)
	holder.ns.Store.Put(alias, holder.ns.Store.Get(member).rev - 100, C.EncodeProfs(randomProfs()))
	holder.ns.Roster.Clear()
	login(holder)
	runUntil(clock + 60)
	local copies, dropped = 0, 0
	for _, n in pairs(nodes) do
		if n.online and n ~= holder and n.ns.Store.Get(alias) then copies = copies + 1 end
	end
	for _, l in ipairs(lines) do
		if l:find("for " .. alias .. " another spelling of a member: dropped", 1, true) then dropped = dropped + 1 end
	end
	check(dropped > 0 and copies == 0, ("alias pushed in a sync: dropped %d times, %d copies"):format(dropped, copies))
	check(holder.ns.Roster.IsAlias(alias) == false, "no roster yet: no alias")
	holder.ns.Roster.Set(entries, #entries)
	check(holder.ns.Roster.IsAlias(alias) and not holder.ns.Roster.IsAlias(member), "alias found next to the exact name")
	local n = holder.ns.Roster.Prune()
	check(n == 1 and holder.ns.Store.Get(alias) == nil and holder.ns.Store.Get(member) ~= nil,
		"roster read: alias removed, the member's record kept")
end

-- 8c. Aliases on a player who does not hold the member's own record, in
-- a guild of their own: a peer without a roster holds every member's
-- record and an alias of three of them; a recruit with an empty table and
-- a trusted roster syncs with it.
do
	local GUILD = "AliasGuild"
	local old, recruit = newNode("Old Hand"), newNode("New Recruit")
	old.guild, recruit.guild = GUILD, GUILD
	local absent = { "Third Member", "Fourth Member", "Fifth Member" }
	local aliases = {}
	local function put(node, owner, rev)
		node.ns.Store.Put(owner, rev or 1800000000, C.EncodeProfs(randomProfs()))
	end
	local function setRoster(node, extra)
		local entries = { { name = old.name, online = true }, { name = recruit.name, online = true } }
		for _, name in ipairs(absent) do
			entries[#entries + 1] = { name = name, online = false }
		end
		for _, name in ipairs(extra or {}) do
			entries[#entries + 1] = { name = name, online = false }
		end
		node.ns.Roster.Set(entries, #entries)
	end

	old.ns.Store.Bind(old.db, GUILD)
	put(old, old.name)
	for i, name in ipairs(absent) do
		aliases[i] = name:gsub(" ", "-")
		put(old, name)
		put(old, aliases[i], 1700000000)
	end
	login(old)
	runUntil(clock + 30) -- nobody answers: the peer takes its table as current

	local lines = {}
	recruit.ns.Log = function(t) lines[#lines + 1] = t end
	setRoster(recruit)
	login(recruit)
	runUntil(clock + 60)
	local S, R = recruit.ns.Store, recruit.ns.Roster
	local held, copies, mentioned = 0, 0, 0
	for i, name in ipairs(absent) do
		if S.Get(name) then held = held + 1 end
		if S.Get(aliases[i]) then copies = copies + 1 end
		for _, l in ipairs(lines) do
			if l:find(aliases[i], 1, true) then mentioned = mentioned + 1 end
		end
	end
	check(held == 3 and S.Get(old.name) ~= nil, "recruit with an empty table: the members' records arrive (" .. held .. "/3)")
	check(copies == 0 and mentioned == 0,
		("recruit with an empty table: aliases not asked for (%d stored, %d records sent)"):format(copies, mentioned))

	-- Aliases stay out of the count that guards departures.
	for i = 1, 3 do put(recruit, aliases[i], 1700000000) end
	put(recruit, "Gone One")
	put(recruit, "Gone Two")
	local sorted = { aliases[1], aliases[2], aliases[3] }
	table.sort(sorted)
	local n, why = R.Prune()
	check(n == 5 and why == "removed Gone One, Gone Two; other spellings removed: " .. table.concat(sorted, ", ")
		and #S.Owners() == 4, "aliases and departures go together (" .. why .. ")")
	put(recruit, aliases[1], 1700000000)
	for i = 1, 5 do put(recruit, "Gone " .. i) end
	n, why = R.Prune()
	check(n == 1 and why == "5 of 9 records would go: skipped; other spellings removed: " .. aliases[1]
		and S.Get("Gone 1") ~= nil and S.Get(aliases[1]) == nil, "departures refused, the alias still goes (" .. why .. ")")
	for i = 1, 5 do S.Remove("Gone " .. i) end

	-- A name heard on the guild channel is a member's, whatever it resembles.
	local speaker = "Third-Other"
	setRoster(recruit, { "Third" })
	check(R.Former(speaker) == "alias", "a name that reads as another spelling of a listed member is an alias")
	recruit.ns.Sync.heard[speaker] = true
	check(R.Former(speaker) == nil, "heard on the guild channel this session: not an alias")
	recruit.ns.Sync.heard[speaker] = nil
	check(R.Former("Gone One") == "left" and R.Former(absent[1]) == nil and R.Former(recruit.name) == nil,
		"departure, member and own record told apart")
	logout(old)
	logout(recruit)
end

-- 9. A player of another guild with the addon: its guild channel never
-- reaches this guild, and whispering a member directly gets no records
-- out and none in.
do
	local member = nodes[names[20]]
	local victim = names[1]
	local before = member.ns.Store.Get(victim).rev
	local outsider = newNode("Outsider Stranger")
	outsider.guild = "OtherGuild"
	login(outsider)
	after(3, function() outsider.ns.Sync.SetOwn(randomProfs()) end)
	runUntil(clock + 30)
	check(member.ns.Store.Get("Outsider Stranger") == nil, "another guild's record never arrives")
	check(#outsider.ns.Store.Owners() == 1, "another guild sees none of this guild's records ("
		.. #outsider.ns.Store.Owners() .. ")")

	local got, lines = 0, {}
	local onMessage = outsider.ns.Comm.OnMessage
	outsider.ns.Comm.OnMessage = function(...) got = got + 1 return onMessage(...) end
	member.ns.Log = function(t) lines[#lines + 1] = t end
	local empty = {}
	for i = 1, 16 do empty[i] = "0" end
	outsider.ns.Comm.Send("WHISPER", "B" .. table.concat(empty, ","), member.name)
	outsider.ns.Comm.Send("WHISPER", "N" .. victim, member.name)
	outsider.ns.Comm.Send("WHISPER", "R" .. victim .. "\t" .. C.ToB36(before + 1000) .. "\t"
		.. C.EncodeProfs(randomProfs()), member.name)
	runUntil(clock + 10)
	check(got == 0, "whispered B and N from outside the guild: no answer (" .. got .. " messages)")
	check(member.ns.Store.Get(victim).rev == before, "whispered R from outside the guild: not stored")
	local ignored = 0
	for _, l in ipairs(lines) do
		if l:find("not heard on the guild channel: ignored", 1, true) then ignored = ignored + 1 end
	end
	check(ignored == 3, "the three whispers logged as ignored (" .. ignored .. ")")
end

-- 10. Versions: a newer copy logs in and every online member is told once;
-- an older copy that logs in later hears of it from one player; a copy
-- without announcements shows as older.
do
	local lines, notified = {}, {}
	for _, node in pairs(nodes) do
		node.ns.Log = function(t) lines[#lines + 1] = node.name .. ": " .. t end
		node.ns.OnNewerVersion = function() notified[node.name] = (notified[node.name] or 0) + 1 end
	end
	local function count(pattern)
		local n = 0
		for _, l in ipairs(lines) do
			if l:find(pattern, 1, true) then n = n + 1 end
		end
		return n
	end
	local newer, newer2 = nodes[names[11]], nodes[names[12]]
	local older, legacy, obs = nodes[names[13]], nodes[names[14]], nodes[names[20]]
	for _, n in ipairs({ newer, newer2, older, legacy }) do logout(n) end
	runUntil(clock + 5)
	newer.ns.Version.mine, newer2.ns.Version.mine = "1.1.0", "1.1.0"
	older.ns.Version.mine, legacy.ns.Version.mine = "0.9.0", nil

	reset()
	login(newer)
	runUntil(clock + 30)
	local told, members = 0, 0
	for _, n in pairs(nodes) do
		if n.online and n.guild == "TestGuild" and n ~= newer then
			members = members + 1
			if n.ns.Version.newest == "1.1.0" and notified[n.name] == 1 then told = told + 1 end
		end
	end
	check(members > 0 and told == members, ("newer copy: %d/%d online members told once"):format(told, members))
	check(not notified["Outsider Stranger"], "another guild is not told")
	check(obs.ns.Version.Of(newer.name) == "1.1.0", "the newer copy's version is known")
	check(obs.ns.Version.Outdated(obs.name) == "1.0.0", "the player's own copy counts as older")
	check(traffic.GUILD == 4, "a newer copy's login costs no extra message (GUILD " .. traffic.GUILD .. ")")

	login(newer2)
	runUntil(clock + 30)
	local again = 0
	for _, c in pairs(notified) do
		if c > 1 then again = again + 1 end
	end
	check(again == 0, "a second copy of the same version tells nobody again (" .. again .. ")")

	reset()
	login(older)
	runUntil(clock + 30)
	check(older.ns.Version.newest == "1.1.0" and notified[older.name] == 1, "an older copy hears of the newer version at login")
	local replies = count("V sent: older copy at " .. older.name)
	check(replies >= 1 and replies <= 2, "one answer to the older copy, rarely two (" .. replies .. ")")
	local silent = count("V for " .. older.name .. " left to another player")
	check(replies + silent == 2, ("each newest copy answered or stayed silent (%d answers, %d silent)"):format(replies, silent))

	login(legacy)
	runUntil(clock + 30)
	check(obs.ns.Version.Of(legacy.name) == "" and obs.ns.Version.Outdated(legacy.name) == "",
		"a copy without announcements shows as older")
	check(count("V sent: older copy at " .. legacy.name) == 0, "a copy without announcements gets no answer")
	check(obs.db.guilds.TestGuild.versions[legacy.name] == "", "versions kept in the SavedVariables")
	check(obs.ns.Version.Outdated(newer.name) == nil, "the newest copy is not older")
end

-- 11. Wishlists: the table, then its sync on the same guild.
do
	local W = probe.ns.Wish
	local db = { guilds = { G = { wishes = {
		Good = { rev = 5, data = C.EncodeIDs({ 10, 20 }) },
		NoRev = { data = "" },
		BadIds = { rev = 1, data = "!" },
		NotATable = 3,
	} } } }
	W.Bind(db, "G")
	check(table.concat(W.Owners(), ",") == "Good", "Bind keeps only well-formed lists: " .. table.concat(W.Owners(), ","))
	check(W.Put("Ann", 2, C.EncodeIDs({ 20, 30 })), "a new list is stored")
	check(not W.Put("Ann", 2, C.EncodeIDs({ 40 })) and not W.Put("Ann", 1, C.EncodeIDs({ 40 })), "the same or an older rev is refused")
	check(not W.Put("Ann", 9, "!") and not W.Put("Ann", 9, nil) and not W.Put("", 9, "") and not W.Put("Ann", "9", ""),
		"malformed lists are refused")
	local many = {}
	for i = 1, W.MAX + 1 do many[i] = i * 3 end
	check(not W.Put("Ann", 9, C.EncodeIDs(many)), "a list over the maximum is refused")
	many[#many] = nil
	check(W.Put("Zed", 1, C.EncodeIDs(many)), "a list at the maximum is stored")
	W.Remove("Zed")
	check(table.concat(W.Wanters(20), ",") == "Ann,Good" and #W.Wanters(10) == 1 and #W.Wanters(99) == 0, "wanters per recipe, sorted")
	check(W.Put("Ann", 3, "") and #W.Wanters(30) == 0 and table.concat(W.Wanters(20), ",") == "Good", "an empty list with a higher rev clears")
	check(db.guilds.G.wishes.Ann.data == "", "the empty list is kept, so an older one cannot come back")
end

do
	local function wishes(node)
		local s = {}
		for _, owner in ipairs(node.ns.Wish.Owners()) do
			s[#s + 1] = owner .. "=" .. node.ns.Wish.Get(owner).rev
		end
		return table.concat(s, " ")
	end
	local function members()
		local list = {}
		for _, name in ipairs(names) do list[#list + 1] = nodes[name] end
		return list
	end
	-- Everyone of the first guild online and settled.
	for _, n in ipairs(members()) do
		if not n.online then login(n) end
	end
	runUntil(clock + 120)
	local late, absent, early = nodes[names[3]], nodes[names[4]], nodes[names[5]]

	-- A character that never wished anything holds no list and sends none.
	reset()
	early.ns.Sync.SetWish({})
	runUntil(clock + 10)
	check(early.ns.Wish.Get(early.name) == nil and traffic.GUILD == 0, "an empty first wishlist is not a list")

	-- A change reaches everyone online in one guild message; a long list
	-- takes more than one.
	early.ns.Sync.SetWish({ 2330, 3170 })
	early.ns.Sync.SetWish({ 2330, 3170, 18560 })
	runUntil(clock + 10)
	local holding = 0
	for _, n in ipairs(members()) do
		local w = n.ns.Wish.Get(early.name)
		if w and w.data == C.EncodeIDs({ 2330, 3170, 18560 }) then holding = holding + 1 end
	end
	check(holding == 20 and traffic.GUILD == 1 and traffic.WHISPER == 0,
		("a wishlist change: %d/20 hold it (GUILD %d, WHISPER %d)"):format(holding, traffic.GUILD, traffic.WHISPER))
	check(table.concat(late.ns.Wish.Wanters(3170), ",") == early.name, "wanters follow the synced lists")
	check(nodes["Outsider Stranger"].ns.Wish.Get(early.name) == nil, "another guild does not receive it")

	-- The last one to log in holds every list, with nobody changing anything:
	-- two members wish while it is away, one of them then leaves too.
	logout(late)
	logout(absent)
	runUntil(clock + 5)
	local long = {}
	for i = 1, late.ns.Wish.MAX do long[i] = 2000 + i * 2111 end
	nodes[names[6]].ns.Sync.SetWish(long)
	nodes[names[7]].ns.Sync.SetWish({ 2963 })
	runUntil(clock + 10)
	logout(nodes[names[7]])
	runUntil(clock + 5)
	reset()
	login(late)
	runUntil(clock + 60)
	check(wishes(late) == wishes(nodes[names[20]]) and #late.ns.Wish.Owners() == 3,
		"a late login holds every wishlist: " .. wishes(late))
	local w = late.ns.Wish.Get(names[6])
	check(w and #C.DecodeIDs(w.data) == late.ns.Wish.MAX, "a list in several messages arrives whole")
	check(late.ns.Wish.Get(names[7]) ~= nil, "the list of a member who is offline now is relayed")
	local sent = traffic.sent
	-- Peers that drew the same shortest delay all answer; one is synced with.
	check(sent.hGUILD == 1 and (sent.aGUILD or 0) >= 1 and not sent.rGUILD and sent.rWHISPER == 2 and not sent.AGUILD,
		("a login out of sync on wishlists only: one h, an answer, the two lists whispered once (h %s, a %s, r %s/%s, A %s)")
			:format(tostring(sent.hGUILD), tostring(sent.aGUILD), tostring(sent.rGUILD), tostring(sent.rWHISPER), tostring(sent.AGUILD)))

	-- In sync on both tables: V, H, h and nothing else.
	reset()
	logout(late)
	runUntil(clock + 5)
	login(late)
	runUntil(clock + 60)
	sent = traffic.sent
	check(sent.HGUILD == 1 and sent.hGUILD == 1 and not sent.aGUILD and not sent.AGUILD and traffic.WHISPER == 0,
		("in sync on both tables: one H, one h, no answer (WHISPER %d)"):format(traffic.WHISPER))

	-- A member empties its list while another is away: the empty list wins there too.
	early.ns.Sync.SetWish({})
	runUntil(clock + 10)
	login(absent)
	runUntil(clock + 60)
	login(nodes[names[7]])
	runUntil(clock + 60)
	local cleared, same = 0, 0
	for _, n in ipairs(members()) do
		local e = n.ns.Wish.Get(early.name)
		if e and e.data == "" then cleared = cleared + 1 end
		if wishes(n) == wishes(late) then same = same + 1 end
	end
	check(cleared == 20 and same == 20, ("an emptied list clears everywhere (%d/20), all tables equal (%d/20)"):format(cleared, same))
	check(snapshot(absent) == snapshot(late), "the profession records still converge")

	-- Only a character speaks for itself on the guild channel; whispers from
	-- outside the guild change nothing.
	local victim, before = names[6], wishes(late)
	early.ns.Comm.Send("GUILD", "r" .. victim .. "\t" .. C.ToB36(1900000000) .. "\t")
	local outsider = nodes["Outsider Stranger"]
	outsider.ns.Comm.Send("WHISPER", "r" .. victim .. "\t" .. C.ToB36(1900000000) .. "\t", late.name)
	outsider.ns.Comm.Send("WHISPER", "n" .. victim, late.name)
	early.ns.Comm.Send("GUILD", "r" .. early.name .. "\tnot a rev\t")
	early.ns.Comm.Send("GUILD", "r" .. early.name .. "\t" .. C.ToB36(1900000000) .. "\t!")
	runUntil(clock + 10)
	check(wishes(late) == before and late.ns.Wish.Get(early.name).data == "", "forged and malformed wishlists change nothing")
end

-- 12. Vendors seen in game: the record's form, the guild's set, its sync.
local recipeItems = {}
for _, item in pairs(dataNs.RecipeItems) do recipeItems[#recipeItems + 1] = item end
table.sort(recipeItems)
do
	local S = probe.ns.Seen
	local a, b, c = recipeItems[1], recipeItems[2], recipeItems[3]
	local seen = {
		[a] = { [340] = { name = 'Kendor "The Cook", Kabonka', map = 1453, at = 5 },
			[66] = { name = "Tharynn|cffff0000 Bouden;\tx", map = 1429, limited = true, at = 1 } },
		[b] = { [340] = { name = "Old Name", map = 1, at = 2 }, [66] = { name = "Tharynn Bouden", at = 9 } },
		[7] = "junk", junk = { [1] = {} },
	}
	local data = S.Encode(seen)
	check(data == S.Encode(seen) and not data:find("[|%c]"), "Encode is stable and carries no forbidden byte: " .. data)
	local v = S.Decode(data)
	check(v and #v == 2 and v[1].npc == 66 and v[2].npc == 340, "vendors sorted by NPC")
	check(v[2].name == 'Kendor "The Cook", Kabonka' and v[2].map == 1453 and #v[2].items == 2 and not next(v[2].limited),
		"a name with quotes and a comma, the map of the latest visit: " .. tostring(v[2].name))
	check(v[1].name == "Tharynn Bouden" and v[1].map == nil and v[1].limited[a] and not v[1].limited[b],
		"the latest name, no map, limited stock per item: " .. tostring(v[1].name))
	local long = S.Decode(S.Encode({ [a] = { [5] = { name = ("é"):rep(40) } } }))
	check(long and long[1].name == ("é"):rep(30), "a long name is cut at a character: " .. #long[1].name .. " bytes")
	check(S.Encode({}) == "" and S.Encode(nil) == "" and #S.Decode("") == 0, "nothing seen: an empty record")
	local items = C.EncodeIDs({ a, b })
	check(S.Decode("1o,0," .. items .. ",,Name") ~= nil, "a well-formed vendor")
	for what, bad in pairs({
		["a colour code in the name"] = "1o,0," .. items .. ",,Na|cffff0000me",
		["a tab in the name"] = "1o,0," .. items .. ",,Na\tme",
		["no item"] = "1o,0,,,Name",
		["NPC 0"] = "0,0," .. items .. ",,Name",
		["a missing field"] = "1o,0," .. items .. ",Name",
		["foreign bytes in the items"] = "1o,0,!,,Name",
		["more limited items than items"] = "1o,0," .. C.EncodeIDs({ a }) .. "," .. items .. ",Name",
		["a name over the maximum"] = "1o,0," .. items .. "," .. ("n"):rep(61),
	}) do
		check(S.Decode(bad) == nil, "refused: " .. what)
	end
	local many, ids = {}, {}
	for i = 1, 301 do many[i] = C.ToB36(i) .. ",0," .. C.EncodeIDs({ a }) .. ",," end
	check(S.Decode(table.concat(many, ";")) == nil and S.Decode(table.concat(many, ";", 1, 300)) ~= nil, "300 vendors at most")
	for i = 1, 201 do ids[i] = i end
	check(S.Decode("1,0," .. C.EncodeIDs(ids) .. ",,") == nil, "200 items of one vendor at most")
	check(S.Decode(("1,0," .. C.EncodeIDs({ a }) .. ",,;"):rep(600)) == nil, "a record over the size limit is refused")

	local db = { guilds = { G = { seen = {
		Good = { rev = 5, data = data },
		Bad = { rev = 1, data = "1o,0,,,Name" },
	}, known = { [a] = { [9] = { name = "Kept", map = 3 }, [8] = { name = 4 } }, junk = 1 } } } }
	S.Bind(db, "G")
	check(table.concat(S.Owners(), ",") == "Good", "Bind keeps only well-formed records")
	local k = S.Known(a)
	check(k and k[340] and k[340].name == 'Kendor "The Cook", Kabonka' and k[66].limited == true and k[9].name == "Kept"
		and k[8] == nil and db.guilds.G.known.junk == nil, "the guild's set: the records folded in, earlier entries kept, junk dropped")
	check(S.Known(b)[66].limited == nil and S.Known(7) == nil, "limited stock per item; an item that is no recipe item stays out")
	check(S.Put("Ann", 2, "2,5k," .. C.EncodeIDs({ c, 7 }) .. ",,Ann's Vendor") and S.Known(c) == nil, "a stored record is folded by its caller")
	S.Fold("Ann")
	check(S.Known(c)[2].name == "Ann's Vendor" and S.Known(c)[2].map == 200 and S.Known(7) == nil and S.Count() == 6,
		"folded: the recipe item with its vendor and map, not the other item (" .. S.Count() .. " sales)")
	S.Remove("Ann")
	check(S.Known(c)[2] ~= nil and S.Get("Ann") == nil, "a removed record leaves its sightings in the guild's set")
	S.Unbind()
	check(S.Known(a) == nil and S.Count() == 0, "unbound: no set")
end

do
	local function members()
		local list = {}
		for _, name in ipairs(names) do list[#list + 1] = nodes[name] end
		return list
	end
	local function tables(node)
		local s = {}
		for _, owner in ipairs(node.ns.Seen.Owners()) do
			s[#s + 1] = owner .. "=" .. node.ns.Seen.Get(owner).rev
		end
		return table.concat(s, " ")
	end
	for _, n in ipairs(members()) do
		if not n.online then login(n) end
	end
	runUntil(clock + 120)
	local late, early, other = nodes[names[3]], nodes[names[5]], nodes[names[8]]
	local S = early.ns.Seen

	-- An account that saw nothing holds no record and sends none.
	reset()
	early.ns.Sync.SetSeen(S.Encode({}))
	runUntil(clock + 10)
	check(S.Get(early.name) == nil and traffic.GUILD == 0, "nothing seen: no record, nothing sent")

	-- Twelve vendors selling 168 recipe items between them: the whole
	-- record goes out again at each change.
	local seen, at = {}, 0
	for v = 1, 12 do
		for i = 1, 14 do
			at = at + 1
			local item = recipeItems[at * 7]
			seen[item] = seen[item] or {}
			seen[item][200000 + v * 37] = { name = "Vendor Number " .. v .. " of the Guild", map = 1400 + v, limited = i % 5 == 0 or nil, at = at }
		end
	end
	local data = S.Encode(seen)
	early.ns.Sync.SetSeen(data)
	early.ns.Sync.SetSeen(data)
	runUntil(clock + 20)
	local holding, folded = 0, 0
	for _, n in ipairs(members()) do
		local r = n.ns.Seen.Get(early.name)
		if r and r.data == data then holding = holding + 1 end
		if n.ns.Seen.Count() == 168 then folded = folded + 1 end
	end
	check(holding == 20 and folded == 20 and traffic.WHISPER == 0 and traffic.GUILD <= 4,
		("12 vendors, 168 sales: %d/20 hold the record, %d/20 know every sale (%d bytes, GUILD %d, WHISPER %d)")
			:format(holding, folded, #data, traffic.GUILD, traffic.WHISPER))
	print(("vendors seen: a record of 12 vendors and 168 sales is %d bytes, %d guild messages"):format(#data, traffic.GUILD))
	check(nodes["Outsider Stranger"].ns.Seen.Get(early.name) == nil and nodes["Outsider Stranger"].ns.Seen.Count() == 0,
		"another guild does not receive it")
	local item = recipeItems[7]
	local k = late.ns.Seen.Known(item)
	check(k and k[200037] and k[200037].name == "Vendor Number 1 of the Guild" and k[200037].map == 1401,
		"a guildmate knows the vendor, its name and its map")

	-- A late login gets the records of members who are offline now.
	logout(late)
	runUntil(clock + 5)
	other.ns.Sync.SetSeen(S.Encode({ [recipeItems[2]] = { [77] = { name = "Somebody", map = 1411 } } }))
	runUntil(clock + 10)
	logout(other)
	runUntil(clock + 5)
	reset()
	login(late)
	runUntil(clock + 60)
	check(tables(late) == tables(nodes[names[20]]) and #late.ns.Seen.Owners() == 2 and late.ns.Seen.Known(recipeItems[2])[77],
		"a late login holds every record, an offline member's included: " .. tables(late))
	local sent = traffic.sent
	check(sent.sGUILD == 1 and (sent.tGUILD or 0) >= 1 and sent.yWHISPER == 1 and not sent.AGUILD and not sent.aGUILD,
		("out of sync on the vendors only: one s, an answer, one record whispered (s %s, t %s, y %s)")
			:format(tostring(sent.sGUILD), tostring(sent.tGUILD), tostring(sent.yWHISPER)))
	login(other)
	runUntil(clock + 60)

	-- Forged and malformed records change nothing.
	local before = tables(late)
	early.ns.Comm.Send("GUILD", "y" .. other.name .. "\t" .. C.ToB36(1900000000) .. "\t")
	nodes["Outsider Stranger"].ns.Comm.Send("WHISPER", "y" .. other.name .. "\t" .. C.ToB36(1900000000) .. "\t", late.name)
	early.ns.Comm.Send("GUILD", "y" .. early.name .. "\t" .. C.ToB36(1900000000) .. "\t1o,0,,,Name")
	runUntil(clock + 10)
	check(tables(late) == before and late.ns.Seen.Get(early.name).data == data, "forged and malformed vendor records change nothing")

	-- A member leaves: its record goes with the roster, what it saw stays.
	local all = {}
	for name in pairs(nodes) do all[#all + 1] = name end
	local entries = {}
	for _, name in ipairs(all) do
		if name ~= early.name and nodes[name].guild == late.guild then
			entries[#entries + 1] = { name = name, online = nodes[name].online }
		end
	end
	logout(early)
	runUntil(clock + 5)
	late.ns.Sync.heard = {}
	late.ns.Roster.Set(entries, #entries)
	late.ns.Roster.Prune()
	check(late.ns.Seen.Get(early.name) == nil and late.ns.Seen.Count() == 169 and late.ns.Seen.Known(item)[200037] ~= nil,
		"a departed member's record is removed, its sightings stay known (" .. late.ns.Seen.Count() .. " sales)")
end

-- 13 to 15. A guild where some players run an earlier release; which
-- tables that release syncs decides the scenario.
local oldCore = os.getenv("OLD_CORE")
local oldRoot = oldCore and oldCore:gsub("/*$", "/")

local function oldHas(module)
	local file = io.open(oldRoot .. module .. ".lua")
	if file then file:close() end
	return file ~= nil
end

-- Three players on the earlier release and four on the current one log in
-- one by one, each with professions.
local function mixedGuild()
	local modules = {}
	for _, m in ipairs(MODULES) do
		-- Only these two came after the first release; any other one missing
		-- means a wrong OLD_CORE, which loadfile then reports.
		if (m ~= "Wish" and m ~= "Seen") or oldHas(m) then
			modules[#modules + 1] = m
		end
	end
	local old, new, all = {}, {}, {}
	for i = 1, 3 do old[i] = newNode("Old" .. i .. " Copy", oldRoot, modules) end
	for i = 1, 4 do new[i] = newNode("New" .. i .. " Copy") end
	for _, n in ipairs(old) do all[#all + 1] = n end
	for _, n in ipairs(new) do all[#all + 1] = n end
	for i, n in ipairs(all) do
		n.guild = "MixedGuild"
		after(i * 20, function()
			login(n)
			after(3, function() n.ns.Sync.SetOwn(randomProfs()) end)
		end)
	end
	runUntil(clock + #all * 20 + 120)
	return old, new, all
end

-- How many of the players show the same view as the first one.
local function same(list, view)
	local ref, n = view(list[1]), 0
	for _, node in ipairs(list) do
		if view(node) == ref then n = n + 1 end
	end
	return n
end

-- A view for same(): owners and revs of one replicated table.
local function of(field)
	return function(node)
		local s = {}
		for _, owner in ipairs(node.ns[field].Owners()) do
			s[#s + 1] = owner .. "=" .. node.ns[field].Get(owner).rev
		end
		return table.concat(s, " ")
	end
end

if not oldCore then
	print("mixed versions: skipped (OLD_CORE not set)")
elseif not oldHas("Wish") then
	-- 13. A release without wishlists: its copies drop those messages
	-- whole, the profession records sync as before in both directions, and
	-- the wishlists sync among the current copies.
	local old, new, all = mixedGuild()
	local wishes = of("Wish")
	for _, n in ipairs(old) do
		check(n.ns.Wish == nil, "the earlier release has no wishlist table")
	end
	check(same(all, snapshot) == 7 and #all[1].ns.Store.Owners() == 7,
		("mixed versions: all 7 hold the 7 records (%d/7)"):format(same(all, snapshot)))

	new[1].ns.Sync.SetWish({ 2330, 3170 })
	new[2].ns.Sync.SetWish({ 2963 })
	runUntil(clock + 30)
	check(same(new, wishes) == 4 and #new[4].ns.Wish.Owners() == 2, "mixed versions: the current copies share the wishlists")
	check(same(all, snapshot) == 7 and #old[1].ns.Store.Owners() == 7, "mixed versions: wishlists leave the records alone")

	-- Changes on both sides while one of each is away, then both return:
	-- records relayed across versions, wishlists by a current copy.
	logout(old[3])
	logout(new[4])
	runUntil(clock + 5)
	old[1].ns.Sync.SetOwn(randomProfs())
	new[1].ns.Sync.SetOwn(randomProfs())
	new[3].ns.Sync.SetWish({ 18560 })
	runUntil(clock + 30)
	logout(old[1])
	logout(new[1])
	logout(new[3])
	runUntil(clock + 5)
	reset()
	login(old[3])
	runUntil(clock + 60)
	check(same({ old[3], old[2], new[2] }, snapshot) == 3, "an earlier copy catches up on records, changes of both versions included")
	check(not traffic.sent.hGUILD and not traffic.sent.aGUILD and not traffic.sent.rGUILD and not traffic.sent.rWHISPER,
		"an earlier copy's login draws no wishlist message")
	reset()
	login(new[4])
	runUntil(clock + 60)
	check(same({ new[4], old[2], new[2] }, snapshot) == 3, "a current copy catches up on records too")
	check(wishes(new[4]) == wishes(new[2]) and #new[4].ns.Wish.Owners() == 3, "and on the wishlists, an offline member's included")

	-- In sync: an earlier copy's login costs V and H; a current one's V, H
	-- and h, with no answer from either version.
	for _, n in ipairs({ old[3], new[4] }) do
		logout(n)
		runUntil(clock + 5)
		reset()
		login(n)
		runUntil(clock + 60)
		local sent = traffic.sent
		check(sent.HGUILD == 1 and not sent.AGUILD and not sent.aGUILD and traffic.WHISPER == 0
			and (sent.hGUILD or 0) == (n == new[4] and 1 or 0),
			("mixed versions: in-sync login of %s draws no answer (GUILD %d, WHISPER %d)"):format(n.name, traffic.GUILD, traffic.WHISPER))
	end

	-- A current copy alone with earlier ones: its h gets no answer and it
	-- still serves and receives records.
	logout(new[2])
	logout(new[4])
	runUntil(clock + 5)
	old[2].ns.Sync.SetOwn(randomProfs())
	runUntil(clock + 10)
	reset()
	login(new[4])
	runUntil(clock + 60)
	check(snapshot(new[4]) == snapshot(old[2]) and not traffic.sent.aGUILD,
		"a current copy among earlier ones syncs its records and waits for no wishlist answer")
	print(("mixed versions (3 earlier, 4 current): %d checks so far"):format(checks))
elseif not oldHas("Seen") then
	-- 14. A release with wishlists but without the vendors seen: its copies
	-- drop those messages whole, records and wishlists sync across both,
	-- the vendors among the current copies.
	local old, new, all = mixedGuild()
	local wishes, vendors = of("Wish"), of("Seen")
	for _, n in ipairs(old) do
		check(n.ns.Wish ~= nil and n.ns.Seen == nil, "the earlier release has wishlists and no vendors seen")
	end
	check(same(all, snapshot) == 7 and #all[1].ns.Store.Owners() == 7,
		("mixed versions: all 7 hold the 7 records (%d/7)"):format(same(all, snapshot)))
	local S = new[1].ns.Seen
	local function sale(i, npc)
		return S.Encode({ [recipeItems[i]] = { [npc] = { name = "Vendor " .. npc, map = 1411 } } })
	end
	new[1].ns.Sync.SetSeen(sale(1, 11))
	new[2].ns.Sync.SetSeen(sale(2, 22))
	old[1].ns.Sync.SetWish({ 2330 })
	new[3].ns.Sync.SetWish({ 2963 })
	runUntil(clock + 30)
	check(same(new, vendors) == 4 and #new[4].ns.Seen.Owners() == 2 and new[4].ns.Seen.Count() == 2,
		"mixed versions: the current copies share the vendors seen")
	check(same(all, wishes) == 7 and #old[2].ns.Wish.Owners() == 2, "mixed versions: wishlists cross both versions")
	check(same(all, snapshot) == 7 and #old[1].ns.Store.Owners() == 7, "mixed versions: the vendors leave the records alone")

	-- Changes while one of each is away, then both return.
	logout(old[3])
	logout(new[4])
	runUntil(clock + 5)
	old[1].ns.Sync.SetOwn(randomProfs())
	new[3].ns.Sync.SetSeen(sale(3, 33))
	runUntil(clock + 30)
	logout(new[3])
	runUntil(clock + 5)
	reset()
	login(old[3])
	runUntil(clock + 60)
	check(same({ old[3], old[2], new[2] }, snapshot) == 3, "an earlier copy catches up on records")
	check(not traffic.sent.sGUILD and not traffic.sent.tGUILD and not traffic.sent.yGUILD and not traffic.sent.yWHISPER,
		"an earlier copy's login draws no message about vendors")
	reset()
	login(new[4])
	runUntil(clock + 60)
	check(same({ new[4], old[2], new[2] }, snapshot) == 3 and vendors(new[4]) == vendors(new[2])
		and #new[4].ns.Seen.Owners() == 3 and new[4].ns.Seen.Count() == 3,
		"a current copy catches up on records and on the vendors, an offline member's included")

	-- A current copy alone with earlier ones: its s gets no answer.
	logout(new[1])
	logout(new[2])
	logout(new[4])
	runUntil(clock + 5)
	old[2].ns.Sync.SetOwn(randomProfs())
	runUntil(clock + 10)
	reset()
	login(new[4])
	runUntil(clock + 60)
	check(snapshot(new[4]) == snapshot(old[2]) and traffic.sent.sGUILD == 1 and not traffic.sent.tGUILD,
		"a current copy among earlier ones syncs its records and waits for no answer about vendors")
	print(("mixed versions, wishlists on both sides (3 earlier, 4 current): %d checks so far"):format(checks))
else
	-- 15. A release with the same three tables, such as 1.4.0: a guild
	-- whose members update on different days stays in sync on all three
	-- (docs/design.md, "Sync"), each version answering the other.
	local old, new, all = mixedGuild()
	local wishes, vendors = of("Wish"), of("Seen")
	local function sale(item, npc, name, map)
		return new[1].ns.Seen.Encode({ [item] = { [npc] = { name = name, map = map } } })
	end
	-- How many of the players hold this many records, wishlists, vendor
	-- records and known sales.
	local function holding(list, r, w, v)
		local n = 0
		for _, node in ipairs(list) do
			local ns = node.ns
			if #ns.Store.Owners() == r and #ns.Wish.Owners() == w and #ns.Seen.Owners() == v and ns.Seen.Count() == v then
				n = n + 1
			end
		end
		return n
	end
	local function equal(list)
		return same(list, snapshot) == #list and same(list, wishes) == #list and same(list, vendors) == #list
	end

	old[1].ns.Sync.SetWish({ 2330 })
	new[1].ns.Sync.SetWish({ 2963 })
	old[2].ns.Sync.SetSeen(sale(5642, 3348, "Kor'geld", 1454))
	new[2].ns.Sync.SetSeen(sale(5485, 4200, "Laird", 1439))
	runUntil(clock + 30)
	check(equal(all) and holding(all, 7, 2, 2) == 7,
		("mixed versions: records, wishlists and vendors cross both versions (%d/7)"):format(holding(all, 7, 2, 2)))

	-- Both versions change all three tables while one player of each is away.
	logout(old[3])
	logout(new[4])
	runUntil(clock + 5)
	old[1].ns.Sync.SetOwn(randomProfs())
	new[1].ns.Sync.SetOwn(randomProfs())
	old[2].ns.Sync.SetWish({ 3170 })
	new[2].ns.Sync.SetWish({ 18560 })
	old[1].ns.Sync.SetSeen(sale(6270, 3364, "Borya", 1454))
	new[3].ns.Sync.SetSeen(sale(5528, 4307, "Heldan Galesong", 1439))
	runUntil(clock + 30)

	-- Each comes back to players of the other version only.
	logout(old[1])
	logout(old[2])
	runUntil(clock + 5)
	login(old[3])
	runUntil(clock + 60)
	check(equal({ new[1], new[2], new[3], old[3] }) and holding({ old[3] }, 7, 4, 4) == 1,
		"an earlier copy catches up on all three tables from current ones")
	for _, n in ipairs({ new[1], new[2], new[3], old[3] }) do logout(n) end
	runUntil(clock + 5)
	login(old[1])
	login(old[2])
	runUntil(clock + 60)
	login(new[4])
	runUntil(clock + 60)
	check(equal({ old[1], old[2], new[4] }) and holding({ new[4] }, 7, 4, 4) == 1,
		"a current copy catches up on all three tables from earlier ones")

	-- In sync, a login of either version draws no answer from the other.
	for _, n in ipairs({ new[1], new[2], new[3], old[3] }) do login(n) end
	runUntil(clock + 60)
	for _, n in ipairs({ old[3], new[4] }) do
		logout(n)
		runUntil(clock + 5)
		reset()
		login(n)
		runUntil(clock + 60)
		local sent = traffic.sent
		check(sent.HGUILD == 1 and sent.hGUILD == 1 and sent.sGUILD == 1
			and not sent.AGUILD and not sent.aGUILD and not sent.tGUILD and traffic.WHISPER == 0,
			("mixed versions: in-sync login of %s draws no answer (GUILD %d, WHISPER %d)"):format(n.name, traffic.GUILD, traffic.WHISPER))
	end
	print(("mixed versions, all three tables on both sides (3 earlier, 4 current): %d checks so far"):format(checks))
end

-- A boss fight blocks addon messages for minutes (the player's ask: every
-- interaction works in combat): what a player does then reaches the guild
-- when the fight ends.
do
	local a, b = nodes["Player1 Surname"], nodes["Player2 Surname"]
	logout(a)
	logout(b)
	runUntil(clock + 5)
	login(a)
	login(b)
	runUntil(clock + 60)
	a.ns.Comm.stats.dropped = 0

	-- A wish starred during the fight.
	a.lockdown = true
	a.ns.Sync.SetWish({ 2963, 2964 })
	runUntil(clock + 120)
	check(a.ns.Comm.Pending() > 0 and a.ns.Comm.stats.dropped == 0,
		"a message the fight blocks is kept")
	a.lockdown = false
	runUntil(clock + 30)
	local r = b.ns.Wish.Get(a.ns.me)
	check(r and r.data == a.ns.Wish.Get(a.ns.me).data, "the wish reaches a guildmate after the fight")
	check(a.ns.Comm.Pending() == 0, "nothing left waiting")

	-- A sync asked for during the fight: a missed a change of b's.
	logout(a)
	b.ns.Sync.SetOwn(randomProfs())
	runUntil(clock + 10)
	a.online, a.lockdown = true, true
	a.ns.Sync.Hello()
	runUntil(clock + 120)
	a.lockdown = false
	runUntil(clock + 60)
	check(a.ns.Store.Get(b.ns.me).rev == b.ns.Store.Get(b.ns.me).rev, "a sync asked for in the fight runs after it")
	print(("boss fight lockdown: %d checks so far"):format(checks))
end

-- Last, since it renames a player for good: a learned form gives way to
-- another one that two echoes in a row carry.
do
	local p1 = nodes["Player1 Surname"]
	local me = p1.ns.me
	local had = p1.ns.Store.Get(me)
	check(p1.ns.Sync.confirmed and had ~= nil and p1.ns.Sync.OnOwnEcho("Player1 Renamed") == false and p1.ns.me == me,
		"a new form of the player's name is not taken at its first echo")
	check(p1.ns.Sync.OnOwnEcho("Player1 Renamed") == true and p1.ns.me == "Player1 Renamed"
		and p1.ns.Store.Get(me) == nil and p1.ns.Store.Get("Player1 Renamed") ~= nil,
		"it is at the second in a row, and the record follows")
end

print(("%d checks, %d failures"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
