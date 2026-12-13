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
kept in the game's `WTF` folder and survives updates. When a guild
member runs a newer version, GuildProf says so in chat and at the top of
its window; `/gp update` shows the download link, ready to copy.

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
- **Sync now** (in the window) or `/gp sync` rescans and asks the guild
  for updates right away.
- `/gp status` shows the guild, the number of records, the last scan, the
  message counters, the roster read and the last removal of departed
  members, and the addon versions seen in the guild. `/gp update` shows
  the download link. `/gp scan` rescans, `/gp debug` toggles debug
  output.

## Known limits

- A character who leaves the guild disappears from each member's list at
  that member's next guild roster update. Nothing is removed while the
  roster looks incomplete, or when most records would go at once.
- Two members who both missed a change while offline get it at the next
  login or **Sync now** of either one.
- The auction house search takes items only: shift-clicking a recipe
  that creates no item (an enchantment, for example) does nothing there.

## How sharing works

Each character owns one record (levels and recipe IDs, about 2 bytes per
recipe) with a revision number; the newest revision wins. A login sends
the addon version and a single digest of everything the player knows;
when the digest matches, nothing else is sent. When it differs, one guild
member answers and the two compare per-bucket digests by whisper, then
exchange only the records that differ. Details and measured message counts: [docs/design.md](docs/design.md).

Everything stays within the guild: messages go on the guild channel, and
whispers count only from players heard there. Another guild using the
addon keeps its own, separate list.

## Development

A release is the committed addon at the TOC's `## Version`: bump it,
commit, push, then `python3 -I tools/release.py --publish` builds
`dist/GuildProf.zip` (the addon folder only), tags `v<version>` and
creates the GitHub release. Without `--publish` it only builds the zip.
With the TOC's `## X-Curse-Project-ID` set and a CurseForge author API
token in `~/.curseforge-token`, `--publish` then uploads the same zip to
CurseForge for the game version whose API version is the TOC's
`## Interface` (16001 is 1.60.1), with the commit subjects since the
previous tag as changelog.
`--curseforge-check` tests the token and the game version without
uploading; `--curseforge-only` uploads an already tagged version.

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
  player of another guild, version announcements (`SEED=<n>` varies the
  timings). `lua-5.1 tests/order.lua` checks the work-order planner on
  fixed cases and 3000 random bags. `lua-5.1 tests/ui_smoke.lua` runs the
  whole addon against a fake client: window, recipe order, guild frame
  tab, a spellbook that loads late, removal of departed members, the
  update notice, a work order with fake bags and mailbox, reagent links.
- Recipe data: `GuildProf/Data/Recipes.lua` is generated from the client's
  DB2 tables (SkillLine, SkillLineAbility, SpellEffect, SpellReagents,
  TradeSkillCategory) as CSV from wago.tools: recipes, their categories,
  and the skill at which each turns grey (the list's sort order):
  `python3 -I tools/gen_recipes.py <csv_dir> <build> > GuildProf/Data/Recipes.lua`.
  Regenerate after a client patch.

## License

MIT, see [LICENSE](LICENSE).
