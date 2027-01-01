# GuildProf

A World of Warcraft addon for WoW Forever: which guild members can craft what.

Every member runs the addon. It reads the member's professions and known
recipes, shares them with the guild over addon messages, and shows the
whole guild's crafting in one window, offline members included. Nothing
leaves the guild.

## Status

In use on WoW Forever (1.60.x), the only target client. Releases:
[github.com/simonfou/GuildProf/releases](https://github.com/simonfou/GuildProf/releases),
also on [CurseForge](https://www.curseforge.com/wow/addons/guildprof).

## Install

The simplest way is the CurseForge app: it installs GuildProf and keeps
it up to date. To install by hand:

1. Download **[GuildProf.zip](https://github.com/simonfou/GuildProf/releases/latest/download/GuildProf.zip)**
   (the latest release). GitHub's green **Code** button downloads the
   source tree instead, with files the game does not need.
2. In the Battle.net app, select World of Warcraft and its **Forever**
   version, click the gear next to **Play**, then **Show in Explorer**
   (**Show in Finder** on a Mac). Open `_forever_` if the window is not
   already in it, then `Interface`, then `AddOns`. Create `Interface` and
   `AddOns` if they are missing (exact spelling).
3. Double-click `GuildProf.zip` to open it and drag the **GuildProf**
   folder it contains into `AddOns`. The result is
   `AddOns\GuildProf\GuildProf.toc`. Windows' **Extract All** adds a
   second folder level (`AddOns\GuildProf\GuildProf\`), which the game
   does not load. On a Mac, double-clicking extracts the zip: drag the
   `GuildProf` folder that appears.
4. Quit and restart the game (a `/reload` does not pick up a new addon).
   At character select, **AddOns** lists GuildProf.

**Update** (the CurseForge app does this on its own): delete the old
`AddOns\GuildProf` folder, then repeat steps 1, 3 and 4. Shared data is
kept in the game's `WTF` folder and survives updates.

**Requirements**: every guild member who wants to share runs the addon.
Forever trial accounts cannot send addon messages, so they cannot share
their data.

## Use

- `/gp`, or the GuildProf tab on the side of the guild frame, opens the
  window: professions on the left; in the middle, the guild members who
  have the selected profession (skill, recipe count) followed by the
  recipes someone in the guild knows, grouped by category in the
  profession window's order, highest level first (with a search box;
  click a category to fold it); on the right, the selected recipe with
  its reagents and who can craft it, online members first.
- Hover a recipe or reagent for its item tooltip, a member for their
  skill, recipe count and addon version; shift-click a recipe or reagent
  to link it in chat, or with the auction house open, to search for it;
  click a member to see only their recipes; right-click a member
  or click a crafter to whisper them.
- **Recipes nobody knows**: at the bottom of each profession, the folded
  section **Not known in the guild** lists the recipes taught by an item
  that no member has learned yet. Select one to see the item that
  teaches it and where to find it: the vendors that sell it (zone,
  faction, limited stock, the reputation or seasonal event they ask
  for), who teaches the recipe, the creatures or chests that drop it,
  the quests that reward it. A long list of creatures shows three of
  them: click the sources to list them all. This comes from
  [ForeverDB.net](https://foreverdb.net) and from Classic data, which can
  differ on your realm; a vendor you visited yourself is remembered and
  listed first, marked "seen in game". The vendors you visited are
  shared with the guild like the recipes: those a guildmate visited are
  listed next, marked "seen by a guildmate".
- **Wishlist**: click the star of a recipe nobody knows to wish it. The
  **Wishlist** entry at the top of the left column lists what every
  member wishes, by profession, with who wishes it. The tooltip of an
  item that teaches a wished recipe names those members wherever the
  item shows up (a loot roll, a bag, a vendor), so a pattern that drops
  in a dungeon can go to the member who wants it. A loot roll on such an
  item also prints a line in your own chat, and so does a vendor selling
  a recipe from your list. A wish ends on its own once a guild member
  knows the recipe.
- **Work order by mail**: at a mailbox, select a recipe, tick the
  reagents you send (ticked by default when your bags hold enough; the
  crafter uses their own for the others), then click the mail icon at
  the end of a crafter's row. GuildProf opens the Send Mail tab, fills
  the recipient, a subject and a message listing what is included and
  what the crafter supplies, and attaches the ticked reagents with their
  exact counts, splitting a stack when needed (one free bag slot per
  split). Check the mail and click Send. One craft per mail; without a
  mailbox, a red error says so.
- Recipes and skill levels are read from the spellbook at login, a few
  more times during the first minute and a half, and whenever they
  change: there is no need to open the profession windows. Opening one
  also rescans it.
- `/gp sync` rescans and asks the guild for updates right away. Opening
  the window also asks the guild when it was not asked in the last
  minute.
- The window, its close button and its item previews work in combat.
  During a boss fight the game blocks addon messages: GuildProf keeps
  what it has to send and sends it once the game allows it.
- `/gp status` shows the guild, the number of records, the last scan, the
  message counters, the roster read and the last removal of departed
  members, and the addon versions seen in the guild. `/gp scan` rescans,
  `/gp debug` toggles debug output.

## Known limits

- A character who leaves the guild disappears from each member's list at
  that member's next guild roster update. Nothing is removed while the
  roster looks incomplete, or when most records would go at once.
- Two members who both missed a change while offline get it at the next
  login or `/gp sync` of either one.
- Wishlists are shared between members on version 1.3.0 or later; an
  older copy ignores them. The vendors seen in game are shared between
  members on version 1.4.0 or later.
- In combat, a dressing room opened by Ctrl-click closes with its close
  button, not with Escape.
- The auction house search takes items only: shift-clicking a recipe
  that creates no item (an enchantment, for example) does nothing there.
  The search starts at once, and the auction house's search box stays as
  it was: a click on a column title sorts the last search made from that
  box, not this one.

## How sharing works

Each character owns one record (levels and recipe IDs, about 2 bytes per
recipe) with a revision number; the newest revision wins. A login sends
the addon version and a single digest of everything the player knows;
when the digest matches, nothing else is sent. When it differs, one guild
member answers and the two compare per-bucket digests by whisper, then
exchange only the records that differ. Wishlists and the vendors seen
in game are two more, much smaller tables shared the same way. Details and measured message counts:
[docs/design.md](docs/design.md).

Everything stays within the guild: messages go on the guild channel, and
whispers count only from players heard there. Another guild using the
addon keeps its own, separate list.

## Development

Tests, in-game testing and the recipe data: [docs/development.md](docs/development.md).
Design and sync protocol: [docs/design.md](docs/design.md).

## License

Copyright (c) 2026 GuildProf contributors.

GuildProf is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License version 3 as published by the
Free Software Foundation. It comes without any warranty. See
[LICENSE](LICENSE).

The data on where recipe items are sold, dropped or taught
(`GuildProf/Data/Sources.lua`) combines several sources:

- Data from [ForeverDB.net](https://foreverdb.net), published under the
  GNU General Public License version 3 with this credit as an attribution
  term (section 7(b)). It is read from the addon
  [Profession Tooltip](https://www.curseforge.com/wow/addons/profession-tooltip);
  parts of it are Classic data of the
  [CMaNGOS classic-db](https://github.com/cmangos/classic-db) (GPL-3.0).
- The [vmangos](https://github.com/vmangos/core) world database (GNU
  General Public License), for the Classic world.
- [QuestieDB](https://github.com/Questie/QuestieDB) (GNU General Public
  License version 3), for what the first two lack.
- [All The Things](https://github.com/ATTWoWAddon/AllTheThings) (MIT
  License, Copyright (c) 2026 AllTheThings WoW Addon), for what the
  others lack. Its license notice is in the header of the data file.
- The vendors guild members saw in game.

Versions up to 1.2.3 were released under the MIT license.
