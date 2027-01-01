# GuildProf design

A guild-private "who can craft what". Every member runs the addon; it reads
the player's own professions and recipes, shares them with the guild over
addon messages, and shows the whole guild's crafting in one window, offline
members included. Target client: WoW Forever (interface 16001) only.

## Window (`/gp`, or the GuildProf tab of the guild frame)

Three columns:

1. **Professions**: the crafting professions (Alchemy, Blacksmithing,
   Enchanting, Engineering, Leatherworking, Tailoring, Cooking, First Aid,
   Mining), then, after a small gap, the gathering ones (Herbalism,
   Skinning, Fishing; Forever gives each a few crafts too). Each shows its
   number of members; the tooltip adds the number of known recipes. Above
   them, the **Wishlist** entry with the number of wished recipes: it
   lists every member's wishes by profession, each row naming who wants
   the recipe.
2. **Members, then recipes** of the selected profession:
   - A foldable member section: every guild member with the profession,
     best skill first, with skill and recipe count. Click a member to show
     only their recipes (click again, or the recipes header, to clear);
     right-click to whisper.
   - The recipes at least one member knows, grouped by category in the
     profession window's order (Camping, Reagents, Bags...; recipes
     without a category last, under Other), with a search box (recipe or
     item name) and the number of crafters per row. Click a category to
     fold it; a search shows every match, folded or not. Hover: the
     item's tooltip (the spell's for enchants). Shift-click: link in chat,
     or search the open auction house. GuildProf sends that search itself
     and writes nothing in the client's search box: text from an addon
     there can end with the client refusing items used from a bag (GP29).
   - At the bottom, folded at first, **Not known in the guild**: the
     recipes taught by an item that no member has learned. Each row
     carries a star that puts the recipe on the player's wishlist.
3. **Detail** of the clicked recipe: icon, name, required skill, reagents
   (hover for their tooltips), and who can craft it, online first (green
   online, grey offline, white when the roster names them differently) with
   each crafter's skill level. Click a crafter to whisper them. The list
   shortens to the room left under the reagents. A recipe nobody knows
   shows instead the item that teaches it (**Taught by**, with its
   tooltip), **Where to find it** (vendors with zone, faction, limited
   stock, the reputation or event they ask for; who teaches the recipe;
   creatures, world-drop level range, pickpocketing, quests, chests,
   fishing; a vendor read in game comes first, marked "seen in game",
   then those guildmates read, marked "seen by a guildmate")
   and **Wanted by**, the members who wish it.

**Guild frame tab.** Forever's guild frame is Retail's `CommunitiesFrame`
(814 x 426, side tabs Chat, Roster, Guild Benefits, Guild Info, Preferred
Play). A `RightSideTabTemplate` tab goes under the last visible one,
placed from a `hooksecurefunc` on `UpdateCommunitiesTabs` and shown only
while the Guild Info tab is (a guild is selected). Clicking it lays the
window over the guild frame at the same size (beside it when the guild
frame is collapsed); any Blizzard tab (`SetDisplayMode`) or closing the
guild frame hides it. Blizzard's functions are only hooked, never
replaced. `/gp` floats the window again at 820 x 500.

## Work order (mail)

One mail per order: one craft of one recipe, sent to a crafter with the
reagents the player provides. The crafter supplies the rest, so a player
can send only the rare reagents and leave the common ones to the crafter.

- **Detail pane.** Each reagent row has a box: checked, the player sends
  it; unchecked, the crafter uses their own. A box starts checked when the
  bags hold enough (soulbound stacks do not count); the row shows the
  count in the bags, red when short. A click on the box keeps the choice
  for that recipe during the session. Each crafter row other than the
  player's own ends with a mail icon that prepares the order.
- **Always enabled.** Without an open mailbox, the icon shows a red error
  (`UIErrorsFrame`) and changes nothing. With one, it switches to the Send
  Mail tab and fills the recipient, the subject (`Work order: <recipe>`)
  and a body listing what is included and what the crafter supplies. The
  player checks the mail and clicks Send.
