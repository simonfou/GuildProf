#!/usr/bin/env python3
"""Generate GuildProf/Data/Sources.lua: where recipe items come from.

Usage: python3 -I tools/gen_sources.py <mangos.sqlite> [<profession_tooltip> <Faction.csv>
           [<questiedb> <db2_dir> [<sightings.tsv> [<allthethings>]]]]
           > GuildProf/Data/Sources.lua

<mangos.sqlite> is the SQLite build of the vmangos world database
(github.com/vmangos/core, release db_latest), read at patch 1.12: the
Classic world. <profession_tooltip> is the folder of the addon Profession
Tooltip, whose Data/RecipeSources.lua holds the recipe sources of
ForeverDB.net (GPL-3.0, credit required) for this client; <Faction.csv> is
the client's Faction table (wago.tools/db2/Faction/csv), which names the
factions. Without the last two, only the Classic world is described.
<questiedb> is the folder of the addon QuestieDB built for this client
(QuestieDB_Forever.toc holds its data); <db2_dir> holds the client tables
AreaTable, UiMapAssignment, DungeonEncounter and Map as CSV
(wago.tools/db2/<Table>/csv), which name its zones and tie a boss to its
dungeon. <sightings.tsv> lists vendors players saw in game, as
tools/sightings.py writes it. <allthethings> is the folder of the addon
All The Things (github.com/ATTWoWAddon/AllTheThings, MIT), whose
db/Camelot folder is the database it loads on this client; its files are
parsed as text.

The recipe items are read from GuildProf/Data/Recipes.lua; what another
item teaching the same recipe offers is listed under the recipe's item.
The game client holds no vendor lists or loot tables: an item neither
source knows gets no entry. Where both sources know an item, the Classic
rows stay and what ForeverDB adds is merged in; the comparison of the two
is printed on stderr. QuestieDB comes last: it gives an entry to the items
the first two leave without one and adds the vendors, creatures, quests
and containers they lack. No row of theirs is removed, since QuestieDB has
no limited stock, price, reputation or drop chance; where it differs is
printed on stderr. All The Things follows the same way: the vendors an
entry lacks, the creatures of an item no source names any for, and an
entry for an item the others leave without one. A vendor QuestieDB places on the public test realm, or
one the Classic world marks unused, is left out of every source. The
vendors seen in game come after: a vendor the data
lacks is added, one it marks as not seen on this client loses that mark
and takes the limited stock the merchant window showed; where a name
differs the data stays and the difference is printed.
"""
import base64
import collections
import csv
import glob
import os
import re
import sqlite3
import struct
import sys

PATCH = 10          # vmangos patch index of 1.12
BUILD = 5875        # client build of 1.12
WORLD_DROP = 50     # more creatures than this: a world drop
LISTED = WORLD_DROP  # creatures named for a specific drop: all of them
POCKETS = 5         # creatures named for a pickpocket
CONTAINERS = 3      # chests and containers named
FLOOR = 1.0         # chance in percent under which a secondary source is left out
NAMED_TRAINERS = 3  # more trainers than this: only their number
SPREAD = 1500       # spawns farther apart than this (yards) name no place
CHEST, FISHING_HOLE = 3, 25
LEARN_SPELL = 36    # spell effect: teach the trigger spell
CONDITION_AND, CONDITION_OR = -1, -2
CONDITION_REPUTATION, CONDITION_EVENT, CONDITION_RACE_CLASS = 5, 12, 14
CLASSES = {1: "Warrior", 2: "Paladin", 4: "Hunter", 8: "Rogue", 16: "Priest",
           64: "Shaman", 128: "Mage", 256: "Warlock", 1024: "Druid"}
# Recipes a creature teaches from its gossip script, absent from the trainer
# tables (vmangos instance_naxxramas.cpp, Master Craftsman Omarion):
# recipe spell -> (creature, faction, minimum standing).
SCRIPTED = {
    28242: (16365, 529, 7),
    28243: (16365, 529, 6),
    28244: (16365, 529, 6),
}


def recipe_items():
    """Returns {item: the recipe's listed item} and {recipe spell: that item}."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "GuildProf", "Data", "Recipes.lua")
    text = open(path, encoding="utf-8").read()
    pair = re.compile(r"\[(\d+)\] = (\d+),")
    mains = text[text.index("ns.RecipeItems = {"):text.index("ns.RecipeItemAlts = {")]
    alts = text[text.index("ns.RecipeItemAlts = {"):]
    spells = {int(m.group(1)): int(m.group(2)) for m in pair.finditer(mains)}
    wanted = {item: item for item in spells.values()}
    wanted.update((int(m.group(1)), int(m.group(2))) for m in pair.finditer(alts))
    return wanted, spells


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


LUA_PAIR = re.compile(r'\[(\d+)\]\s*=\s*"((?:[^"\\]|\\.)*)"')


def lua_pairs(text):
    """{id: string} of the [id] = "string" pairs of a piece of Lua."""
    return {int(k): re.sub(r"\\(.)", r"\1", v) for k, v in LUA_PAIR.findall(text)}


def foreverdb(folder, faction_csv):
    """The recipe sources Profession Tooltip ships, parsed as text.

    Returns the packed sources by recipe spell, the vendor records by NPC,
    the names of NPCs, objects and quests, the faction names and the
    data's date stamp."""
    text = open(os.path.join(folder, "Data", "RecipeSources.lua"), encoding="utf-8").read()
    stamp = re.search(r"ForeverDB's addon data \(([^)]+)\)", text)
    head, rest = text.split("ns.RegisterSourceNPCs({", 1)
    records = rest.split("ns.RegisterTrainerFactions({", 1)[0]
    npcs = {}
    for npc, packed in lua_pairs(records).items():
        f = packed.split("|")
        npcs[npc] = {"name": f[0], "map": int(f[1] or 0), "side": f[4] or None, "seen": f[5] == "1"}
    text = open(os.path.join(folder, "Data", "Names", "enUS.lua"), encoding="utf-8").read()
    names = {}
    for kind in "noq":
        start = re.search(r"^\s*%s = \{$" % kind, text, re.M).end()
        names[kind] = lua_pairs(text[start:text.index("\n    },", start)])
    with open(faction_csv, encoding="utf-8", newline="") as f:
        factions = {int(r["ID"]): r["Name_lang"] for r in csv.DictReader(f)}
    return lua_pairs(head), npcs, names, factions, stamp.group(1) if stamp else "unknown"


def cbor(data, at=0):
    """Decodes one CBOR value of `data` from `at`: (value, next position)."""
    head = data[at]
    major, info = head >> 5, head & 31
    at += 1
    if info < 24:
        n = info
    elif info < 28:
        size = 1 << (info - 24)
        n = int.from_bytes(data[at:at + size], "big")
        at += size
    else:
        raise ValueError("CBOR: length form %d is not handled" % info)
    if major == 0:
        return n, at
    if major == 1:
        return -1 - n, at
    if major == 2:
        return data[at:at + n], at + n
    if major == 3:
        return data[at:at + n].decode("utf-8"), at + n
    if major == 4:
        out = []
        for _ in range(n):
            value, at = cbor(data, at)
            out.append(value)
        return out, at
    if major == 5:
        out = {}
        for _ in range(n):
            key, at = cbor(data, at)
            out[key], at = cbor(data, at)
        return out, at
    if major == 7:
        if info in (20, 21):
            return info == 21, at
        if info in (22, 23):
            return None, at
        if info in (25, 26, 27):
            size = 1 << (info - 24)
            return struct.unpack(">" + "efd"[info - 25], data[at - size:at])[0], at
    raise ValueError("CBOR: type %d/%d is not handled" % (major, info))


