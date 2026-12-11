# swisscoverage-data

[![On GitHub's Eye View](https://img.shields.io/badge/on-GitHub's_Eye_View-39d0ff)](https://johnnythetank.github.io/githubs-eye-view/#layers=swiss-mobile-antennas)

A daily archive of the mobile phone base stations that the Swiss Federal Office
of Communications (OFCOM) publishes as open government data.

OFCOM replaces its file every day and keeps no history. This repository keeps
each version, so the evolution of the Swiss mobile networks can be studied:
which sites appeared, disappeared or changed, and when.

It also keeps the extracts of OFCOM's antenna database that the project
obtains on request: see [below](#ofcoms-antenna-database).

It is the data archive of [swisscoverage](https://github.com/mathieumaf/swisscoverage),
an open map, API and MCP server for mobile network antennas in Switzerland.
The project is independent: it is not affiliated with OFCOM or any operator.

## What is here

```
ofcom/mobile-stations/
  stations.ndjson   The current file: one site per line
  metadata.json     Its source, publication time, checksum and number of sites
  snapshots.ndjson  The list of every version archived, oldest first
ofcom/antenna-database/
  deliveries.ndjson The list of the files of OFCOM's antenna database
scripts/archive.sh  The script that produces the first two
scripts/index.sh    The script that produces the list
scripts/delivery.sh Prepares a file of the antenna database for the archive
scripts/check.sh    Checks a change to the scripts and the workflows
```

**One commit is one published version.** The history of `stations.ndjson` is
the history of the network:

```sh
git log --oneline -- ofcom/mobile-stations/stations.ndjson      # every version
git diff HEAD~1 -- ofcom/mobile-stations/stations.ndjson        # what changed last
git show <commit>:ofcom/mobile-stations/stations.ndjson         # the file on a given day
```

`stations.ndjson` holds exactly the features of OFCOM's GeoJSON file, with
nothing added or removed. Only the layout differs: one feature per line, keys
sorted, lines sorted. That way two days differ only where the data differs.

**The original files** are attached, gzipped, to one
[release](https://github.com/mathieumaf/swisscoverage-data/releases) per year,
named `raw-<year>`. `metadata.json` records the SHA-256 of the original, which
the script checks against OFCOM's catalogue before archiving.

**`snapshots.ndjson` lists every version**, one JSON object per line: when
OFCOM published it, the SHA-256 of the original, its number of sites, and the
release and file name under which the original is kept. It is what a program
reads to load the whole history without walking through git:

```json
{"published":"2026-11-24T22:01:55.936174Z","sha256":"c23c52e2…","sites":22761,"release":"raw-2026","file":"mobile-stations_2026-11-24.json.gz"}
```

The original of that line is at
`https://github.com/mathieumaf/swisscoverage-data/releases/download/raw-2026/mobile-stations_2026-11-24.json.gz`.
The first originals are named after their publication day alone. Since the
list exists, an original is named after its day and time, and the list always
gives the name to use.

The archive starts on 23 November 2026. Earlier versions were not kept by
anyone we know of.

## How it works

A scheduled workflow runs `scripts/archive.sh` three times a day. The script
asks OFCOM's catalogue which file is published, downloads it once, verifies
its checksum, and rewrites it. When the published file is the one already
archived, no snapshot is committed. OFCOM publishes once a day; the other
runs are there because scheduled runs can start hours late, and a file
replaced before it was archived is lost.

`scripts/index.sh` then rebuilds `snapshots.ndjson` from the history of
`metadata.json`, so the list cannot drift from what was archived.

To run them yourself you need `curl`, `jq`, `gzip` and `git`:

```sh
./scripts/archive.sh
./scripts/index.sh
```

Neither commits anything: only the workflow does.

## Changing the scripts

Changes go through a pull request. `./scripts/check.sh`, which needs Docker,
lints the scripts and the workflows and checks that the list of snapshots is
rebuilt as committed; CI runs it on every pull request.
[AGENTS.md](AGENTS.md) says how to try a change without archiving anything,
and what must never be done here: the history of `main` is never rewritten,
and a file attached to a release is never replaced.

## OFCOM's antenna database

OFCOM's antenna database holds, per cell, what the daily file lacks: the
frequency, the direction, the height and the date of commissioning. It is
not published. The project obtains extracts of it under the Freedom of
Information Act, by e-mail, one workbook per operator, each with the state
of its own day, and asks again every three to six months.
[data-sources.md](https://github.com/mathieumaf/swisscoverage/blob/main/docs/data-sources.md#ofcom-antenna-database-on-request)
describes its columns.

**Each delivery has its release**, named after the day it arrived, such as
`antenna-database-2026-12-04`. It holds each operator's workbook, named after
the operator and the day of its state, such as
`antenna-database_swisscom_2026-10-12.xlsx`, and OFCOM's description of the
columns, named after its own day. A file that arrives later, even for the
same request, goes into the release of the day it arrived; a file in a
release is never replaced. The e-mails are not kept.

**A workbook differs from the one OFCOM sent in two places, and only
there.** Excel records the names of the people who created and last saved a
workbook, and the folder it was last saved in, which names a user's home
folder. `scripts/delivery.sh` writes a copy with both names empty and the
folder removed, and checks that every other part, the cells among them, has
the size and checksum it had. Whoever holds a workbook as OFCOM sent it can
run the script on it and compare. The script stops on what it does not know,
and such a workbook is checked by hand before it is archived: a part such as
comments, which name their authors, or a part given twice; in the parts that
describe the workbook and in its sheets, an element Excel did not write in
OFCOM's workbooks, such as who reserved it, a manager, a title or a page's
footer, a named range's comment, or a section that is not an element, or
such a part in another encoding than UTF-8; a comment of the zip archive;
a name in another form than the one it empties; and a custom property other
than a sensitivity label's.

**`deliveries.ndjson` lists every file**, one JSON object per line, in the
order of the day it arrived, then of its name:

| Field       | Meaning                                                                     |
| ----------- | --------------------------------------------------------------------------- |
| `received`  | the day the file arrived                                                    |
| `release`   | the release it is attached to, `antenna-database-` and that day             |
| `file`      | its name there                                                              |
| `sha256`    | the checksum of the file in the release                                     |
| `content`   | `cells` for an operator's workbook, `guide` for the description of columns  |
| `reference` | OFCOM's reference for the delivery, the one its guide carries               |
| `original`  | the name and the checksum of the file as OFCOM sent it                      |
| `operator`  | `swisscom`, `sunrise` or `salt`; cells only                                 |
| `state`     | the day of the state of the data, as OFCOM's file name gives it; cells only |
| `rows`      | the number of rows, the header left out; cells only                         |
| `columns`   | the columns that hold a value in at least one row; cells only               |

```json
{"received":"2026-12-04","release":"antenna-database-2026-12-04","file":"antenna-database_swisscom_2026-10-12.xlsx","sha256":"861a540e…","content":"cells","reference":"BAKOM-D-03003501/274","operator":"swisscom","state":"2026-10-12","rows":116412,"columns":["A","B","C","…","AA"],"original":{"file":"Swisscom_Betriebsdaten_4G_5G_SUI_261012.xlsx","sha256":"a80648fa…"}}
```

The file of that line is at
`https://github.com/mathieumaf/swisscoverage-data/releases/download/antenna-database-2026-12-04/antenna-database_swisscom_2026-10-12.xlsx`.

No workflow touches these files. The maintainer prepares each workbook with
`scripts/delivery.sh`, creates the release and uploads the files, then adds
their lines through a pull request.

## Source and terms

- **Source:** Federal Office of Communications OFCOM, dataset
  [`ch.bakom.standorte-mobilfunkanlagen`](https://data.geo.admin.ch/browser/index.html#/collections/ch.bakom.standorte-mobilfunkanlagen).
- **Terms of the data:** open government data,
  [free use, the source must be given](https://opendata.swiss/en/terms-of-use/#terms_by).
  If you reuse it, credit "Federal Office of Communications OFCOM".
- **Source of the antenna database:** Federal Office of Communications
  OFCOM, antenna database, obtained under the Freedom of Information Act.
  Official documents released this way may be used freely, within copyright
  and data protection law. If you reuse them, credit "Federal Office of
  Communications OFCOM, antenna database, obtained under the Freedom of
  Information Act".
- **Meaning of the fields:** see
  [data-sources.md](https://github.com/mathieumaf/swisscoverage/blob/main/docs/data-sources.md)
  in the main repository.
- **Licence of the script and workflow:**
  [GNU Affero General Public License v3.0](LICENSE).

Found a problem with the archive? Open an issue in the
[main repository](https://github.com/mathieumaf/swisscoverage/issues).