- **Attachments** (`Core/Order.lua`, pure Lua): the mail attaches whole
  bag slots only, so a split stack from the cursor would go whole. The
  planner sends a stack of the exact size if there is one, else whole
  stacks, and cuts the remainder (at most one split per reagent) into a
  free slot of a plain bag. When that exceeds the mail's 12 attachments,
  a second pass prefers one split per reagent. It refuses, naming the
  cause, when a reagent is short, free slots are lacking, or more than 12
  stacks are needed. Stacks already attached (locked) do not count.
- **Attaching** (`Game/Mail.lua`): whole stacks go on the click. A split
  goes to its free slot on the click and is attached once it sits there
  unlocked, checked every 0.1 s for up to 5 s. The order stops with an
  error if the mailbox closes first. It refuses to start while the mail
  already holds items, or while an item is on the cursor.

## Wishlist

A wish marks a recipe that no guild member knows, so that the item
teaching it goes to a member who wants it when it drops or is on sale.

- Only a recipe without a crafter in the guild can be wished, up to 100
  per character. The list is the character's own record in the wishlist
  table (see Sync) and reaches every member.
- A wish ends once any member knows the recipe: on a record change the
  player's own list drops such recipes (one line in the player's own chat
  frame each), and other members' wishes for it are no longer shown.
- The tooltip of an item that teaches a wished recipe gains a line naming
  the members who wish it (`TooltipDataProcessor` post-call on item
  tooltips, `GameTooltip` and `ItemRefTooltip` only; an item ID that is a
  secret value is skipped).
- A group loot roll on such an item (`START_LOOT_ROLL`) and a merchant
  selling a recipe of the player's own list each print one line in the
  player's own chat frame. Nothing is ever written to a chat channel.

## Data

- **Records** (replicated): one per character, owned by that character:
  `owner -> { rev, data }`, `data` = `Codec.EncodeProfs`: per skill line,
  level, max, and the learned recipe spell IDs as a delta varint string
  (about 2-3 bytes per recipe).
