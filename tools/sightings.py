#!/usr/bin/env python3
"""List the vendors seen in game that a GuildProf SavedVariables file holds.

Usage: python3 -I tools/sightings.py <GuildProf.lua | earlier.tsv> ... > sightings.tsv

<GuildProf.lua> is the addon's file under WTF/Account/<account>/SavedVariables.
It is parsed as text, never run. A file named *.tsv is an earlier output of
this tool: its lines are kept, and a later file on the command line wins
where both hold the same sale, so one list can grow over the harvests. Two tables are read: the account's own
sightings (GuildProfDB.seen) and what each guild's members shared
(GuildProfDB.guilds[...].known). The output names no character and no
guild: one line per recipe item and vendor,

    item <tab> npc <tab> map <tab> limited <tab> name

with the UI map ID (0: not known), 1 for limited stock, sorted by item and
vendor. tools/gen_sources.py takes this file as its last input.
"""
import re
import sys

TOKEN = re.compile(r'''
    \s+ | --[^\n]* |
    (?P<open>\{) | (?P<close>\}) | (?P<punct>[=,\[\]]) |
    (?P<string>"(?:[^"\\]|\\.)*") |
    (?P<number>-?(?:0x[0-9a-fA-F]+|\d+\.?\d*(?:[eE][-+]?\d+)?)) |
    (?P<word>[A-Za-z_][A-Za-z0-9_]*)
''', re.X | re.S)
ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", '"': '"', "'": "'", "\n": "\n"}


def tokens(text):
    at = 0
    while at < len(text):
        m = TOKEN.match(text, at)
        if not m:
            raise ValueError("unexpected text at offset %d: %r" % (at, text[at:at + 20]))
        at = m.end()
        if m.lastgroup:
            yield m.lastgroup, m.group(m.lastgroup)
    yield "end", ""


def unquote(literal):
    def one(m):
        c = m.group(1)
        return chr(int(c)) if c.isdigit() else ESCAPES.get(c, c)
    return re.sub(r"\\(\d{1,3}|.)", one, literal[1:-1], flags=re.S)


class Parser:
    """The table literals the client writes: keys in brackets or names,
    values that are tables, strings, numbers, true, false or nil."""

    def __init__(self, text):
        self.stream = tokens(text)
        self.kind, self.text = next(self.stream)

    def take(self, kind=None, text=None):
        if (kind and self.kind != kind) or (text and self.text != text):
            raise ValueError("expected %s, found %r" % (text or kind, self.text))
        got = self.text
        self.kind, self.text = next(self.stream)
        return got

    def value(self):
        if self.kind == "open":
            return self.table()
        if self.kind == "string":
            return unquote(self.take())
        if self.kind == "number":
            number = float(self.take())
            return int(number) if number == int(number) else number
        word = self.take("word")
        if word not in ("true", "false", "nil"):
            raise ValueError("unexpected word %r" % word)
        return {"true": True, "false": False, "nil": None}[word]

    def table(self):
        self.take("open")
        out, index = {}, 1
        while self.kind != "close":
            if self.kind == "punct" and self.text == "[":
                self.take()
                key = self.value()
                self.take("punct", "]")
                self.take("punct", "=")
                out[key] = self.value()
            else:
                out[index] = self.value()
                index += 1
            if self.kind == "punct" and self.text == ",":
                self.take()
        self.take("close")
        return out

    def globals(self):
        out = {}
        while self.kind != "end":
            name = self.take("word")
            self.take("punct", "=")
            out[name] = self.value()
        return out


def sightings(db):
    """{(item, npc): (map, limited, name)} of one GuildProfDB table; the
    account's own sightings win over what the guild shared."""
    found = {}
    tables = [g.get("known") for g in (db.get("guilds") or {}).values() if isinstance(g, dict)]
    tables.append(db.get("seen"))
    for table in tables:
        for item, vendors in (table or {}).items() if isinstance(table, dict) else ():
            for npc, s in (vendors or {}).items() if isinstance(vendors, dict) else ():
                if isinstance(item, int) and isinstance(npc, int) and isinstance(s, dict):
                    name = s.get("name") if isinstance(s.get("name"), str) else ""
                    area = s.get("map") if isinstance(s.get("map"), int) else 0
                    found[item, npc] = (area, 1 if s.get("limited") else 0, re.sub(r"[\t\r\n]", " ", name))
    return found


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    found = {}
    for path in sys.argv[1:]:
        if path.endswith(".tsv"):
            with open(path, encoding="utf-8") as f:
                for line in f:
                    if line.strip() and not line.startswith("#"):
                        item, npc, area, limited, name = line.rstrip("\n").split("\t")
                        found[int(item), int(npc)] = (int(area), int(limited), name)
            continue
        with open(path, encoding="utf-8") as f:
            db = Parser(f.read()).globals().get("GuildProfDB")
        if not isinstance(db, dict):
            raise SystemExit(path + ": no GuildProfDB table")
        found.update(sightings(db))
    sys.stdout.write("# item\tnpc\tmap\tlimited\tname\n")
    for (item, npc), (area, limited, name) in sorted(found.items()):
        sys.stdout.write("%d\t%d\t%d\t%d\t%s\n" % (item, npc, area, limited, name))
    print("%d sales by %d vendors of %d recipe items" % (
        len(found), len({npc for _, npc in found}), len({item for item, _ in found})), file=sys.stderr)


if __name__ == "__main__":
    main()
