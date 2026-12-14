#!/usr/bin/env python3
"""Generate GuildProf/Data/Sources.lua: where recipe items come from.

Usage: python3 -I tools/gen_sources.py <mangos.sqlite> > GuildProf/Data/Sources.lua

<mangos.sqlite> is the SQLite build of the vmangos world database
(github.com/vmangos/core, release db_latest; GPL-2.0), read at patch 1.12.
The recipe items are read from GuildProf/Data/Recipes.lua; what another
item teaching the same recipe offers is listed under the recipe's item.

The game client holds no vendor lists or loot tables, so this describes the
1.12 world: an item the database does not know gets no entry.
"""
import collections
import os
import re
import sqlite3
import sys

PATCH = 10          # vmangos patch index of 1.12
BUILD = 5875        # client build of 1.12
WORLD_DROP = 50     # more creatures than this: a world drop
LISTED = 5          # creatures named for a specific drop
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

    # item -> {creature: (limited, reputation as Lua, note as Lua)}
    sold = collections.defaultdict(dict)

    def sells(cid, item, maxcount, cond):
        rep, notes = condition(cond)
        if not rep and item in item_names and item_names[item][1]:
            rep = item_names[item][1:3]
        event = seasonal(cid)
        if event and event not in notes:
            notes = notes + [event]
        sold[wanted[item]][cid] = (maxcount > 0, reputation(*rep) if rep else "false",
                                   lua_str(", ".join(notes)) if notes else "false")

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
    out.write("local _, ns = ...\n\n")
    out.write("-- Generated by tools/gen_sources.py. Do not edit.\n")
    out.write("-- Where recipe items come from in the 1.12 world, derived from the vmangos\n")
    out.write("-- world database (github.com/vmangos/core, GPL-2.0). A place is an instance\n")
    out.write("-- name, a world point { continent, x, y } whose zone the client names, or\n")
    out.write("-- false. A reputation is { faction name, standing } with 4 for Friendly up\n")
    out.write("-- to 7 for Exalted, or false.\n")
    out.write("-- [recipeItemID] = {\n")
    out.write("--   v = { { npcID, name, place, side (\"A\", \"H\" or false), limitedStock,\n")
    out.write("--           reputation, note (an event, a class) or false }, ... },\n")
    out.write("--   d = { { npcID, name, place }, ... }: creatures that drop it, likeliest first,\n")
    out.write("--   n = how many creatures drop it,\n")
    out.write("--   w = { minLevel, maxLevel } of the creatures of a world drop,\n")
    out.write("--   p = { { npcID, name, place }, ... }: creatures it is pickpocketed from,\n")
    out.write("--   q = { quest title, ... },\n")
    out.write("--   o = { { chest or container name, place }, ... }, likeliest first,\n")
    out.write("--   f = { fishing area name, ... },\n")
    out.write("--   t = { { npcID, name, place, side, reputation }, ... }: who teaches the\n")
    out.write("--       recipe itself, or their number when it is any profession trainer }\n")
    out.write("ns.RecipeSources = {\n")
    counts = collections.Counter()
    for item in sorted(set(wanted.values())):
        parts = []
        vendors = sold.get(item, {})
        if vendors:
            rows = []
            for cid in sorted(vendors, key=lambda c: (creatures[c][0], c)):
                s = side(creatures[cid][1])
                limited, rep, note = vendors[cid]
                rows.append("{ %d, %s, %s, %s, %s, %s, %s }" % (
                    cid, lua_str(creatures[cid][0]), place(cid),
                    lua_str(s) if s else "false", "true" if limited else "false", rep, note))
            parts.append("v = { " + ", ".join(rows) + " }")
            counts["vendor"] += 1
        droppers = {}
        for entry, chance in creature_loot.get(item, {}).items():
            for cid in by_loot.get(entry, []):
                droppers[cid] = max(droppers.get(cid, 0), chance)
        if len(droppers) > WORLD_DROP:
            lo = sorted(creatures[c][4] for c in droppers)
            hi = sorted(creatures[c][5] for c in droppers)
            parts.append("w = { %d, %d }" % (lo[len(lo) // 10], hi[len(hi) * 9 // 10]))
            counts["world drop"] += 1
        elif droppers:
            ranked = sorted(droppers, key=lambda c: (-droppers[c], creatures[c][0], c))
            rows = []
            for cid in ranked[:LISTED]:
                rows.append("{ %d, %s, %s }" % (cid, lua_str(creatures[cid][0]), place(cid)))
            parts.append("d = { " + ", ".join(rows) + " }")
            parts.append("n = %d" % len(droppers))
            counts["creature drop"] += 1
        pockets = {}
        for entry, chance in pocket_loot.get(item, {}).items():
            for cid in by_pocket.get(entry, []):
                pockets[cid] = max(pockets.get(cid, 0), chance)
        pockets = sorted((c for c in pockets if pockets[c] >= FLOOR), key=lambda c: (-pockets[c], creatures[c][0], c))
        if pockets:
            parts.append("p = { " + ", ".join(
                "{ %d, %s, %s }" % (c, lua_str(creatures[c][0]), place(c)) for c in pockets[:LISTED]) + " }")
            counts["pickpocket"] += 1
        if item in rewards:
            parts.append("q = { " + ", ".join(lua_str(t) for t in sorted(rewards[item])[:3]) + " }")
            counts["quest"] += 1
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
            parts.append("o = { " + ", ".join(
                "{ %s, %s }" % (lua_str(n), gathered(holds[n][1])) for n in names[:3]) + " }")
            counts["chest or container"] += 1
        waters = fishing_loot.get(item, {})
        waters = sorted({areas[a] for a in waters if waters[a] >= FLOOR and a in areas})
        if waters:
            parts.append("f = { " + ", ".join(lua_str(n) for n in waters[:3]) + " }")
            counts["fishing"] += 1
        teachers = trainers.get(item, {})
        if len(teachers) > NAMED_TRAINERS:
            parts.append("t = %d" % len(teachers))
            counts["trainer"] += 1
        elif teachers:
            rows = []
            for cid in sorted(teachers, key=lambda c: (creatures[c][0], c)):
                s = side(creatures[cid][1])
                rows.append("{ %d, %s, %s, %s, %s }" % (
                    cid, lua_str(creatures[cid][0]), place(cid), lua_str(s) if s else "false", teachers[cid]))
            parts.append("t = { " + ", ".join(rows) + " }")
            counts["trainer"] += 1
        if parts:
            out.write("\t[%d] = { %s },\n" % (item, ", ".join(parts)))
            counts["items"] += 1
    out.write("}\n")
    print(", ".join(f"{k} {v}" for k, v in sorted(counts.items())) + f", of {len(set(wanted.values()))} recipe items",
          file=sys.stderr)


if __name__ == "__main__":
    main()