class QuestieDB:
    """QuestieDB's data for one client, read from its TOC as text.

    The TOC stores each record as metadata lines: "## X-<Kind>-<id>-S" is a
    base64 CBOR row of the scalar fields and "## X-<Kind>-<id>-<field>" one
    table field, with the field numbers of the addon's src/meta files. A
    value "~N~" stands for N parts "-1" to "-N" to join. A Lua table whose
    keys run from 1 is stored as an array."""
    NAME = 1
    ITEM_NPC_DROPS, ITEM_OBJECT_DROPS, ITEM_ITEM_DROPS, ITEM_QUESTS, ITEM_VENDORS = 2, 3, 4, 6, 14
    NPC_MIN_LEVEL, NPC_MAX_LEVEL, NPC_RANK, NPC_SPAWNS, NPC_ZONE, NPC_SIDE, NPC_TITLE = 4, 5, 6, 7, 9, 13, 14
    OBJECT_SPAWNS, OBJECT_ZONE = 4, 5
    BOSS = 3

    def __init__(self, folder):
        tocs = sorted(glob.glob(os.path.join(folder, "QuestieDB_Forever.toc")) or glob.glob(os.path.join(folder, "*.toc")))
        self.store = {}
        with open(tocs[0], encoding="utf-8-sig") as f:
            for line in f:
                m = re.match(r"## ([^:]+): (.*)$", line.rstrip("\r\n"))
                if m:
                    self.store[m.group(1)] = m.group(2)
        self.version = self.store.get("Version", "unknown")
        # Zone symbols of the addon: an ID the client has no area for (a
        # floor of an instance) is named after the zone whose symbol it extends.
        self.zone_symbols = {}
        path = os.path.join(folder, "src", "corrections", "enum", "zones.lua")
        if os.path.exists(path):
            for name, zone in re.findall(r"^\s*([A-Z0-9_]+) = (\d+),", open(path, encoding="utf-8").read(), re.M):
                self.zone_symbols.setdefault(int(zone), name)

    def _value(self, key):
        stored = self.store.get(key)
        if stored is None:
            return None
        parts = re.match(r"^~(\d+)~$", stored)
        if parts:
            stored = "".join(self.store["%s-%d" % (key, n)] for n in range(1, int(parts.group(1)) + 1))
        data = base64.b64decode(stored + "=" * (-len(stored) % 4))
        value, end = cbor(data)
        if end != len(data):
            raise ValueError("QuestieDB: trailing bytes in " + key)
        return value

    @staticmethod
    def _keyed(value):
        """A Lua table as a dict: an array becomes {1: ..., 2: ...}."""
        if isinstance(value, list):
            return {i + 1: v for i, v in enumerate(value)}
        return value or {}

    def record(self, kind, entity, tables=()):
        """{field: value} of an entity, names as str; None when it is absent."""
        row = self._value("X-%s-%d-S" % (kind, entity))
        if row is None:
            return None
        out = {}
        for field, value in self._keyed(row).items():
            if isinstance(field, int):
                out[field] = value.decode("utf-8") if isinstance(value, bytes) else value
        for field in tables:
            value = self._value("X-%s-%d-%d" % (kind, entity, field))
            if value:
                out[field] = value
        return out

    def item(self, entity):
        return self.record("Item", entity, (self.ITEM_NPC_DROPS, self.ITEM_OBJECT_DROPS, self.ITEM_ITEM_DROPS,
                                            self.ITEM_QUESTS, self.ITEM_VENDORS))

    def npc(self, entity):
        return self.record("Npc", entity, (self.NPC_SPAWNS,))

    def game_object(self, entity):
        return self.record("Object", entity, (self.OBJECT_SPAWNS,))

    def zone_of(self, rec, spawns_field, zone_field):
        """The zone holding most of a record's spawns, else its zone field."""
        spawns = self._keyed(rec.get(spawns_field))
        if spawns:
            return max(sorted(spawns), key=lambda z: len(spawns[z]))
        return rec.get(zone_field) or None


class ClientWorld:
    """Zone and dungeon names from the client's own tables."""

    def __init__(self, folder, zone_symbols):
        def table(name):
            paths = sorted(glob.glob(os.path.join(folder, name + ".csv")) + glob.glob(os.path.join(folder, name + "-*.csv")))
            if not paths:
                raise SystemExit("missing %s CSV in %s" % (name, folder))
            with open(paths[-1], encoding="utf-8", newline="") as f:
                return list(csv.DictReader(f))

        self.areas = {int(r["ID"]): (r["AreaName_lang"], int(r["ParentAreaID"])) for r in table("AreaTable")}
        self.ui_maps = {}
        for r in table("UiMapAssignment"):
            if int(r["AreaID"]):
                self.ui_maps.setdefault(int(r["AreaID"]), int(r["UiMapID"]))
        maps = {int(r["ID"]): r["MapName_lang"] for r in table("Map")}
        found = collections.defaultdict(set)
        for r in table("DungeonEncounter"):
            if int(r["MapID"]) in maps:
                found[r["Name_lang"].lower()].add(maps[int(r["MapID"])])
        # A boss name that belongs to one dungeon only names that dungeon.
        self.encounters = {name: next(iter(where)) for name, where in found.items() if len(where) == 1}
        self.zone_symbols = zone_symbols

    def place(self, zone):
        """A zone as Lua: the UI map ID of the zone or of the zone around
        it, else the name of its outermost area, else false."""
        if zone not in self.areas and zone in self.zone_symbols:
            symbol = self.zone_symbols[zone]
            inside = [(len(s), z) for z, s in self.zone_symbols.items()
                      if z in self.areas and symbol.startswith(s + "_")]
            zone = max(inside)[1] if inside else zone
        seen = set()
        while zone in self.areas and zone not in seen:
            if zone in self.ui_maps:
                return str(self.ui_maps[zone])
            seen.add(zone)
            parent = self.areas[zone][1]
            if parent not in self.areas:
                return lua_str(self.areas[zone][0])
            zone = parent
        return "false"

    def dungeon_of(self, name):
        return self.encounters.get(name.lower())

