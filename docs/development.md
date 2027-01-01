# Development

Notes for working on GuildProf. Players need only the [README](../README.md).

- Testing in game: `python3 -I tools/install.py dev` copies the working
  tree's addon folder into the AddOns folder named on the first line of
  `.addons-path` (ignored by git), `release [vX.Y.Z]` puts a released
  version back, and `status` tells which one is installed. Each install
  is compared file by file with its source and says whether `/reload` is
  enough. `dev` refuses a TOC version that has no release tag: every copy
  announces its version, and the guild would be told it is out.
- Tests (Lua 5.1): `lua-5.1 tests/run.lua` loads the pure modules
  (`GuildProf/Core/`) and simulates a guild of 22 players on a virtual
  clock: convergence, message counts, name learning, a member leaving, a
  player of another guild, version announcements, wishlists (`SEED=<n>`
  varies the timings; `OLD_CORE=<dir>` adds players running the Core
  files of an earlier release, see the head of the file). `lua-5.1 tests/order.lua` checks the work-order planner on
  fixed cases and 3000 random bags. `lua-5.1 tests/ui_smoke.lua` runs the
  whole addon against a fake client: window, recipe order, guild frame
  tab, a spellbook that loads late, removal of departed members, the
  versions seen in the guild, a work order with fake bags and mailbox,
  reagent links and auction house searches, and combat (the close
  button, the item preview, `/gp sync` under the addon message
  lockdown).
- Recipe data: `GuildProf/Data/Recipes.lua` is generated from the client's
  DB2 tables (SkillLine, SkillLineAbility, SpellEffect, SpellReagents,
  TradeSkillCategory) as CSV from wago.tools: recipes, their categories,
  and the skill at which each turns grey (the list's sort order):
  `python3 -I tools/gen_recipes.py <csv_dir> <build> > GuildProf/Data/Recipes.lua`.
  Regenerate after a client patch. The tables ItemEffect, ItemXItemEffect
  and ItemSparse give the item that teaches each recipe.
- Recipe sources: `GuildProf/Data/Sources.lua` is generated from the
  recipe items of `Recipes.lua` and seven inputs:
  `python3 -I tools/gen_sources.py <mangos.sqlite> <profession_tooltip> <Faction.csv> <questiedb> <db2_dir> <sightings.tsv> <allthethings> > GuildProf/Data/Sources.lua`.
  - `<mangos.sqlite>`: the SQLite build of the vmangos world database
    (release `db_latest` of github.com/vmangos/core), the Classic world.
  - `<profession_tooltip>`: the folder of a published version of the addon
    Profession Tooltip (the data was built from v1.4.1). Its
    `Data/RecipeSources.lua` holds ForeverDB.net's recipe sources for this
    client and `Data/Names/enUS.lua` the names of creatures, objects and
    quests. Both files are parsed as text.
  - `<Faction.csv>`: the client's Faction table as CSV from wago.tools,
    for the faction names.
  - `<questiedb>`: the folder of a published version of the addon
    QuestieDB built for this client (the data was built from v1.1.14).
    `QuestieDB_Forever.toc` holds its records as base64 CBOR metadata
    lines, decoded by the script; `src/corrections/enum/zones.lua` names
    its zones. Nothing of it is run.
  - `<db2_dir>`: a folder with the client tables AreaTable,
    UiMapAssignment, DungeonEncounter and Map as CSV from wago.tools
    (`<Table>.csv` or `<Table>-<build>.csv`): zone names, and the
    dungeon of a boss QuestieDB gives no place for.
  - `<sightings.tsv>`: the vendors players saw in game, written by
    `python3 -I tools/sightings.py <GuildProf.lua | earlier.tsv> ... > sightings.tsv`
    from the addon's SavedVariables file (the account's own sightings
    and what guildmates shared; parsed as text, no character or guild
    name in the output). An earlier list given first is kept and
    extended, so the list grows over the harvests.
  - `<allthethings>`: the folder of a published version of the addon
    All The Things (the data was built from 5.5.5): its `AllTheThings.toc`,
    its `LICENSE` (the MIT notice, copied into the generated header) and
    `db/Camelot`, the database it loads on this client. The category
    files are parsed as text; nothing of it is run.

  The script prints on stderr how the sources compare (vendors,
  creatures and quests several know, and where they differ): read it
  before keeping the output. It also names the vendors it left out as
  test-realm or unused ones, and where a sighting contradicts the
  sources. An entry must never lose a row between two generations with
  the same first three inputs:
  `lua-5.1 tools/compare_sources.lua <old Sources.lua> <new Sources.lua>`
  counts what the new file loses, changes and gains, and exits with 1 on
  a loss, each of which needs a reason (a vendor left out on purpose is
  one). Regenerate after
  `Recipes.lua` changes or when Profession Tooltip, QuestieDB or All The
  Things ships newer data: the generated file's header names the versions it was
  built from. The data of ForeverDB.net is under
  GPL-3.0 with a credit as attribution term: the header of the generated
  file and the README carry it.

Design, sync protocol and the in-game checks: [design.md](design.md).
