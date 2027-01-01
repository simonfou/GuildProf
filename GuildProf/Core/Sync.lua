local _, ns = ...

-- Sync protocol. Design and message costs: docs/design.md, "Sync".
--
--   V<version>                     GUILD    the sender's addon version, right before its H;
--                                           also one answer to an older copy's V
--   H<digest>                      GUILD    newcomer: hash of its whole table
--   A<newcomer>\t<digest>          GUILD    one peer whose hash differs: "sync with me"
--   B<d0>,<d1>,...,<d15>           WHISPER  newcomer -> peer: per-bucket hashes
--   M<i>:<owner=rev,...>;...       WHISPER  peer -> newcomer: entries of the buckets that differ
--   N<owner>,<owner>,...           WHISPER  newcomer -> peer: records it needs
--   R<owner>\t<rev>\t<data>        GUILD    a character's own record, when it changes
--                                  WHISPER  any record, during a sync
--
-- Three tables are synced this way, each with its own letters: the
-- profession records with the capitals above, the wishlists with the same
-- letters in lower case (h, a, b, m, n, r), the vendors seen in game with
-- s, t, u, w, x, y in that order.
--
-- Whispers are accepted only from players heard on the guild channel this
-- session: the server delivers that channel to guild members only, and
-- every sync starts there (the newcomer's H, the peer's A).
--
-- In sync (the common case) a login costs four GUILD messages (V, H, h
-- and s). A copy that does not know a message type drops it.

local Codec, Store, Comm, Wish, Seen = ns.Codec, ns.Store, ns.Comm, ns.Wish, ns.Seen
local Sync = {}
ns.Sync = Sync

local HELLO_WINDOW = 20      -- seconds the newcomer waits for an A
local ACK_DELAY_MIN = 2      -- tenths of a second
local ACK_DELAY_MAX = 15
local ACK_MEMORY = 30        -- seconds an A for a newcomer suppresses others
local PUBLISH_DELAY = 2      -- coalesce several changes of the own record

local SETTLE = 3             -- seconds for the last records of a sync to arrive
local VREPLY_MIN = 100       -- hundredths of a second before answering an older copy's V
local VREPLY_MAX = 500

local lastAnnounce = -1 -- time a V at least as new as this copy's was last heard or sent

-- Senders heard on the guild channel this session: guild members.
Sync.heard = {}

-- nil for a member; otherwise why the roster rules the record out.
local function former(owner)
	return ns.Roster ~= nil and ns.Roster.Former(owner) or nil
end
local REFUSED = { left = "left the guild", alias = "another spelling of a member" }

local function now()
	return GetTime()
end

-- Protocol trace for diagnostics (ns.Log keeps the last lines).
local function log(...)
	if ns.Log then
		ns.Log(table.concat({ ... }, " "))
	end
end

local handlers = {}