class AllTheThings:
    """Where the addon All The Things places items, read from the category
    files of the database it loads on this client (db/Camelot).

    A category is one expression of nested constructor calls,
    "n(<npc>,{coords={...},g={r(<spell>,{itemID=<item>}),...}})": a creature,
    an encounter, a map, a header, with what it gives in "g". The files are
    parsed as text; function bodies are skipped."""
    # Categories that say what exists, not where it comes from.
    LISTS = {"NeverImplemented", "Unsorted", "Craftables", "Professions", "Character", "HiddenQuestTriggers"}
    TOKEN = re.compile(r"""
        \s+ | --[^\n]* |
        (?P<string>"(?:[^"\\]|\\.)*") |
        (?P<number>-?(?:0x[0-9a-fA-F]+|\d+\.?\d*(?:[eE][-+]?\d+)?|\.\d+)) |
        (?P<name>[A-Za-z_][A-Za-z0-9_.]*) |
        (?P<punct>[{}()\[\]=,;])
    """, re.X | re.S)
    BLOCK = re.compile(r"""
        "(?:[^"\\]|\\.)*" | --[^\n]* |
        (?<![A-Za-z0-9_.])(?P<word>function|if|do|repeat|end|until)(?![A-Za-z0-9_])
    """, re.X | re.S)

    def __init__(self, folder):
        with open(os.path.join(folder, "AllTheThings.toc"), encoding="utf-8-sig") as f:
            version = re.search(r"^## Version: (.+?)\s*$", f.read(), re.M)
        self.version = "AllTheThings " + (version.group(1) if version else "unknown")
        # The MIT notice has to travel with what is taken from the addon.
        with open(os.path.join(folder, "LICENSE"), encoding="utf-8-sig") as f:
            self.notice = [line.rstrip() for line in f.read().strip().splitlines()]
        if not any(line.startswith("Copyright") for line in self.notice) or "MIT License" not in self.notice[0]:
            raise SystemExit("All The Things: LICENSE is not the MIT notice this script expects")
        db = os.path.join(folder, "db", "Camelot")
        with open(os.path.join(db, "NameDB.lua"), encoding="utf-8-sig") as f:
            headers = dict(re.findall(r"^\s*([A-Z_]+) = (-?\d+),", f.read(), re.M))
        self.vendors = int(headers["VENDORS"])
        self.trees = {}
        for path in sorted(glob.glob(os.path.join(db, "Categories", "*.lua"))):
            name = os.path.basename(path)[:-4]
            if name in self.LISTS:
                continue
            with open(path, encoding="utf-8-sig") as f:
                text = f.read()
            for m in re.finditer(r"categories\.\w+\s*=\s*", text):
                self.text, self.at = text, m.end()
                self._next()
                self.trees.setdefault(name, []).append(self._value())
        del self.text

    def _next(self):
        while True:
            m = self.TOKEN.match(self.text, self.at)
            if not m:
                self.kind, self.tok = "end", self.text[self.at:self.at + 1]
                return
            self.at = m.end()
            if m.lastgroup:
                self.kind, self.tok = m.lastgroup, m.group(m.lastgroup)
                return

    def _expect(self, tok):
        if self.tok != tok:
            raise ValueError("All The Things: expected %r at %d: %r" % (tok, self.at, self.text[self.at - 40:self.at + 40]))
        self._next()

    def _value(self):
        """A number, a string, a table as dict (keys 1..n for its list part)
        or a call as (constructor, [arguments])."""
        kind, tok = self.kind, self.tok
        if kind == "number":
            self._next()
            return int(tok, 0) if re.fullmatch(r"-?(0x[0-9a-fA-F]+|\d+)", tok) else float(tok)
        if kind == "string":
            self._next()
            return tok[1:-1]
        if tok == "{":
            self._next()
            table, n = {}, 0
            while self.tok != "}":
                if self.tok == "[":
                    self._next()
                    key = self._value()
                    self._expect("]")
                    self._expect("=")
                    table[key] = self._value()
                elif kind_is_key(self):
                    key = self.tok
                    self._next()
                    self._expect("=")
                    table[key] = self._value()
                else:
                    n += 1
                    table[n] = self._value()
                if self.tok in (",", ";"):
                    self._next()
            self._next()
            return table
        if tok == "(":
            # (<wrapper>)(<value>): the wrapped value is what counts.
            self._next()
            inner = self._value()
            self._expect(")")
            if self.tok != "(":
                return inner
            self._next()
            value = self._value()
            self._expect(")")
            return value
        if tok == "function":
            depth = 1
            for m in self.BLOCK.finditer(self.text, self.at):
                word = m.group("word")
                if word in ("function", "if", "do", "repeat"):
                    depth += 1
                elif word in ("end", "until"):
                    depth -= 1
                    if depth == 0:
                        self.at = m.end()
                        break
            self._next()
            return None
        if kind == "name":
            self._next()
            if self.tok != "(":
                return {"true": True, "false": False}.get(tok)
            self._next()
            args = []
            while self.tok != ")":
                args.append(self._value())
                if self.tok == ",":
                    self._next()
            self._next()
            return (tok, args)
        raise ValueError("All The Things: unexpected %r at %d: %r" % (tok, self.at, self.text[self.at - 40:self.at + 40]))

    @staticmethod
    def _props(call):
        return next((a for a in call[1] if isinstance(a, dict)), {})

    @staticmethod
    def _list(value):
        return [value[k] for k in sorted(k for k in value if isinstance(k, int))] if isinstance(value, dict) else []

    def _walk(self, value, chain):
        if isinstance(value, tuple):
            yield value, chain
            chain = chain + (value,)
            value = value[1]
        for inner in value.values() if isinstance(value, dict) else value if isinstance(value, list) else ():
            if isinstance(inner, (tuple, dict, list)):
                yield from self._walk(inner, chain)

    def placements(self, wanted):
        """{item: {"v": {npc: (UI map or None, (faction, reputation points)
        or None, limited stock, "A", "H" or None)}, "d": {npc: UI map or
        None}, "o": [object, ...], "other": {what, ...}}} of the wanted
        items that the addon places somewhere and does not mark
        unobtainable or removed."""
        found = {}
        for name, trees in self.trees.items():
            for call, chain in (x for tree in trees for x in self._walk(tree, ())):
                props = self._props(call)
                first = call[1][0] if call[1] and isinstance(call[1][0], int) else None
                item = first if call[0] == "i" else props.get("itemID") if call[0] == "r" else None
                if item not in wanted:
                    continue
                if any("u" in self._props(c) or "rwp" in self._props(c) for c in chain + (call,)):
                    continue
                at = found.setdefault(wanted[item], {"v": {}, "d": {}, "o": [], "other": set()})
                under = [c[1][0] for c in chain if c[0] == "h" and c[1]]
                maps = [c[1][0] for c in chain if c[0] == "m" and c[1]]
                near = next((c for c in reversed(chain) if c[0] in ("n", "e", "q", "o", "i")), None)
                placed = False
                if near and near[0] == "n":
                    coords = self._props(near).get("coords") or {}
                    ui_map = next(iter(coords)) if len(coords) == 1 else maps[-1] if maps else None
                    if self.vendors in under or "cost" in props:
                        # The standing asked for is on the recipe or on its vendor.
                        asked = next((self._props(c)["minReputation"] for c in (call,) + chain[:chain.index(near) - 1:-1]
                                      if "minReputation" in self._props(c)), None)
                        at["v"].setdefault(near[1][0], (
                            ui_map, (asked.get(1), asked.get(2)) if isinstance(asked, dict) else None,
                            bool(props.get("isLimited")), {1: "H", 2: "A"}.get(self._props(near).get("r"))))
                    else:
                        at["d"].setdefault(near[1][0], ui_map)
                    placed = True
                elif near and near[0] == "e":
                    boss = self._props(near)
                    for cid in ([boss["npcID"]] if "npcID" in boss else []) + self._list(boss.get("crs")):
                        at["d"].setdefault(cid, None)
                        placed = True
                elif near and near[0] == "o":
                    at["o"].append(near[1][0])
                    placed = True
                for cid in self._list(props.get("crs")):
                    at["d"].setdefault(cid, maps[-1] if maps else None)
                    placed = True
                for provider in self._list(props.get("providers")):
                    if provider.get(1) == "o":
                        at["o"].append(provider.get(2))
                        placed = True
                if not placed:
                    at["other"].add("a quest" if near and near[0] == "q" else "a container" if near and near[0] == "i"
                                    else name)
        return found


def kind_is_key(parser):
    """True when the parser stands on the name of a "name = value" field."""
    return parser.kind == "name" and re.match(r"\s*=", parser.text[parser.at:]) is not None


