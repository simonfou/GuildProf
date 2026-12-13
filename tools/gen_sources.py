#!/usr/bin/env python3
"""Generate GuildProf/Data/Sources.lua: where recipe items come from.

Usage: python3 -I tools/gen_sources.py <mangos.sqlite> > GuildProf/Data/Sources.lua

<mangos.sqlite> is the SQLite build of the vmangos world database
(github.com/vmangos/core, release db_latest; GPL-2.0), read at patch 1.12.
The recipe items are read from GuildProf/Data/Recipes.lua.

The game client holds no vendor lists or loot tables, so this describes the
1.12 world: an item the database does not know gets no entry.
"""
import collections
import os
import re
import sqlite3
import sys

PATCH = 10          # vmangos patch index of 1.12
WORLD_DROP = 50     # more creatures than this: a world drop
LISTED = 5          # creatures named for a specific drop
CHEST, FISHING_HOLE = 3, 25


def recipe_items():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "GuildProf", "Data", "Recipes.lua")
    text = open(path, encoding="utf-8").read()
    block = text[text.index("ns.RecipeItems = {"):]
    return sorted({int(m.group(1)) for m in re.finditer(r"\] = (\d+),", block)})


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main():
    db = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
    q = db.execute
    wanted = set(recipe_items())

    def latest(table, cols):
        out = {}
        for r in q(f"select entry, {cols} from {table} where patch <= ? order by entry, patch", (PATCH,)):
            out[r[0]] = r[1:]
        return out

    creatures = latest("creature_template", "name, faction, loot_id, vendor_id, level_min, level_max")
    objects = latest("gameobject_template", "name, type, data1")
    item_names = latest("item_template", "name")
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
    for r in q("select id, id2, id3, id4, id5, map, position_x, position_y from creature "
               "where patch_min <= ? and patch_max >= ?", (PATCH, PATCH)):
        for cid in r[:5]:
            if cid:
                spawns[cid].append(r[5:])

    def place(cid):
        """Where a creature stands, as Lua: an instance name, a world point
        { continent, x, y } (the spawn nearest the middle of its spawns; the
        client names its zone), or false."""
        pts = spawns.get(cid)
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

    # Loot: a negative mincountOrRef points at a reference table.
    def load(table):
        d = collections.defaultdict(list)
        for entry, item, chance, ref in q(
                f"select entry, item, ChanceOrQuestChance, mincountOrRef from {table} "
                "where patch_min <= ? and patch_max >= ?", (PATCH, PATCH)):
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
                    out[item] = max(out.get(item, 0), chance)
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
                    inv[item][entry] = max(inv[item].get(entry, 0), chance)
        return inv

    by_loot = collections.defaultdict(list)
    by_vendor_list = collections.defaultdict(list)
    for cid, c in creatures.items():
        if c[2]:
            by_loot[c[2]].append(cid)
        if c[3]:
            by_vendor_list[c[3]].append(cid)
    creature_loot = holders("creature_loot_template")
    object_loot = holders("gameobject_loot_template")
    item_loot = holders("item_loot_template")
    object_by_loot = collections.defaultdict(set)
    for g in objects.values():
        if g[1] in (CHEST, FISHING_HOLE) and g[2]:
            object_by_loot[g[2]].add(g[0])

    sold = collections.defaultdict(dict)   # item -> {creature: limited}
    for cid, item, maxcount in q("select entry, item, maxcount from npc_vendor"):
        if item in wanted and cid in creatures:
            sold[item][cid] = maxcount > 0
    for vid, item, maxcount in q("select entry, item, maxcount from npc_vendor_template"):
        if item in wanted:
            for cid in by_vendor_list.get(vid, []):
                sold[item][cid] = maxcount > 0

    rewards = collections.defaultdict(set)
    cols = ", ".join([f"RewItemId{i}" for i in range(1, 5)] + [f"RewChoiceItemId{i}" for i in range(1, 7)])
    for row in latest("quest_template", "Title, " + cols).values():
        for item in row[1:]:
            if item in wanted and row[0]:
                rewards[item].add(row[0])

    out = sys.stdout
    out.write("local _, ns = ...\n\n")
    out.write("-- Generated by tools/gen_sources.py. Do not edit.\n")
    out.write("-- Where recipe items come from in the 1.12 world, derived from the vmangos\n")
    out.write("-- world database (github.com/vmangos/core, GPL-2.0). A place is an instance\n")
    out.write("-- name, a world point { continent, x, y } whose zone the client names, or\n")
    out.write("-- false.\n")
    out.write("-- [recipeItemID] = {\n")
    out.write("--   v = { { npcID, name, place, side (\"A\", \"H\" or false), limitedStock }, ... },\n")
    out.write("--   d = { { npcID, name, place }, ... }: creatures that drop it, likeliest first,\n")
    out.write("--   n = how many creatures drop it,\n")
    out.write("--   w = { minLevel, maxLevel } of the creatures of a world drop,\n")
    out.write("--   q = { quest title, ... }, o = { chest or container name, ... } }\n")
    out.write("ns.RecipeSources = {\n")
    counts = collections.Counter()
    for item in sorted(wanted):
        parts = []
        vendors = sold.get(item, {})
        if vendors:
            rows = []
            for cid in sorted(vendors, key=lambda c: (creatures[c][0], c)):
                s = side(creatures[cid][1])
                rows.append("{ %d, %s, %s, %s, %s }" % (
                    cid, lua_str(creatures[cid][0]), place(cid),
                    lua_str(s) if s else "false", "true" if vendors[cid] else "false"))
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
        if item in rewards:
            parts.append("q = { " + ", ".join(lua_str(t) for t in sorted(rewards[item])[:3]) + " }")
            counts["quest"] += 1
        if not vendors and not droppers:
            names = {n for e in object_loot.get(item, {}) for n in object_by_loot.get(e, ())}
            names |= {item_names[e][0] for e in item_loot.get(item, {}) if e in item_names}
            if names:
                parts.append("o = { " + ", ".join(lua_str(n) for n in sorted(names)[:3]) + " }")
                counts["chest or container"] += 1
        if parts:
            out.write("\t[%d] = { %s },\n" % (item, ", ".join(parts)))
            counts["items"] += 1
    out.write("}\n")
    print(", ".join(f"{k} {v}" for k, v in sorted(counts.items())) + f", of {len(wanted)} recipe items",
          file=sys.stderr)


if __name__ == "__main__":
    main()