-- The sync of one table. L: its message letters; opts.retry: what a
-- second hello runs; opts.onHello(sender): a member's hello was heard;
-- opts.changed(owner): a record was stored.
local function newTable(store, L, opts)
	local T = {}

	local waiting      -- time the player's H went out, while an A is awaited
	local syncPeer
	-- A player answers others only once its own table is current: after its
	-- own sync, or after a HELLO_WINDOW in which nobody answered.
	local ready = false
	local heardOtherHello -- another player's H with a different digest, while not ready
	local retried
	local plannedAck = {} -- newcomer -> true while an A to it is scheduled
	local heardAck = {}   -- newcomer -> time an A for it was heard
	local publishPlanned

	local function sendRecord(kind, owner, target)
		local r = store.Get(owner)
		if r then
			Comm.Send(kind, L.R .. owner .. "\t" .. Codec.ToB36(r.rev) .. "\t" .. r.data, target)
		end
	end

	function T.Hello()
		if not store.IsBound() or ns.solo then
			return
		end
		waiting, syncPeer = now(), nil
		log(L.H .. " queued", store.Digest(), #store.Owners() .. " records")
		-- The wait for an answer runs from when the H leaves.
		Comm.Send("GUILD", L.H .. store.Digest(), nil, function()
			waiting = now()
			local sent = waiting
			C_Timer.After(HELLO_WINDOW, function()
				if waiting ~= sent then
					return -- answered, or a newer H went out
				end
				waiting = nil
				ready = true
				log(L.H .. ": no answer, table taken as current")
				-- Two players who logged in together with stale tables could
				-- not answer each other: try once more now that both answer.
				if heardOtherHello and not retried then
					retried = true
					C_Timer.After(ns.random(5, 30) / 10, opts.retry or T.Hello)
				end
			end)
		end)
	end

	-- Stores the player's own record when `data` differs from it, and
	-- broadcasts it.
	function T.SetOwn(data)
		if not store.IsBound() or not ns.me then
			return
		end
		local cur = store.Get(ns.me)
		if cur and cur.data == data then
			return
		end
		-- Server time keeps revs increasing across devices and lost SavedVariables.
		local rev = math.max(GetServerTime(), cur and (cur.rev + 1) or 0)
		store.Put(ns.me, rev, data)
		opts.changed(ns.me)
		if not ns.solo and not publishPlanned then
			publishPlanned = true
			C_Timer.After(PUBLISH_DELAY, function()
				publishPlanned = false
				log(L.R .. " own published")
				sendRecord("GUILD", ns.me)
			end)
		end
	end

	-- The player's own record again, e.g. once the server's form of the name is known.
	function T.PublishOwn()
		if store.IsBound() and ns.me and store.Get(ns.me) then
			sendRecord("GUILD", ns.me)
		end
	end

	handlers[L.H] = function(body, channel, sender)
		if channel ~= "GUILD" then
			return
		end
		if opts.onHello then
			opts.onHello(sender)
		end
		if plannedAck[sender] then
			return
		end
		if body == store.Digest() then
			log(L.H .. " from", sender, "in sync")
			return
		end
		if not ready then
			heardOtherHello = true
			log(L.H .. " from", sender, "differs; not answering before own sync")
			return
		end
		plannedAck[sender] = true
		C_Timer.After(ns.random(ACK_DELAY_MIN, ACK_DELAY_MAX) / 10, function()
			plannedAck[sender] = nil
			local heard = heardAck[sender]
			if heard and now() - heard < ACK_MEMORY then
				log(L.A .. " for", sender, "left to another peer")
				return
			end
			log(L.A .. " sent for", sender)
			Comm.Send("GUILD", L.A .. sender .. "\t" .. store.Digest())
		end)
	end

	handlers[L.A] = function(body, channel, sender)
		local newcomer, digest = body:match("^([^\t]+)\t(.*)$")
		if not newcomer or channel ~= "GUILD" then
			return
		end
		heardAck[newcomer] = now()
		if newcomer ~= ns.me or not waiting or syncPeer then
			return
		end
		if now() - waiting > HELLO_WINDOW then
			return
		end
		if digest == store.Digest() then
			waiting, ready = nil, true
			return
		end
		syncPeer = sender
		log(L.A .. " from", sender, "-> " .. L.B .. " sent")
		local list = {}
		local buckets = store.BucketDigests()
		for i = 0, store.BUCKETS - 1 do
			list[#list + 1] = buckets[i]
		end
		Comm.Send("WHISPER", L.B .. table.concat(list, ","), sender)
	end

	handlers[L.B] = function(body, channel, sender)
		if channel ~= "WHISPER" then
			return
		end
		local theirs = {}
		for d in (body .. ","):gmatch("([^,]*),") do
			theirs[#theirs + 1] = d
		end
		local mine = store.BucketDigests()
		local parts = {}
		for i = 0, store.BUCKETS - 1 do
			if theirs[i + 1] ~= mine[i] then
				parts[#parts + 1] = Codec.ToB36(i) .. ":" .. store.BucketLine(i)
			end
		end
		log(L.B .. " from", sender, "-> " .. L.M .. " with", #parts, "buckets")
		Comm.Send("WHISPER", L.M .. table.concat(parts, ";"), sender)
	end

	handlers[L.M] = function(body, channel, sender)
		if channel ~= "WHISPER" or sender ~= syncPeer then
			return
		end
		syncPeer, waiting = nil, nil
		C_Timer.After(SETTLE, function()
			ready = true
		end)
		local need, pushed = {}, 0
		if body == "" then
			log(L.M .. " from", sender, "empty")
			return
		end
		for chunk in (body .. ";"):gmatch("([^;]*);") do
			local i, line = chunk:match("^([0-9a-z]+):(.*)$")
			i = i and Codec.FromB36(i)
			if i then
				local theirs = {}
				for owner, rev in (line .. ","):gmatch("([^,=]+)=([0-9a-z]+),") do
					theirs[owner] = Codec.FromB36(rev)
					local r = store.Get(owner)
					if (not r or r.rev < theirs[owner]) and not former(owner) then
						need[#need + 1] = owner
					end
				end
				for _, owner in ipairs(store.Owners()) do
					if store.BucketOf(owner) == i then
						local t = theirs[owner]
						if not t or t < store.Get(owner).rev then
							-- The player's own record goes to the whole guild:
							-- if this peer had it stale, so may the others.
							if owner == ns.me then
								log("own record stale at", sender, "-> published")
								sendRecord("GUILD", owner)
							else
								sendRecord("WHISPER", owner, sender)
							end
							pushed = pushed + 1
						end
					end
				end
			end
		end
		log(L.M .. " from", sender, "-> need", #need, "push", pushed)
		if #need > 0 then
			Comm.Send("WHISPER", L.N .. table.concat(need, ","), sender)
		end
	end

	handlers[L.N] = function(body, channel, sender)
		if channel ~= "WHISPER" then
			return
		end
		local n = 0
		for owner in (body .. ","):gmatch("([^,]+),") do
			sendRecord("WHISPER", owner, sender)
			n = n + 1
		end
		log(L.N .. " from", sender, "->", n, "records")
	end

	handlers[L.R] = function(body, channel, sender)
		local owner, rev, data = body:match("^([^\t]+)\t([0-9a-z]+)\t(.*)$")
		rev = rev and Codec.FromB36(rev)
		if not rev then
			return
		end
		-- On the guild channel a character only speaks for itself.
		if channel == "GUILD" and owner ~= sender then
			return
		end
		-- A relayed record stays out when its character left the guild, or
		-- when its name is another spelling of a member's.
		local why = channel ~= "GUILD" and former(owner)
		if why then
			log(L.R, channel, "from", sender, "for", owner, REFUSED[why] .. ": dropped")
			return
		end
		if store.Put(owner, rev, data) then
			log(L.R, channel, "from", sender, "for", owner, "stored")
			opts.changed(owner)
		else
			log(L.R, channel, "from", sender, "for", owner, "not newer")
		end
	end

	return T
end

local records, wishes, seen

function Sync.Hello()
	if not Store.IsBound() or ns.solo then
		return
	end
	Sync.lastHello = now()
	local Version = ns.Version
	if Version and Version.mine then
		Comm.Send("GUILD", "V" .. Version.mine)
	end
	records.Hello()
	wishes.Hello()
	seen.Hello()
end

records = newTable(Store, { H = "H", A = "A", B = "B", M = "M", N = "N", R = "R" }, {
	retry = Sync.Hello,
	onHello = function(sender)
		if ns.Version then
			ns.Version.OnHello(sender)
		end
	end,
	changed = function(owner)
		if ns.OnRecordChanged then
			ns.OnRecordChanged(owner)
		end
	end,
})

wishes = newTable(Wish, { H = "h", A = "a", B = "b", M = "m", N = "n", R = "r" }, {
	changed = function(owner)
		if ns.OnWishChanged then
			ns.OnWishChanged(owner)
		end
	end,
})

seen = newTable(Seen, { H = "s", A = "t", B = "u", M = "w", N = "x", R = "y" }, {
	changed = function(owner)
		Seen.Fold(owner)
		if ns.OnSeenChanged then
			ns.OnSeenChanged(owner)
		end
	end,
})

-- A sync when none ran in the last `age` seconds (e.g. on opening the window).
function Sync.HelloIfStale(age)
	if not Sync.lastHello or now() - Sync.lastHello > age then
		Sync.Hello()
	end
end

-- Rebuilds the player's own record from the scanner's view and broadcasts it when
-- it changed. `profs` uses the Codec.EncodeProfs shape.
function Sync.SetOwn(profs)
	records.SetOwn(Codec.EncodeProfs(profs))
end

-- The player's own wishlist, an array of recipe IDs, broadcast when it
-- changed. A character that never wished anything holds no list.
function Sync.SetWish(ids)
	local data = Codec.EncodeIDs(ids)
	if data == "" and not (ns.me and Wish.Get(ns.me)) then
		return
	end
	wishes.SetOwn(data)
end

-- The vendors the player's account saw, as Seen.Encode writes them,
-- broadcast when they changed. An account that saw none holds no record.
function Sync.SetSeen(data)
	if data == "" and not (ns.me and Seen.Get(ns.me)) then
		return
	end
	seen.SetOwn(data)
end

function Sync.PublishOwn()
	records.PublishOwn()
	wishes.PublishOwn()
	seen.PublishOwn()
end

-- The key other players see for the player is the `sender` the server puts
-- on the player's messages ("First Surname" on Forever, which the client's
-- own name APIs do not spell the same way). Comm calls this with the sender
-- of the echo of the player's own GUILD message, which gives that exact
-- form. Returns false when the sender cannot be the player.
function Sync.OnOwnEcho(sender)
	local base = ns.baseName
	if not base or type(sender) ~= "string" or sender:sub(1, #base) ~= base then
		return false
	end
	-- Two members can send the same text at the same moment, and one's name
	-- can start with the other's: the name must end where the player's does.
	local after = sender:sub(#base + 1, #base + 1)
	if after ~= "" and after ~= " " and after ~= "-" then
		return false
	end
	if sender == ns.me then
		Sync.confirmed, Sync.other = true, nil
		return true
	end
	-- A member with the same first name can do the same. A form learned from
	-- an echo, in this session or a saved one, gives way to another only
	-- when two echoes in a row carry it.
	if Sync.confirmed and Sync.other ~= sender then
		Sync.other = sender
		return false
	end
	Sync.confirmed, Sync.other = true, nil
	if sender ~= ns.me then
		local renamed = ns.me and (Store.Get(ns.me) or Wish.Get(ns.me) or Seen.Get(ns.me))
		if ns.me then
			Store.Rename(ns.me, sender)
			Wish.Rename(ns.me, sender)
			Seen.Rename(ns.me, sender)
		end
		ns.me = sender
		if ns.OnOwnName then
			ns.OnOwnName(sender)
		end
		-- Anything sent under the guessed name was refused by the others.
		if renamed then
			C_Timer.After(1, Sync.PublishOwn)
		end
	end
	return true
end
ns.OnOwnEcho = Sync.OnOwnEcho

handlers.V = function(body, channel, sender)
	local Version = ns.Version
	if channel ~= "GUILD" or not Version then
		return
	end
	local c = Version.OnV(sender, body)
	if c == nil then
		return
	end
	if c >= 0 then
		lastAnnounce = now()
		return
	end
	-- An older copy announced itself: one player on the newest version
	-- answers, so that copy learns a newer one exists.
	if Version.newest then
		return
	end
	local heard = now()
	C_Timer.After(ns.random(VREPLY_MIN, VREPLY_MAX) / 100, function()
		if lastAnnounce >= heard then
			log("V for", sender, "left to another player")
			return
		end
		lastAnnounce = now()
		log("V sent: older copy at", sender, body)
		Comm.Send("GUILD", "V" .. Version.mine)
	end)
end

function Sync.OnBody(body, channel, sender)
	if channel == "GUILD" then
		Sync.heard[sender] = true
	elseif not Sync.heard[sender] then
		log(body:sub(1, 1), "whisper from", sender, "not heard on the guild channel: ignored")
		return
	end
	if sender == ns.me or not Store.IsBound() then
		return
	end
	local h = handlers[body:sub(1, 1)]
	if h then
		h(body:sub(2), channel, sender)
	end
end

Comm.SetHandler(Sync.OnBody)