def main():
    db = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
    q = db.execute
    wanted, spells = recipe_items()

    def latest(table, cols):
        out = {}
        for r in q(f"select entry, {cols} from {table} where patch <= ? order by entry, patch", (PATCH,)):
            out[r[0]] = r[1:]
        return out

    creatures = latest("creature_template", "name, faction, loot_id, vendor_id, level_min, level_max, "
                       "pickpocket_loot_id, trainer_id")
    objects = latest("gameobject_template", "name, type, data1")
    item_names = latest("item_template", "name, required_reputation_faction, required_reputation_rank")
    maps = latest("map_template", "map_name")
    masks = {r[0]: r[1:] for r in q("select id, our_mask, friendly_mask, hostile_mask from faction_template")}

    def side(faction):
        """"A", "H" or None (both, or neither) from the faction's masks."""
        if faction not in masks:
            return None
        our, friendly, hostile = masks[faction]
        a = not hostile & 2 and bool((our | friendly) & 2 or not hostile)
        h = not hostile & 4 and bool((our | friendly) & 4 or not hostile)
        return "A" if a and not h else "H" if h and not a else None

    spawns = collections.defaultdict(list)
    guids = collections.defaultdict(list)
    for r in q("select id, id2, id3, id4, id5, map, position_x, position_y, guid from creature "
               "where patch_min <= ? and patch_max >= ?", (PATCH, PATCH)):
        for cid in r[:5]:
            if cid:
                spawns[cid].append(r[5:8])
                guids[cid].append(r[8])
    object_spawns = collections.defaultdict(list)
    for r in q("select id, map, position_x, position_y from gameobject "
               "where patch_min <= ? and patch_max >= ?", (PATCH, PATCH)):
        object_spawns[r[0]].append(r[1:])

    def place(cid):
        """Where a creature stands: see spot()."""
        return spot(spawns.get(cid))

    def spot(pts):
        """A place as Lua: an instance name, a world point { continent, x, y }
        (the spawn nearest the middle of the spawns; the client names its
        zone), or false."""
        if not pts:
            return "false"
        m = collections.Counter(p[0] for p in pts).most_common(1)[0][0]
        pts = [p for p in pts if p[0] == m]
        if m not in (0, 1):
            return lua_str(maps[m][0]) if m in maps else "false"
        xs, ys = sorted(p[1] for p in pts), sorted(p[2] for p in pts)
        mx, my = xs[len(xs) // 2], ys[len(ys) // 2]
        _, x, y = min(pts, key=lambda p: (p[1] - mx) ** 2 + (p[2] - my) ** 2)
        return "{ %d, %d, %d }" % (m, round(x), round(y))

    def gathered(pts):
        """spot() of spawns that sit together, false when they are spread."""
        if not pts or len({p[0] for p in pts}) > 1:
            return "false"
        if pts[0][0] in (0, 1):
            xs, ys = [p[1] for p in pts], [p[2] for p in pts]
            if max(xs) - min(xs) > SPREAD or max(ys) - min(ys) > SPREAD:
                return "false"
        return spot(pts)

    factions = {}
    for fid, name in q("select id, name from faction where build <= ? order by id, build", (BUILD,)):
        factions[fid] = name
    events = {r[0]: r[1] for r in q("select entry, description from game_event")}
    event_of = collections.defaultdict(set)
    for guid, event in q("select guid, event from game_event_creature"):
        event_of[guid].add(event)
    conditions = {r[0]: r[1:] for r in q("select condition_entry, type, value1, value2, value3, value4 from conditions")}

    def reputation(faction, rank):
        return "{ %s, %d }" % (lua_str(factions[faction]), rank) if faction in factions else "false"

    def condition(cid, depth=0):
        """(faction, standing) or None, and the notes of a condition tree."""
        if cid not in conditions or depth > 5:
            return None, []
        kind, v1, v2, v3, v4 = conditions[cid]
        if kind in (CONDITION_AND, CONDITION_OR):
            rep, notes = None, []
            for child in (v1, v2, v3, v4):
                r, n = condition(child, depth + 1) if child else (None, [])
                rep = rep or r
                notes += n
            return rep, notes
        if kind == CONDITION_REPUTATION:
            return (v1, v2), []
        if kind == CONDITION_EVENT and v1 in events:
            return None, [events[v1]]
        if kind == CONDITION_RACE_CLASS:
            return None, [n + " only" for bit, n in CLASSES.items() if v2 & bit]
        return None, []

    def seasonal(cid):
        """The event's name when every spawn of the creature belongs to one."""
        found = [event_of.get(g) for g in guids.get(cid, [])]
        if found and all(found) and len(set().union(*found)) == 1:
            return events.get(next(iter(found[0])))
        return None

    # Loot: a negative mincountOrRef points at a reference table. The rows
    # of a group without a chance share what the others leave.
    def load(table):
        rows = list(q(
            f"select entry, item, ChanceOrQuestChance, mincountOrRef, groupid from {table} "
            "where patch_min <= ? and patch_max >= ?", (PATCH, PATCH)))
        given, equal = collections.Counter(), collections.Counter()
        for entry, item, chance, ref, group in rows:
            if chance:
                given[entry, group] += abs(chance)
            else:
                equal[entry, group] += 1
        d = collections.defaultdict(list)
        for entry, item, chance, ref, group in rows:
            if not chance and group:
                chance = max(0, 100 - given[entry, group]) / equal[entry, group]
            d[entry].append((item, abs(chance), ref))
        return d

    refs = load("reference_loot_template")
    memo = {}

    def in_ref(rid, stack=()):
        if rid in memo:
            return memo[rid]
        out = {}
        if rid not in stack:
            for item, chance, ref in refs.get(rid, []):
                if ref < 0:
                    for it, c in in_ref(-ref, stack + (rid,)).items():
                        out[it] = max(out.get(it, 0), c)
                elif item in wanted:
                    out[wanted[item]] = max(out.get(wanted[item], 0), chance)
        memo[rid] = out
        return out

    def holders(table):
        """item -> {loot entry: chance, for ordering only}"""
        inv = collections.defaultdict(dict)
        for entry, rows in load(table).items():
            for item, chance, ref in rows:
                if ref < 0:
                    for it, c in in_ref(-ref).items():
                        inv[it][entry] = max(inv[it].get(entry, 0), c * chance / 100)
                elif item in wanted:
                    inv[wanted[item]][entry] = max(inv[wanted[item]].get(entry, 0), chance)
        return inv

    by_loot = collections.defaultdict(list)
    by_vendor_list = collections.defaultdict(list)
    by_pocket = collections.defaultdict(list)
    by_trainer_list = collections.defaultdict(list)
    for cid, c in creatures.items():
        if c[2]:
            by_loot[c[2]].append(cid)
        if c[3]:
            by_vendor_list[c[3]].append(cid)
        if c[6]:
            by_pocket[c[6]].append(cid)
        if c[7]:
            by_trainer_list[c[7]].append(cid)
    creature_loot = holders("creature_loot_template")
    object_loot = holders("gameobject_loot_template")
    item_loot = holders("item_loot_template")
    pocket_loot = holders("pickpocketing_loot_template")
    fishing_loot = holders("fishing_loot_template")
    areas = {r[0]: r[1] for r in q("select entry, name from area_template")}
    object_by_loot = collections.defaultdict(set)
    for oid, g in objects.items():
        if g[1] in (CHEST, FISHING_HOLE) and g[2]:
            object_by_loot[g[2]].add(oid)

    # item -> {creature: (limited, (faction name, standing) or None, note or None)}
    sold = collections.defaultdict(dict)

    def sells(cid, item, maxcount, cond):
        rep, notes = condition(cond)
        if not rep and item in item_names and item_names[item][1]:
            rep = item_names[item][1:3]
        event = seasonal(cid)
        if event and event not in notes:
            notes = notes + [event]
        sold[wanted[item]][cid] = (maxcount > 0, (factions[rep[0]], rep[1]) if rep and rep[0] in factions else None,
                                   ", ".join(notes) or None)

    for cid, item, maxcount, cond in q("select entry, item, maxcount, condition_id from npc_vendor"):
        if item in wanted and cid in creatures:
            sells(cid, item, maxcount, cond)
    for vid, item, maxcount, cond in q("select entry, item, maxcount, condition_id from npc_vendor_template"):
        if item in wanted:
            for cid in by_vendor_list.get(vid, []):
                sells(cid, item, maxcount, cond)

    # A spell that teaches a recipe counts as the recipe.
    teaches = collections.defaultdict(set)
    cols = ", ".join(f"effect{i}, effectTriggerSpell{i}" for i in (1, 2, 3))
    for row in q(f"select entry, {cols} from spell_template"):
        for effect, trigger in zip(row[1::2], row[2::2]):
            if effect == LEARN_SPELL and trigger in spells:
                teaches[row[0]].add(trigger)
    for spell in spells:
        teaches[spell].add(spell)

    rewards = collections.defaultdict(set)
    cols = ", ".join([f"RewItemId{i}" for i in range(1, 5)] + [f"RewChoiceItemId{i}" for i in range(1, 7)])
    for row in latest("quest_template", "Title, RewSpell, RewSpellCast, " + cols).values():
        for item in row[3:]:
            if item in wanted and row[0]:
                rewards[wanted[item]].add(row[0])
        for spell in row[1:3]:
            for recipe in teaches.get(spell, ()):
                if row[0]:
                    rewards[spells[recipe]].add(row[0])

    # item -> {creature: reputation as Lua}, only for items the database
    # knows; its test trainers ("World ... Trainer") are left out.
    trainers = collections.defaultdict(dict)
    for table in ("npc_trainer", "npc_trainer_template"):
        for entry, spell in q(f"select entry, spell from {table} where build_min <= ? and build_max >= ?",
                              (BUILD, BUILD)):
            for recipe in teaches.get(spell, ()):
                for cid in ([entry] if table == "npc_trainer" else by_trainer_list.get(entry, [])):
                    if (spells[recipe] in item_names and cid in creatures
                            and not creatures[cid][0].startswith("World ")):
                        trainers[spells[recipe]][cid] = "false"
    for recipe, (cid, faction, rank) in SCRIPTED.items():
        if recipe in spells and cid in creatures:
            trainers[spells[recipe]][cid] = reputation(faction, rank)

    out = sys.stdout
    entries, droppers_of = {}, {}
    for item in sorted(set(wanted.values())):
        e = {}
        vendors = sold.get(item, {})
        if vendors:
            e["v"] = [{"id": cid, "name": creatures[cid][0], "place": place(cid), "side": side(creatures[cid][1]),
                       "limited": vendors[cid][0], "rep": vendors[cid][1], "note": vendors[cid][2]}
                      for cid in sorted(vendors, key=lambda c: (creatures[c][0], c))]
        droppers = {}
        for entry, chance in creature_loot.get(item, {}).items():
            for cid in by_loot.get(entry, []):
                droppers[cid] = max(droppers.get(cid, 0), chance)
        droppers_of[item] = droppers
        if len(droppers) > WORLD_DROP:
            lo = sorted(creatures[c][4] for c in droppers)
            hi = sorted(creatures[c][5] for c in droppers)
            e["w"] = (lo[len(lo) // 10], hi[len(hi) * 9 // 10])
        elif droppers:
            ranked = sorted(droppers, key=lambda c: (-droppers[c], creatures[c][0], c))
            e["d"] = [(cid, creatures[cid][0], place(cid)) for cid in ranked[:LISTED]]
            e["n"] = len(droppers)
        pockets = {}
        for entry, chance in pocket_loot.get(item, {}).items():
            for cid in by_pocket.get(entry, []):
                pockets[cid] = max(pockets.get(cid, 0), chance)
        pockets = sorted((c for c in pockets if pockets[c] >= FLOOR), key=lambda c: (-pockets[c], creatures[c][0], c))
        if pockets:
            e["p"] = [(c, creatures[c][0], place(c)) for c in pockets[:POCKETS]]
        if item in rewards:
            e["q"] = sorted(rewards[item])[:3]
        # Chests and containers, merged by name: without a vendor or a
        # creature the three likeliest, else those above the floor.
        holds = {}   # name -> [chance, spawns]
        for entry, chance in object_loot.get(item, {}).items():
            for oid in object_by_loot.get(entry, ()):
                h = holds.setdefault(objects[oid][0], [0, []])
                h[0] = max(h[0], chance)
                h[1] += object_spawns.get(oid, [])
        for entry, chance in item_loot.get(item, {}).items():
            if entry in item_names:
                h = holds.setdefault(item_names[entry][0], [0, []])
                h[0] = max(h[0], chance)
        names = sorted(holds, key=lambda n: (-holds[n][0], n))
        if vendors or droppers:
            names = [n for n in names if holds[n][0] >= FLOOR]
        if names:
            e["o"] = [(n, gathered(holds[n][1])) for n in names[:CONTAINERS]]
        waters = fishing_loot.get(item, {})
        waters = sorted({areas[a] for a in waters if waters[a] >= FLOOR and a in areas})
        if waters:
            e["f"] = waters[:3]
        teachers = trainers.get(item, {})
        if len(teachers) > NAMED_TRAINERS:
            e["t"] = len(teachers)
        elif teachers:
            e["t"] = [(cid, creatures[cid][0], place(cid), side(creatures[cid][1]), teachers[cid])
                      for cid in sorted(teachers, key=lambda c: (creatures[c][0], c))]
        if e:
            entries[item] = e

    stamp = None
    if len(sys.argv) > 3:
        sources, npcs, names, faction_names, stamp = foreverdb(sys.argv[2], sys.argv[3])
        report = collections.Counter()
        differ = collections.defaultdict(list)
        by_item = collections.defaultdict(list)
        for spell, packed in sorted(sources.items()):
            f = {field[0]: field[1:] for field in packed.split("|") if field}
            item = int(f["i"]) if "i" in f else spells.get(spell)
            if item is None:
                report["recipes without a recipe item"] += 1
            elif item not in wanted:
                report["recipe items this addon does not list"] += 1
            else:
                by_item[wanted[item]].append(f)
        for item, found in sorted(by_item.items()):
            e = entries.get(item, {})
            classic = bool(e)
            used = False

            # Vendors: the Classic rows stay; those ForeverDB saw on this
            # client come first, the others are marked unconfirmed.
            listed = {}
            for f in found:
                for npc, _, limited in re.findall(r"(\d+):(\d+):(\d)", f.get("v", "")):
                    listed[int(npc)] = limited == "1"
            faction = next((int(f["r"]) for f in found if "r" in f), None)
            favor = next((int(f["f"]) for f in found if "f" in f), None)
            listed = {npc: limited for npc, limited in listed.items() if npc in npcs}
            if listed:
                used = True
                rows = e.setdefault("v", [])
                have = {r["id"]: r for r in rows}
                rep = None
                if faction in faction_names:
                    same = {r["rep"] for r in rows if r["rep"] and r["rep"][0] == faction_names[faction]}
                    rep = same.pop() if len(same) == 1 else (faction_names[faction], None)
                    report["items with a faction"] += 1
                    if have and not any(r["rep"] for r in rows):
                        differ["faction only in ForeverDB"].append(item)
                elif have and any(r["rep"] for r in rows):
                    differ["faction only in Classic"].append(item)
                if have:
                    report["items with vendors in both"] += 1
                    if set(have) == set(listed):
                        report["  same vendors"] += 1
                    elif set(have) < set(listed):
                        report["  ForeverDB lists more"] += 1
                    elif set(have) > set(listed):
                        report["  Classic lists more"] += 1
                    else:
                        report["  each lists vendors the other lacks"] += 1
                        differ["vendor sets"].append(item)
                else:
                    report["items with vendors only in ForeverDB"] += 1
                for npc, limited in sorted(listed.items()):
                    rec = npcs[npc]
                    row = have.get(npc)
                    if row:
                        report["vendor rows in both"] += 1
                        if row["name"] != rec["name"]:
                            differ["vendor name"].append((npc, row["name"], rec["name"]))
                        if row["side"] != rec["side"]:
                            differ["vendor side"].append((npc, row["side"], rec["side"]))
                        if row["limited"] != limited:
                            differ["limited stock"].append((item, npc, row["limited"], limited))
                        # What was seen on this client wins over the Classic value.
                        if rec["seen"]:
                            row["limited"] = limited
                            row["side"] = row["side"] or rec["side"]
                    else:
                        report["vendor rows added"] += 1
                        row = {"id": npc, "name": rec["name"], "place": str(rec["map"]) if rec["map"] else "false",
                               "side": rec["side"], "limited": limited, "rep": rep,
                               "note": "%d Merchant's Favor" % favor if favor else None}
                        rows.append(row)
                    row["confirmed"] = rec["seen"]
                for row in rows:
                    if not row.get("confirmed"):
                        row["unconfirmed"] = True
                        report["vendor rows unconfirmed"] += 1
                rows.sort(key=lambda r: (not r.get("confirmed"), r["name"], r["id"]))
            elif e.get("v"):
                report["items with vendors only in Classic"] += 1

            # Drops: creatures the Classic world does not have come first,
            # creatures it has without this drop come after its own.
            creature_ids, object_ids, levels, rare = [], [], None, set()
            for f in found:
                for token in filter(None, f.get("d", "").split(",")):
                    kind, value = token[0], token[1:]
                    if kind == "w":
                        levels = tuple(int(n) for n in value.split("-"))
                        continue
                    value, _, chance = value.partition(":")
                    if kind == "=":
                        object_ids.append((None, value))
                    elif kind == "n" and int(value) not in creature_ids:
                        creature_ids.append(int(value))
                    elif kind == "o":
                        object_ids.append((int(value), names["o"].get(int(value))))
                    if chance and float(chance) < FLOOR:
                        rare.add((kind, value))
            various = any("W" in f for f in found)
            known = droppers_of.get(item, {})
            fresh, extra = [], []
            for npc in creature_ids:
                name = names["n"].get(npc) or (creatures[npc][0] if npc in creatures else None)
                if not name:
                    report["drop creatures without a name, left out"] += 1
                elif npc in known:
                    report["drop creatures in both"] += 1
                    used = True
                elif known and ("n", str(npc)) in rare:
                    report["drop creatures under the floor, left out"] += 1
                elif npc in creatures:
                    same = creatures[npc][0].lower() == name.lower()
                    if not same:
                        differ["creature name"].append((npc, creatures[npc][0], name))
                    extra.append((npc, name, place(npc) if same else "false"))
                else:
                    fresh.append((npc, name, "false"))
            if known and creature_ids:
                report["items with drop creatures in both"] += 1
                if extra:
                    report["  where ForeverDB names creatures Classic has without the drop"] += 1
            if "w" in e:
                if fresh:
                    e["d"], e["n"] = fresh[:LISTED], len(fresh)
                    report["drop creatures added"] += len(fresh)
                    used = True
                used = used or various or levels is not None
            elif "d" in e:
                room = max(0, LISTED - len(e["d"]))
                e["n"] += len(fresh) + len(extra)
                e["d"] = fresh + e["d"] + extra[:room]
                report["drop creatures added"] += len(fresh) + len(extra)
                used = used or bool(fresh or extra)
            else:
                rows = [r for npc in creature_ids for r in fresh + extra if r[0] == npc]
                if rows:
                    count = max([int(f["n"]) for f in found if "n" in f] + [len(rows)])
                    e["d"], e["n"] = rows[:LISTED], count
                    report["drop creatures added"] += len(rows)
                    used = True
                if levels is not None:
                    e["w"] = levels
                    used = True
                elif various:
                    e["w"] = True
                    used = True
            for oid, name in object_ids:
                if not name:
                    report["drop objects without a name, left out"] += 1
                elif name in [n for n, _ in e.get("o", [])]:
                    report["drop objects in both"] += 1
                    used = True
                elif ("o", str(oid)) in rare and (e.get("v") or e.get("d") or "w" in e):
                    report["drop objects under the floor, left out"] += 1
                elif len(e.get("o", [])) < CONTAINERS:
                    same = oid in objects and objects[oid][0] == name
                    e.setdefault("o", []).append((name, gathered(object_spawns.get(oid)) if same else "false"))
                    report["drop objects added"] += 1
                    used = True

            titles = []
            for f in found:
                for token in filter(None, f.get("q", "").split(",")):
                    title = token[1:] if token[0] == "=" else names["q"].get(int(token))
                    if not title:
                        report["quests without a title, left out"] += 1
                    elif title not in titles:
                        titles.append(title)
            added = [t for t in titles if t not in e.get("q", [])]
            report["quests in both"] += len(titles) - len(added)
            report["quests added"] += len(added)
            if titles:
                used = True
                if added:
                    e["q"] = (added + e.get("q", []))[:3]

            for f in found:
                if "t" in f and "t" not in e:
                    _, alliance, horde, seen = f["t"].split(":")
                    if seen != "1":
                        report["profession trainers unconfirmed, left out"] += 1
                    else:
                        e["t"] = "A" if alliance > horde else "H" if horde > alliance else 1
                        report["profession trainers added"] += 1
                        used = True
                elif "t" in f:
                    report["profession trainers in both"] += 1
                    used = True

            if used and e:
                if any("x" in f for f in found):
                    e["u"] = True
                if classic:
                    report["items in both sources"] += 1
                else:
                    report["items only in ForeverDB"] += 1
                e["s"] = 3 if classic else 2
                entries[item] = e
        print("ForeverDB " + stamp + ":", file=sys.stderr)
        for k, v in report.items():
            print(f"  {k}: {v}", file=sys.stderr)
        for k, rows in differ.items():
            print(f"  differs, {k}: {len(rows)}: {rows[:8]}", file=sys.stderr)

    questie = None
    if len(sys.argv) > 5:
        questie = QuestieDB(sys.argv[4])
        world = ClientWorld(sys.argv[5], questie.zone_symbols)
        report = collections.Counter()
        differ = collections.defaultdict(list)
        npc_cache = {}

        def npc(cid):
            if cid not in npc_cache:
                rec = questie.npc(cid)
                npc_cache[cid] = rec if rec and rec.get(questie.NAME) else None
            return npc_cache[cid]

        def npc_place(rec):
            zone = questie.zone_of(rec, questie.NPC_SPAWNS, questie.NPC_ZONE)
            where = world.place(zone) if zone else "false"
            if where == "false":
                dungeon = world.dungeon_of(rec[questie.NAME])
                where = lua_str(dungeon) if dungeon else "false"
            return where

        def is_boss(rec):
            return rec.get(questie.NPC_RANK) == questie.BOSS or world.dungeon_of(rec[questie.NAME]) is not None

        # What QuestieDB lists for a recipe's item and for the other items
        # teaching the same recipe, in its order, without repeats.
        fields = (("v", questie.ITEM_VENDORS), ("d", questie.ITEM_NPC_DROPS), ("o", questie.ITEM_OBJECT_DROPS),
                  ("c", questie.ITEM_ITEM_DROPS), ("q", questie.ITEM_QUESTS))
        by_item = {}
        for item, main in sorted(wanted.items()):
            rec = questie.item(item)
            if rec is None:
                continue
            f = by_item.setdefault(main, {key: [] for key, _ in fields})
            for key, field in fields:
                for value in rec.get(field) or []:
                    if value not in f[key]:
                        f[key].append(value)
        report["recipe items QuestieDB has no record for"] = len(set(wanted.values()) - set(by_item))

        for item, f in sorted(by_item.items()):
            e = entries.get(item, {})
            existed = bool(e)
            sourced = bool(e.get("v") or e.get("d") or "w" in e)

            # Vendors: the rows of the other sources stay, with what they
            # know of stock, price and reputation; QuestieDB adds the rest.
            rows = e.get("v", [])
            have = {r["id"] for r in rows}
            listed = [cid for cid in f["v"] if npc(cid)]
            report["vendors without a name, left out"] += len(f["v"]) - len(listed)
            if have or listed:
                kind = ("same vendors" if have == set(listed) else "only in QuestieDB" if not have
                        else "only in the other sources" if not listed
                        else "QuestieDB lists more" if have < set(listed)
                        else "the other sources list more" if have > set(listed)
                        else "each lists vendors the other lacks")
                report["items with vendors: " + kind] += 1
                if kind == "each lists vendors the other lacks":
                    differ["vendor sets"].append(item)
            new = []
            for cid in listed:
                if cid in have:
                    report["vendor rows in both"] += 1
                    continue
                rec = npc(cid)
                faction = rec.get(questie.NPC_SIDE)
                new.append({"id": cid, "name": rec[questie.NAME], "place": npc_place(rec),
                            "side": faction if faction in ("A", "H") else None,
                            "limited": False, "rep": None, "note": None})
            if new:
                report["vendor rows added"] += len(new)
                e["v"] = rows + sorted(new, key=lambda r: (r["name"], r["id"]))

            # Creatures: QuestieDB has no chances, so the bosses and the
            # elites come first. A list of the other sources is left as it
            # is; a world drop keeps its line and gains the bosses.
            droppers = [(cid, npc(cid)) for cid in f["d"] if npc(cid)]
            report["drop creatures without a name, left out"] += len(f["d"]) - len(droppers)
            droppers.sort(key=lambda d: (not is_boss(d[1]), not d[1].get(questie.NPC_RANK), d[1][questie.NAME], d[0]))
            named = [(cid, rec[questie.NAME], npc_place(rec)) for cid, rec in droppers]
            bosses = any(is_boss(rec) for _, rec in droppers)
            if "d" in e and droppers:
                ours, theirs = {r[0] for r in e["d"]}, {cid for cid, _ in droppers}
                kind = ("all in QuestieDB" if ours <= theirs else "none in QuestieDB" if not ours & theirs
                        else "some in QuestieDB")
                report["items with listed drop creatures: " + kind] += 1
                if kind == "none in QuestieDB":
                    differ["drop creatures"].append(item)
            elif "w" in e and droppers:
                if len(droppers) > WORLD_DROP:
                    report["world drops QuestieDB also spreads over many creatures"] += 1
                elif bosses or e["w"] is True:
                    # "Various creatures" gives way to their names; a level
                    # range stays next to the bosses.
                    e["d"], e["n"] = named, len(named)
                    if e["w"] is True:
                        del e["w"]
                    report["world drops that gain named creatures"] += 1
                    report["drop creatures added"] += len(named)
                else:
                    report["world drops left as they are, no boss among the creatures"] += 1
            elif droppers:
                if len(droppers) > WORLD_DROP:
                    lo = sorted(rec.get(questie.NPC_MIN_LEVEL) or 0 for _, rec in droppers)
                    hi = sorted(rec.get(questie.NPC_MAX_LEVEL) or 0 for _, rec in droppers)
                    lo, hi = lo[len(lo) // 10], hi[len(hi) * 9 // 10]
                    e["w"] = (lo, hi) if lo and hi else True
                    report["world drops added"] += 1
                else:
                    e["d"], e["n"] = named, len(named)
                    report["drop creatures added"] += len(named)
                    report["items that gain drop creatures"] += 1

            titles = []
            for quest in f["q"]:
                rec = questie.record("Quest", quest)
                if rec and rec.get(questie.NAME) and rec[questie.NAME] not in titles:
                    titles.append(rec[questie.NAME])
            added = [t for t in titles if t not in e.get("q", [])]
            report["quests in both"] += len(titles) - len(added)
            if added:
                report["quests added"] += len(added)
                e["q"] = (e.get("q", []) + added)[:3]

            # Chests and containers: without chances, only for an item no
            # vendor and no creature gives.
            if "o" not in e and not sourced and not e.get("d") and "w" not in e:
                holds = {}
                for oid in f["o"]:
                    rec = questie.game_object(oid)
                    if rec and rec.get(questie.NAME):
                        zone = questie._keyed(rec.get(questie.OBJECT_SPAWNS))
                        where = world.place(next(iter(zone))) if len(zone) == 1 else "false"
                        holds.setdefault(rec[questie.NAME], set()).add(where)
                for container in f["c"]:
                    rec = questie.record("Item", container)
                    if rec and rec.get(questie.NAME):
                        holds.setdefault(rec[questie.NAME], set()).add("false")
                if holds:
                    e["o"] = [(n, next(iter(w)) if len(w) == 1 else "false") for n, w in sorted(holds.items())][:CONTAINERS]
                    report["chests and containers added"] += len(e["o"])
            elif f["o"] or f["c"]:
                report["items whose chests and containers are left out next to another source"] += 1

            if e and not existed:
                e["s"] = 4
                entries[item] = e
                report["items only in QuestieDB"] += 1
            elif e:
                report["items in QuestieDB and another source"] += 1
        # A creature the other sources name without a place gets the one
        # QuestieDB or the client's dungeon list knows.
        for e in entries.values():
            for key in ("d", "p"):
                rows = e.get(key)
                if not rows:
                    continue
                for i, (cid, name, where) in enumerate(rows):
                    rec = npc(cid) if where == "false" else None
                    if rec and npc_place(rec) != "false":
                        rows[i] = (cid, name, npc_place(rec))
                        report["creature places added"] += 1
        print("QuestieDB " + questie.version + ":", file=sys.stderr)
        for k, v in sorted(report.items()):
            print(f"  {k}: {v}", file=sys.stderr)
        for k, rows in differ.items():
            print(f"  differs, {k}: {len(rows)}: {rows[:8]}", file=sys.stderr)

    # All The Things: what an entry lacks is added, nothing is removed.
    things = None
    if len(sys.argv) > 7:
        things = AllTheThings(sys.argv[7])
        report = collections.Counter()
        differ = collections.defaultdict(list)

        def known(cid):
            rec = npc(cid)
            if rec:
                return rec[questie.NAME], rec
            return (creatures[cid][0], None) if cid in creatures else (None, None)

        def standing(asked):
            """(faction name, standing) of All The Things' (faction, points)."""
            points = {3000: 4, 9000: 5, 21000: 6, 42000: 7}
            if not asked or asked[0] not in faction_names or asked[1] not in points:
                return None
            return (faction_names[asked[0]], points[asked[1]])

        for item, found in sorted(things.placements(wanted).items()):
            e = entries.get(item, {})
            existed = bool(e)
            have = {r["id"] for r in e.get("v", [])}
            if have or found["v"]:
                theirs = set(found["v"])
                kind = ("same vendors" if have == theirs else "only in All The Things" if not have
                        else "only in the other sources" if not theirs
                        else "All The Things lists more" if have < theirs
                        else "the other sources list more" if have > theirs
                        else "each lists vendors the other lacks")
                report["items with vendors: " + kind] += 1
                if kind == "only in the other sources":
                    differ["items All The Things places without a vendor"].append(
                        (item, sorted(r["name"] for r in e["v"])[:3]))
            new = []
            for cid, (ui_map, asked, limited, side) in sorted(found["v"].items()):
                name, rec = known(cid)
                if cid in have:
                    row = next(r for r in e["v"] if r["id"] == cid)
                    # Its limited-stock mark is counted, not used: on the
                    # sales seen in game it is wrong as often as right.
                    if row["limited"] != limited:
                        report["vendor rows whose limited stock All The Things marks otherwise"] += 1
                    if standing(asked) and row["rep"] and row["rep"][1] and standing(asked) != tuple(row["rep"]):
                        differ["reputation"].append((item, row["name"], tuple(row["rep"]), standing(asked)))
                    elif standing(asked) and not row["rep"]:
                        report["vendor rows whose reputation only All The Things gives, left as they are"] += 1
                    continue
                if not name:
                    report["vendors without a name, left out"] += 1
                    continue
                faction = rec.get(questie.NPC_SIDE) if rec else None
                new.append({"id": cid, "name": name,
                            "place": str(ui_map) if ui_map else npc_place(rec) if rec else "false",
                            "side": faction if faction in ("A", "H") else side,
                            "limited": False, "rep": standing(asked), "note": None})
            if new:
                report["vendor rows added"] += len(new)
                e["v"] = e.get("v", []) + sorted(new, key=lambda r: (r["name"], r["id"]))

            droppers = [(cid, known(cid), ui_map) for cid, ui_map in found["d"].items() if known(cid)[0]]
            named = [(cid, name, npc_place(rec) if rec and npc_place(rec) != "false" else str(ui_map) if ui_map else "false")
                     for cid, (name, rec), ui_map in droppers]
            if "d" in e and droppers:
                ours, theirs = {r[0] for r in e["d"]}, {cid for cid, _, _ in droppers}
                report["items with listed drop creatures: " + ("some in common" if ours & theirs else "none in common")] += 1
                if not ours & theirs:
                    differ["drop creatures"].append((item, sorted(r[1] for r in e["d"])[:3], sorted(n for _, n, _ in named)[:3]))
            elif droppers and ("w" not in e or e["w"] is True) and len(droppers) <= WORLD_DROP:
                e["d"], e["n"] = named, len(named)
                e.pop("w", None)
                report["items that gain named creatures"] += 1
                report["drop creatures added"] += len(named)
            elif droppers:
                report["world drops with a level range, left as they are"] += 1

            if found["o"] and not any(k in e for k in ("v", "d", "w", "o")):
                names = []
                for oid in found["o"]:
                    rec = questie.game_object(oid)
                    if rec and rec.get(questie.NAME) and rec[questie.NAME] not in names:
                        names.append(rec[questie.NAME])
                if names:
                    e["o"] = [(n, "false") for n in names[:CONTAINERS]]
                    report["chests and containers added"] += len(e["o"])

            if e and not existed:
                e["s"] = 4
                entries[item] = e
                report["items only in All The Things"] += 1
            elif not e:
                report["items placed in a way no row holds (%s)" % ", ".join(sorted(found["other"]) or ["nothing usable"])] += 1
        print(things.version + ":", file=sys.stderr)
        for k, v in sorted(report.items()):
            print(f"  {k}: {v}", file=sys.stderr)
        for k, rows in differ.items():
            print(f"  differs, {k}: {len(rows)}: {rows[:20]}", file=sys.stderr)

    # A vendor of the public test realm, or one the world data marks unused,
    # sells nothing in game: its rows are left out, whatever source lists them.
    def out_of_game(cid, name):
        if name.startswith("[UNUSED]"):
            return "marked unused"
        rec = questie.npc(cid) if questie else None
        if rec and re.search(r"\bPTR\b", "%s / %s" % (rec.get(questie.NAME) or "", rec.get(questie.NPC_TITLE) or "")):
            return "of the public test realm"
        return None

    left_out = collections.defaultdict(set)
    for item in sorted(entries):
        e = entries[item]
        kept = []
        for r in e.get("v", []):
            why = out_of_game(r["id"], r["name"])
            if why:
                left_out[r["id"], r["name"], why].add(item)
            else:
                kept.append(r)
        if "v" in e and not kept:
            del e["v"]
            if not any(k in e for k in ("w", "d", "p", "q", "o", "f", "t")):
                del entries[item]
                left_out["entries left without a source", "", ""].add(item)
        elif "v" in e:
            e["v"] = kept
    for (cid, name, why), items in sorted(left_out.items(), key=str):
        print(f"Vendor left out, {why}: {cid} {name}: {len(items)} items {sorted(items)}", file=sys.stderr)

    seen_in_game = None
    if len(sys.argv) > 6:
        report = collections.Counter()
        differ = collections.defaultdict(list)
        seen_in_game = 0
        with open(sys.argv[6], encoding="utf-8") as f:
            for line in f:
                if line.startswith("#") or not line.strip():
                    continue
                item, cid, area, limited, name = line.rstrip("\n").split("\t")
                item, cid, area, limited = int(item), int(cid), int(area), limited == "1"
                if item not in wanted:
                    report["sales of items this addon does not list, left out"] += 1
                    continue
                seen_in_game += 1
                item = wanted[item]
                e = entries.get(item)
                row = next((r for r in e.get("v", []) if r["id"] == cid), None) if e else None
                if row:
                    report["sales the data lists"] += 1
                    if row.get("unconfirmed"):
                        row["unconfirmed"] = False
                        report["vendor rows no longer marked as not seen on this client"] += 1
                    if row["place"] == "false" and area:
                        row["place"] = str(area)
                        report["vendor places added"] += 1
                    if name and row["name"] != name:
                        differ["vendor name"].append((cid, row["name"], name))
                    if row["limited"] != limited:
                        # The merchant window is the game's own answer.
                        differ["limited stock, set as seen in game"].append((item, cid, row["limited"], limited))
                        row["limited"] = limited
                elif not name:
                    report["vendors without a name, left out"] += 1
                else:
                    if e is None:
                        e = entries[item] = {"s": 4}
                        report["items only seen in game"] += 1
                    e.setdefault("v", []).append({"id": cid, "name": name, "place": str(area) if area else "false",
                                                  "side": None, "limited": limited, "rep": None, "note": None})
                    report["vendor rows added"] += 1
        for e in entries.values():
            if "v" in e:
                e["v"].sort(key=lambda r: bool(r.get("unconfirmed")))
        print("Seen in game (%d sales):" % seen_in_game, file=sys.stderr)
        for k, v in sorted(report.items()):
            print(f"  {k}: {v}", file=sys.stderr)
        for k, rows in differ.items():
            print(f"  differs, {k}: {len(rows)}: {rows[:8]}", file=sys.stderr)

    def vendor(r):
        rep = "false"
        if r["rep"]:
            rep = "{ %s, %s }" % (lua_str(r["rep"][0]), r["rep"][1] or "false")
        return "{ %d, %s, %s, %s, %s, %s, %s%s }" % (
            r["id"], lua_str(r["name"]), r["place"], lua_str(r["side"]) if r["side"] else "false",
            "true" if r["limited"] else "false", rep, lua_str(r["note"]) if r["note"] else "false",
            ", true" if r.get("unconfirmed") else "")

    def creature_rows(rows):
        return "{ " + ", ".join("{ %d, %s, %s }" % r for r in ((c, lua_str(n), p) for c, n, p in rows)) + " }"

    out.write("local _, ns = ...\n\n")
    out.write("-- Generated by tools/gen_sources.py. Do not edit.\n")
    out.write("-- Where recipe items come from. The Classic (1.12) world is derived from the\n")
    out.write("-- vmangos world database (github.com/vmangos/core).\n")
    if stamp:
        out.write("-- Data: ForeverDB.net (https://foreverdb.net). Reuse requires this credit\n")
        out.write("-- (GPL-3.0 section 7(b)). Its recipe sources (" + stamp + ") are read from\n")
        out.write("-- the addon Profession Tooltip; parts of them are Classic data (CMaNGOS\n")
        out.write("-- classic-db, GPL-3.0) until players confirm them on this client.\n")
    if questie:
        out.write("-- Vendors, creatures, quests and containers the two lack come from QuestieDB\n")
        out.write("-- " + questie.version + " (github.com/Questie/QuestieDB, GPL-3.0).\n")
    if things:
        out.write("-- Vendors, creatures and containers the others lack come from\n")
        out.write("-- " + things.version + " (github.com/ATTWoWAddon/AllTheThings), under its license:\n")
        for line in things.notice:
            out.write(("--   " + line).rstrip() + "\n")
    if seen_in_game:
        out.write("-- %d sales seen in game by players of this client are counted in.\n" % seen_in_game)
    out.write("-- A place is an instance name, a UI map ID, a world point { continent, x, y }\n")
    out.write("-- whose zone the client names, or false. A reputation is { faction name,\n")
    out.write("-- standing } with 4 for Friendly up to 7 for Exalted, false for a standing\n")
    out.write("-- that is not known; or false.\n")
    out.write("-- [recipeItemID] = {\n")
    out.write("--   v = { { npcID, name, place, side (\"A\", \"H\" or false), limitedStock,\n")
    out.write("--           reputation, note (an event, a class, a price) or false,\n")
    out.write("--           true when ForeverDB lists vendors for the item and this one was\n")
    out.write("--           not seen on this client }, ... }: those seen on it first,\n")
    out.write("--   d = { { npcID, name, place }, ... }: creatures that drop it, likeliest\n")
    out.write("--       first where a chance is known, else bosses and elites first,\n")
    out.write("--   n = how many creatures drop it, the unnamed ones included,\n")
    out.write("--   w = { minLevel, maxLevel } of the creatures of a world drop, or true,\n")
    out.write("--   p = { { npcID, name, place }, ... }: creatures it is pickpocketed from,\n")
    out.write("--   q = { quest title, ... },\n")
    out.write("--   o = { { chest or container name, place }, ... }, likeliest first,\n")
    out.write("--   f = { fishing area name, ... },\n")
    out.write("--   t = { { npcID, name, place, side, reputation }, ... }: who teaches the\n")
    out.write("--       recipe itself; a number when it is any profession trainer, \"A\" or\n")
    out.write("--       \"H\" when it is those of one side,\n")
    out.write("--   u = true: not confirmed on this client,\n")
    out.write("--   s = 2 when the entry comes from ForeverDB, 3 from ForeverDB and the\n")
    out.write("--       Classic world, 4 from neither; absent: from the Classic world }\n")
    out.write("ns.RecipeSources = {\n")
    counts = collections.Counter()
    labels = (("v", "vendor"), ("w", "world drop"), ("d", "creature drop"), ("p", "pickpocket"), ("q", "quest"),
              ("o", "chest or container"), ("f", "fishing"), ("t", "trainer"))
    for item in sorted(entries):
        e = entries[item]
        parts = []
        if "v" in e:
            parts.append("v = { " + ", ".join(vendor(r) for r in e["v"]) + " }")
        if "d" in e:
            parts.append("d = " + creature_rows(e["d"]))
            parts.append("n = %d" % e["n"])
        if "w" in e:
            parts.append("w = true" if e["w"] is True else "w = { %d, %d }" % e["w"])
        if "p" in e:
            parts.append("p = " + creature_rows(e["p"]))
        if "q" in e:
            parts.append("q = { " + ", ".join(lua_str(t) for t in e["q"]) + " }")
        if "o" in e:
            parts.append("o = { " + ", ".join("{ %s, %s }" % (lua_str(n), p) for n, p in e["o"]) + " }")
        if "f" in e:
            parts.append("f = { " + ", ".join(lua_str(n) for n in e["f"]) + " }")
        if isinstance(e.get("t"), list):
            parts.append("t = { " + ", ".join("{ %d, %s, %s, %s, %s }" % (
                cid, lua_str(name), where, lua_str(s) if s else "false", rep) for cid, name, where, s, rep in e["t"]) + " }")
        elif "t" in e:
            parts.append("t = " + (lua_str(e["t"]) if isinstance(e["t"], str) else str(e["t"])))
        if e.get("u"):
            parts.append("u = true")
        if "s" in e:
            parts.append("s = %d" % e["s"])
        out.write("\t[%d] = { %s },\n" % (item, ", ".join(parts)))
        counts["items"] += 1
        for key, label in labels:
            counts[label] += key in e
    out.write("}\n")
    print(", ".join(f"{k} {v}" for k, v in sorted(counts.items())) + f", of {len(set(wanted.values()))} recipe items",
          file=sys.stderr)


if __name__ == "__main__":
    main()