- **Recipe table** (static): `Data/Recipes.lua`, generated by
  `tools/gen_recipes.py` from the DB2 tables SkillLineAbility,
  SpellReagents, SpellEffect, TradeSkillCategory of the installed build.
  Gives every recipe's profession, required skill, created item and
  reagents, so the window can show tooltips and reagents for recipes the
  viewer does not know, and `ns.RecipeCategories`: each category's name,
  sort order and recipes (`SkillLineAbility.TradeSkillCategoryID`,
  `TradeSkillCategory.OrderIndex` under the profession's own category).
  Category names are the data's English ones. A
  recipe the table lacks (newer build) still shows, with its sender's
  profession and no reagents. Regenerate after a client patch.
  `ns.RecipeItems` maps a recipe to the item that teaches it (ItemEffect,
  ItemXItemEffect, ItemSparse), `ns.RecipeItemAlts` its other items.
- **Recipe sources** (static): `Data/Sources.lua`, generated by
  `tools/gen_sources.py`. The client holds no vendor list or loot table,
  so several sources are merged:
  - the vmangos world database at patch 1.12, the Classic world: per
    recipe item, its vendors (place, side, limited stock, the reputation,
    event or class they ask for), the creatures that drop it (the five
    likeliest; above 50 creatures it is a world drop, given as a level
    range), quests, and who teaches the recipe without the item (named up
    to three trainers, else their number). Chests, containers,
    pickpocketing and fishing are secondary: next to a vendor or a
    creature they are listed from a 1 % chance up, alone the three
    likeliest. It can differ on the realm and knows no item added since;
  - the recipe sources of ForeverDB.net for this client, read from the
    addon Profession Tooltip: vendors with their map, side and price in
    Merchant's Favor, a faction without its standing, creatures, objects,
    quests, profession trainers. Each vendor says whether it was seen on
    this client;
  - QuestieDB's data for this client, read from the addon's TOC: per
    item its vendors, the creatures and objects that drop it, the
    containers that hold it and the quests that reward it, without stock,
    price, reputation or chance.

  An entry of the Classic world keeps its rows. ForeverDB adds the vendors
  it lacks; the vendors seen on this client come first and take their
  limited stock and side from it, the others are marked "Classic data"
  when ForeverDB lists vendors for the item. Creatures the Classic world
  does not have come first, creatures it has without the drop after its
  own; quests are added; the 1 % floor applies to what ForeverDB adds next
  to another source. An entry records its origin, and the window notes
  under the sources what a player should doubt: the Classic caveat for
  an entry that holds Classic data, and "Not confirmed on this realm
  yet" for what ForeverDB marks uncertain. It names no source: the
  credits are in the README and in the header of the generated file.
  What another item teaching the same recipe offers
  (`ns.RecipeItemAlts`) is listed under the recipe's item.

  QuestieDB comes after the two and removes nothing. It gives an entry to the
  items the first two leave without one (such an entry shows no caveat), and adds to the others the vendors they lack, the
  creatures of an item they list none for, and quests. "Dropped by
  various creatures" gives way to the creatures' names when QuestieDB
  lists 50 or fewer; a world drop with a level range gains them only
  when a boss is among them. Without a chance to sort by, bosses come
  first, then elites, then names. A creature's place is the UI map of
  its zone, else the name of its area; a boss QuestieDB places nowhere
  takes its dungeon from the client's DungeonEncounter table, when its
  name belongs to one dungeon only. Chests and containers are added
  only to an item no vendor and no creature gives.

  Every creature of a specific drop is in the data (up to 50; more is a
  world drop). The window names three and counts the rest; a click on
  the sources lists them all, one per line, and every vendor, and a
  second click shortens the lists.

  All The Things (its database for this client, `db/Camelot`, parsed as
  text) follows the same way, after a comparison printed on stderr: it
  adds the vendors an entry lacks (with the standing they ask for; its
  limited-stock mark is not used, the sales seen in game contradict it
  as often as they confirm it), names the creatures of an item no
  source names any for (a world drop with a level range stays as it
  is), names the object that holds an item nothing else gives, and
  gives an entry to an item the others leave without one. What it marks
  unobtainable or removed is not read, nor its lists of what exists
  (crafted items, professions). Its MIT notice is written in the header
  of the generated file.

  A vendor QuestieDB places on the public test realm (its name or
  title says PTR), or one the Classic world marks `[UNUSED]`, sells
  nothing in game: its rows are left out of every source. A creature
  another source names without a place takes the one QuestieDB or the
  dungeon list gives.

  The vendors players saw in game (`tools/sightings.py`, below) come
  last: a vendor the sources lack is added with its UI map, a row marked
  as not seen on this client loses the mark, and limited stock is set as
  the merchant window showed it (the change is printed). Where a name
  differs the sources stay and the difference is printed for a reader
  to judge.

  1,717 of the 1,805 recipe items have an entry (747 from the Classic
  world, 690 from ForeverDB alone, 280 from QuestieDB or All The Things
  alone).
- **Vendors seen**: each merchant window is read, and a recipe item on
  sale is kept with its vendor, map and limited-stock flag in
  `GuildProfDB.seen` (per account). The character shares that list with
  the guild as its record in a third synced table (see Sync), and what
  the members shared is folded into `GuildProfDB.guilds[guildKey].known`
  (`known[item][npc] = { name, map, limited }`), which the window reads.
  The folded set stays when a member leaves the guild: a vendor's sale
  is a fact about the game, not about the member.
  `tools/sightings.py` lists both tables of a SavedVariables file as
  `item, npc, map, limited, name` lines without any character or guild
  name; the file is parsed as text. That list is the last input of
  `tools/gen_sources.py`, so what the guild saw reaches the shipped data
  at the next release.
- SavedVariables: `GuildProfDB` (account-wide, partitioned per guild so alts
  in different guilds never mix data), `GuildProfCharDB.me` (the server's
  form of this character's name).

Recipes come from two sources, merged:

- **At login, again 10, 30 and 90 s later, and on every spellbook, skill
  or recipe change** (`SPELLS_CHANGED`, `SKILL_LINES_CHANGED`,
  `NEW_RECIPE_LEARNED`): each recipe of the player's professions in the
  generated table is checked with `C_SpellBook.IsSpellKnown`, then
  `IsSpellKnownOrInSpellBook`. The spellbook can still be loading at the
  first scan of a session. A method is rejected for a profession when it
  errors, finds nothing, or calls known 90 % or more of a profession of
  over 20 recipes (it answers true for any spell). The data's minimum skill
  is no test: it is 1 for all but 16 recipes (13 Blacksmithing, 3
  Alchemy), and two of those sit above the skill at which the recipe turns
  grey (Coarse Sharpening Stone: minimum 75, grey at 55), so a known
  recipe can exceed it. The diag line compares the count with
  the last window scan (GP10).
- **From the profession window**, while it shows a
  profession (`C_TradeSkillUI`, Retail API on Forever: the frame opens on a
book page, and `TRADE_SKILL_*` fire once a profession tab is clicked);
levels come from `GetProfessions` at any time. A scan never replaces a
list with an empty one. Without a guild the addon keeps the player's own
data under the key `""` and sends nothing. Guild key = guild name only
(`GetGuildInfo`'s realm return arrives late on Forever).

Diagnostics: every scan writes one line to `GuildProfDB.diag` (`basic`,
`window`, `event`, `error`), shown by `/gp status` and readable on disk
after a `/reload`:
`WTF/Account/<account>/SavedVariables/GuildProf.lua` in the client folder.

## Sync

Goal: the common case costs almost nothing, and catching up costs only
what differs.

Every record carries `rev` (server time when it changed, always
increasing). Higher rev wins, so merging is order-independent.

- **Own change**: the owner broadcasts its record on GUILD (`R`),
  coalesced over 2 s. Everyone online stores it. On GUILD a record is
  accepted only from its owner.
- **Versions**: every `H` follows a `V<x.y.z>` (the TOC's `## Version`).
  When an older copy's `V` arrives, one player on the newest version
  answers with its own `V` after 1-5 s (suppressed when another answer is
  heard first), so every copy knows the newest version in the guild at
  login. An `H` without a `V` just before it comes from a copy older
  than these announcements. Versions are kept per guild in the
  SavedVariables: member tooltips and `/gp status` name the members on an
  older copy. The addon tells nobody to update
  and shows no download link: the CurseForge app keeps installs current.
  Copies up to 1.3.0 say in chat and at the top of their window that a
  newer version is out. Copies without `V` drop it like any unknown
  message type, so new message types stay compatible with older copies.
- **Guild only**: the server delivers the GUILD channel to guild members
  only, and whispers are accepted only from players heard on it this
  session. Every sync starts there (the newcomer's `H`, the peer's `A`),
  so a player outside the guild who whispers `B`, `N` or `R` gets no
  records out and puts none in.
- **Login**: after 3-6 s the player broadcasts `V` with its addon version,
  then `H` with one digest of its whole table (hash over `owner=rev`).
  Peers with the same digest stay silent. The wishlists follow with their
  own digest (`h`), then the vendors seen with theirs (`s`): **an in-sync
  login costs four messages**.
- A peer whose digest differs waits a random 0.2-1.5 s, then answers `A`
  on GUILD unless another peer already did (suppression: normally one
  answer). Only a peer whose own table is current answers: after its own
  sync, or after 20 s in which nobody answered its `H`. Two players who
  logged in together with stale tables retry once after that window.
- The newcomer whispers that peer `B`: 16 bucket digests (owners hashed into
  16 buckets). The peer whispers back `M` with the `owner=rev` entries of
  the buckets that differ only. The newcomer sends the records it has newer
  (`R`) and asks for the ones it lacks (`N`); the peer whispers them (`R`).
  When the peer had the newcomer's **own** record stale, the newcomer
  broadcasts it on GUILD instead, since the others likely have it stale too.
- On demand: `/gp sync` rescans the player's professions and sends `H`;
  opening the window sends `H` when none was sent in the last 60 s.
- **Addon message lockdown** (result 11, during a boss fight among
  others): the message stays first in its queue and is tried again at
  the channel's pace until the game takes it. The 20 s wait for an
  answer to an `H` starts when the `H` leaves. `/gp sync` says that it
  waits. What is still queued at a logout or `/reload` is lost; the next
  login's sync covers it.
- Every protocol step is traced with its time in `GuildProfDB.diag.sync`
  (last 80 lines).
  Whispers outside instances are not throttled by the client.
- Transport (`Comm`): bodies split into 240-byte parts at UTF-8 boundaries,
  `id.index.count:` header, reassembled per sender; GUILD paced at 8 burst +
  1/s, whispers at 10/s; throttled sends retried.
- Own name: the server echoes GUILD messages to their sender; the first echo
  gives the exact form others see (Forever gives `First Surname`),
  and the record is renamed and republished under it. The rename happens
  in the table bound when the echo arrives; each time a guild is bound, a
  record still under the guessed name moves under the server's form.
- **Departed members**: on each roster update (`GUILD_ROSTER_UPDATE`) the
  records of characters the roster no longer lists are removed. A roster is
  trusted only when it lists every member (a name for each of
  `GetNumGuildMembers()`) and names the player under the records'
  spelling; names match as given, with hyphens as spaces, or without a
  `-Realm` suffix. A record under another spelling of a member the
  roster lists exactly (`First-Surname` for `First Surname`) is an alias
  and goes like a departure: no sender ever speaks under that name, so
  nothing would replace it. The listed name counts as the member's record
  key when a record is held under it, or when the roster lists the player
  under the player's own key (the roster then spells names as records
  do), so an alias is refused even by a player who does not hold the
  member's record yet. A roster that spells names another way than
  senders do finds no alias.
  No departure is removed when more than half of the members' records
  would go (a misread roster, not a departure); aliases stay out of that
  count and go either way. A character heard on the guild channel this
  session is kept, whatever its name resembles (it may have joined after
  the roster was read). During a sync a former member's record or an
  alias is neither asked for (`N`) nor accepted by whisper (`R`), so a
  player who missed the departure cannot bring it back; the trace names
  the reason (`left the guild` or `another spelling of a member`). A
  character who rejoins republishes its record at its next login, like
  any record a peer lacks.
  `GuildProfDB.diag.roster` shows the roster read (count, trusted, first
  name) and `/gp status` the last removal (`removed <names>`,
  `other spellings removed: <names>`).

**Wishlists** are a second table synced by the same protocol, with the
same letters in lower case (`h`, `a`, `b`, `m`, `n`, `r`): one record per
character, its data the list of wished recipe IDs
(`GuildProfDB.guilds[guildKey].wishes`). An emptied list is kept as an
empty record, so it clears the older one everywhere. A character that
never wished anything holds no record. A copy from before the wishlists
drops these messages whole; the profession records and their digest are
unchanged, so both versions stay in sync on them.

**Vendors seen** are a third table, with the letters `s`, `t`, `u`,
`w`, `x`, `y` in the roles of `H`, `A`, `B`, `M`, `N`, `R`: one record
per character, its data the vendors that character's account read
(`GuildProfDB.guilds[guildKey].seen`), joined by `;`, each
`<npc>,<map>,<items>,<limited items>,<name>` with the numbers in base 36
and the item lists packed like recipe IDs. A record is refused whole
when a part does not parse, and it holds at most 300 vendors, 200 items
per vendor, 60 bytes per name and 8,192 bytes in all; a name loses its
`|`, `;` and control characters. Only items that teach a recipe of the
generated data are folded into `known`. The record is published two
seconds after the guild is known and after each merchant window that
showed a recipe item; an unchanged list keeps its revision and sends
nothing. A copy from before
this table drops these messages whole, like the wishlists' for a copy
from before those.

A message a player hears from its own name is its echo; the name it
arrives under teaches the addon the server's spelling of the name. A
sender counts as the player only when the player's name is followed by
nothing, a space or a `-` in it (`Name`, `Name Surname`, `Name-Realm`),
since two players whose names start alike can send the same text in
the same second. So can two players with the same first name: a
spelling learned from an echo, in this session or a saved one, is
replaced only when two echoes in a row carry another one, and the first
of the two is handled as another member's message.

Measured headless (`tests/run.lua`, 20 players, about 500 bytes per record):

| Case | GUILD | WHISPER | Bytes |
| --- | --- | --- | --- |
| Login, already in sync | 4 | 0 | 52 |
| 3 logins after 6 records changed | 25 | 47 | 9.2 KB |
| New member, empty table | 5 | 51 | 9.9 KB |
| A record of 12 vendors and 168 sales, 837 bytes | 4 | 0 | 0.9 KB |

Known limits, accepted for now:

- A member on a version without departed-member removal keeps those
  records: its digest differs, so each of its logins starts a sync that
  transfers nothing, until it updates.
- Two online members who both missed a change only meet at the next login
  of either one (there is no periodic resync).
- Any member can forward any record during a sync (guild-private trust).
- Forever trial and Veteran accounts cannot send addon messages at all.

## In-game checks

First `/console scriptErrors 1`, then a full game restart for a first install; `/reload` after an update, new files included.

| ID | Do | Expect | Status |
| --- | --- | --- | --- |
| GP1 | `/gp debug`, then `/gp status` after 20 s | me, guild key, records >= 1, sent >= 1 | confirmed |
| GP2 | Open the player's own profession window on a profession tab | debug line `scanned <skillLine> <n> recipes` | confirmed; the frame opens on a book page, the scan starts once a profession **tab** is clicked |
| GP3 | `/run local a,b=GetProfessions() print("GP3",a and select(7,GetProfessionInfo(a)),b and select(7,GetProfessionInfo(b)))` | base skill lines such as 171, 164 | confirmed |
| GP4 | `/run local n,_,_,_,_,_,_,_,o=GetGuildRosterInfo(1) print("GP4",n,o,GetNumGuildMembers())` | a name, true/false, the member count; the name format matters (also in `diag.roster` after a `/reload`) | confirmed: `First Surname`, the same form as the addon sender; 20 of 20 members listed, the player found. The online flag is not checked yet |
| GP5 | `/run print("GP5",C_TradeSkillUI.GetTradeSkillDisplayName(164),C_TradeSkillUI.GetTradeSkillDisplayName(333))` | localized names, also for professions the player lacks | not run: without a name, the window uses built-in English names |
| GP6 | With the profession window open: `/run local T=C_TradeSkillUI print("GP6",T.GetAllRecipeIDs and #T.GetAllRecipeIDs(),#T.GetFilteredRecipeIDs(),T.GetBaseProfessionInfo().professionID,T.GetChildProfessionInfo().professionID)` | two counts, base id (171...) and child id (2937...) | confirmed: child `professionID` is 0, `GetAllRecipeIDs` returns the whole profession |
| GP7 | `/run print("GP7",GuildProfCharDB.me,UnitFullName("player"))` | the server's form of the name next to the client's | confirmed: `First Surname`, space-joined |
| GP8 | `/gp` | the window; hover a recipe for its tooltip, click it for reagents and crafters | confirmed |
| GP9 | Two guild members with the addon | each sees the other's recipes | confirmed; sync felt slow, delays shortened since |
| GP10 | `/reload`, then read `GuildProfDB.diag.basic` | per profession: `IsSpellKnown n, window n, both n` with matching counts | confirmed: 51/51/51, 24/24/24, 17/17/17, 1/1/1 |
| GP11 | Open the guild frame | a GuildProf tab under the guild tabs; clicking it shows the window over the guild frame; Roster takes it back | confirmed |
| GP12 | Two members on different versions; the newer one does `/reload` | the newer one's SavedVariables list the older one's version under `versions`; an older one up to 1.3.0 says `version x.y.z is out` in chat | confirmed with 1.1.1 and 1.1.0 |
| GP13 | No mailbox open: click a crafter's mail icon | a red error, nothing changes | confirmed |
| GP14 | Mailbox open on the inbox, a recipe whose reagents the bags hold, one of them only in a stack larger than needed: click a crafter's mail icon | Send Mail tab shown; recipient, subject and body filled; every reagent attached with its exact count, the split one a moment after the others; the source stack keeps the rest | confirmed |
| GP15 | Uncheck a reagent, then check one the bags lack, and order again | the unchecked one is listed under "Please use your own"; the lacking one is named in a red error and nothing is attached | confirmed |
| GP16 | Unfold "Not known in the guild" of a profession, click a recipe | the item that teaches it and where to find it | confirmed |
| GP17 | Click the star of a recipe nobody knows, open the Wishlist entry | the recipe under its profession, wanted by "You"; no star on a recipe a member knows | the star and the entry confirmed; the absence of a star not run |
| GP18 | Hover the item that teaches a wished recipe, in the window or at a merchant | the item's tooltip ends with a starred line "GuildProf wishlist: you", set apart by an empty line | the line confirmed at a merchant; the star not run |
| GP19 | A group loot roll on an item that teaches a wished recipe | one line in the player's own chat naming the members who wish it | not run: whether Forever dungeons open group rolls is not known |
| GP20 | Two members on a version with wishlists; one stars a recipe | the other sees it in the Wishlist entry and in the recipe's "Wanted by" | not run |
| GP21 | Select a recipe nobody knows whose item is sold for Merchant's Favor | a vendor line with its zone named by the client and the price, and no line naming a source | confirmed, with a vendor seen in game first and the other side's vendor greyed |
| GP22 | Select the unknown Enchanting recipe Arcane Forge | "Dropped by Nanaya (The Shaper's Terrace)", no line about the data under it | not run |
| GP23 | Select an unknown recipe whose sources end with "+N more creatures", click the sources, click again | every creature on its own line with its zone and "Click to shorten the list"; the short list comes back | not run |
| GP24 | Two members on a version that shares vendors; one opens a merchant that sells a recipe nobody knows, the other selects that recipe | the vendor under "Where to find it", marked "seen by a guildmate"; `/gp status` counts the sales known in the guild | not run |
| GP25 | Select the unknown Herbalism recipe Greenhouse | "Dropped by Shadetooth (Excavation Site: Wetlands)" and no vendor line | not run |
| GP26 | In combat, open the window with `/gp` and click its X; do the same from the guild frame's GuildProf tab | both close; no "Interface action failed because of an AddOn" | not run |
| GP27 | In combat, Ctrl-click the icon of a recipe that makes a piece of gear; close the dressing room with its X; do it again, then leave combat, use the bank and the dressing room as usual | the dressing room shows the character with the piece both times and closes; no blocked-action message during or after the fight | not run |
| GP28 | In a boss fight, `/gp sync` and star a recipe; after the fight, check with a guildmate | the command says it waits; the guildmate sees the star without another sync | not run |
| GP29 | With the auction house open, shift-click a reagent; click a result to see its auctions, shift-click another reagent, click Back. Close the auction house, open and close it again, open and close the bank, then use the Hearthstone from a bag | both searches show their item, the second after Back; the Hearthstone casts and no message names GuildProf | not run |
