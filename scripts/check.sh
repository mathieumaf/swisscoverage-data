#!/usr/bin/env bash
#
# Checks a change to this repository. CI runs the same script.
#
#   the scripts     linted with ShellCheck
#   the workflows   linted with actionlint, shell included
#   the list        scripts/index.sh must rebuild snapshots.ndjson as committed
#   the deliveries  deliveries.ndjson must hold lines of the form README.md gives
#   delivery.sh     on a workbook made here, it must take the names out
#
# Needs docker, git, jq, zip, unzip and iconv. The two linters run from
# images pinned to a digest, so that a change is checked by the same version
# everywhere, and without network: they only read the repository. To update
# one, replace its digest and the version beside it.

set -euo pipefail

shellcheck_image="koalaman/shellcheck@sha256:61862eba1fcf09a484ebcc6feea46f1782532571a34ed51fedf90dd25f925a8d" # v0.11.0
actionlint_image="rhysd/actionlint@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667"    # 1.7.12

cd "$(dirname "$0")/.."

echo "shellcheck"
docker run --rm --network none -v "$PWD:/repo:ro" -w /repo "$shellcheck_image" scripts/*.sh

echo "actionlint"
docker run --rm --network none -v "$PWD:/repo:ro" -w /repo "$actionlint_image" -color=false

# Against the last commit, not the working tree: a list that was deleted,
# replaced by something that is not a file, or rebuilt and left uncommitted,
# must not pass. This rebuilds the list in the working tree, over any local
# change to it.
echo "the list of snapshots"
list="ofcom/mobile-stations/snapshots.ndjson"
if [ "$(git cat-file -t "HEAD:$list" 2>/dev/null)" != "blob" ]; then
  echo "error: $list is not a file of the last commit" >&2
  exit 1
fi
./scripts/index.sh >/dev/null
# The first shows a difference in the file; the second also catches anything
# untracked at that path.
if ! git diff --exit-code HEAD -- "$list" || [ -n "$(git status --porcelain -- "$list")" ]; then
  echo "error: scripts/index.sh does not rebuild the list as committed (see the difference above)." >&2
  echo "The rebuilt list is in the working tree: 'git restore --staged --worktree $list' puts the committed one back." >&2
  exit 1
fi

echo "the list of deliveries"
deliveries="ofcom/antenna-database/deliveries.ndjson"
# Each line: one object, its fields and their form, its release named after
# the day the delivery arrived, a workbook whose checksum is not that of the
# original, which names people, and a file name used once in its release.
# Each line is parsed on its own: two objects on one line, or an object
# across two, are refused. jq -e exits 1 on false.
jq -e -R -s '
  split("\n") | if last == "" then .[:-1] else . end | map(fromjson)
  |
  def day: type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$");
  def sum: type == "string" and test("^[0-9a-f]{64}$");
  def name: type == "string" and test("^antenna-database_[a-z]+_[0-9]{4}-[0-9]{2}-[0-9]{2}\\.(xlsx|pdf)$");
  length > 0
  and all(.[];
    (.received | day)
    and .release == ("antenna-database-" + .received)
    and (.file | name)
    and (.sha256 | sum)
    and (.reference | type == "string" and length > 0)
    and (.original.file | type == "string" and length > 0)
    and (.original.sha256 | sum)
    and (
      (.content == "guide" and (.file | endswith(".pdf")) and .sha256 == .original.sha256)
      or (.content == "cells"
        and .sha256 != .original.sha256
        and (.operator | IN("swisscom", "sunrise", "salt"))
        and (.state | day)
        and .file == ("antenna-database_" + .operator + "_" + .state + ".xlsx")
        and (.rows | type == "number" and . > 0 and . == floor)
        and (.columns | type == "array" and length > 0 and all(.[]; type == "string" and test("^[A-Z]{1,2}$"))))
    ))
  and (map([.release, .file]) | length == (unique | length))
  and (map([.received, .file]) == (map([.received, .file]) | sort))
' "$deliveries" >/dev/null || {
  echo "error: $deliveries has a line that is not as README.md describes, a file listed twice in a release, or lines out of order" >&2
  exit 1
}

echo "scripts/delivery.sh"
# On a workbook made here, with a name in each place Excel keeps one: the
# copy must lose both names and the folder, and keep the sheet as it was.
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/book/docProps" "$fixture/book/xl/worksheets"
printf '%s' '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:creator>Jane Example</dc:creator><cp:lastModifiedBy>John Example</cp:lastModifiedBy></cp:coreProperties>' >"$fixture/book/docProps/core.xml"
printf '%s' '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:Choice Requires="x15"><x15ac:absPath url="\\server\userhome$\U00000000\Desktop\" xmlns:x15ac="http://schemas.microsoft.com/office/spreadsheetml/2010/11/ac"/></mc:Choice></mc:AlternateContent><sheets><sheet name="Tabelle1" sheetId="1"/></sheets></workbook>' >"$fixture/book/xl/workbook.xml"
printf '%s' '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Example</t></is></c></row></sheetData></worksheet>' >"$fixture/book/xl/worksheets/sheet1.xml"
(cd "$fixture/book" && zip -q -X "$fixture/received.xlsx" xl/worksheets/sheet1.xml docProps/core.xml xl/workbook.xml)
./scripts/delivery.sh "$fixture/received.xlsx" "$fixture/archived.xlsx" >"$fixture/out.txt"
if unzip -p "$fixture/archived.xlsx" docProps/core.xml xl/workbook.xml | grep -Eq 'Example|absPath|U00000000'; then
  echo "error: scripts/delivery.sh left a name or the folder in the copy" >&2
  exit 1
fi
if ! cmp -s <(unzip -p "$fixture/received.xlsx" xl/worksheets/sheet1.xml) <(unzip -p "$fixture/archived.xlsx" xl/worksheets/sheet1.xml); then
  echo "error: scripts/delivery.sh changed the sheet" >&2
  exit 1
fi
grep -Eq '^sha256=[0-9a-f]{64}$' "$fixture/out.txt" || {
  echo "error: scripts/delivery.sh did not print the copy's checksum" >&2
  exit 1
}
# What it does not know stops it, for the reason given, and nothing is
# written: each case is the workbook above with one part changed or added.
refused() {
  # What the case is, what the error must say, and the part, whose content
  # is read from the standard input.
  local case="$1" reason="$2" part="$3"
  rm -rf "$fixture/case" && cp -R "$fixture/book" "$fixture/case"
  mkdir -p "$fixture/case/$(dirname "$part")"
  cat >"$fixture/case/$part"
  rm -f "$fixture/case.xlsx" "$fixture/refused.xlsx"
  (cd "$fixture/case" && zip -q -X -D -r "$fixture/case.xlsx" .)
  if ./scripts/delivery.sh "$fixture/case.xlsx" "$fixture/refused.xlsx" 2>"$fixture/error.txt" ||
    [ -e "$fixture/refused.xlsx" ] || ! grep -qF "$reason" "$fixture/error.txt"; then
    echo "error: scripts/delivery.sh accepted a workbook with $case, or refused it for another reason:" >&2
    cat "$fixture/error.txt" >&2
    exit 1
  fi
}
declaration='<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
core='<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">'
workbook='<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
refused "comments" "parts this script does not know" xl/comments1.xml <<<'<comments><authors><author>Jane Example</author></authors></comments>'
refused "a creator with an attribute" "a name may be left" docProps/core.xml <<<"$declaration$core"'<dc:creator xml:lang="de-CH">Jane Example</dc:creator></cp:coreProperties>'
refused "a creator in CDATA" "a name may be left" docProps/core.xml <<<"$declaration$core"'<dc:creator><![CDATA[Jane Example]]></dc:creator></cp:coreProperties>'
refused "a creator across lines" "a name may be left" docProps/core.xml <<<"$declaration$core"$'\n<dc:creator>\nJane Example\n</dc:creator></cp:coreProperties>'
refused "a creator under another prefix" "a name may be left" docProps/core.xml <<<"$declaration"'<cp:coreProperties xmlns:d="http://purl.org/dc/elements/1.1/"><d:creator>Jane Example</d:creator></cp:coreProperties>'
refused "a title" "elements this script does not know" docProps/core.xml <<<"$declaration$core"'<dc:title>Jane Example</dc:title></cp:coreProperties>'
refused "a reservation" "elements this script does not know" xl/workbook.xml <<<"$declaration$workbook"'<fileSharing userName="Jane Example"/><sheets><sheet name="Tabelle1" sheetId="1"/></sheets></workbook>'
refused "a manager" "elements this script does not know" docProps/app.xml <<<"$declaration"'<Properties><Manager>Jane Example</Manager></Properties>'
refused "a custom property" "other than a sensitivity label" docProps/custom.xml <<<"$declaration"'<Properties><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="Owner"><vt:lpwstr>jane@example.org</vt:lpwstr></property></Properties>'
refused "a property on two lines" "other than a sensitivity label" docProps/custom.xml <<<"$declaration"'<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="MSIP_Label_00000000-0000-0000-0000-000000000000_Enabled"><vt:lpwstr>true</vt:lpwstr></property><property
fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="3" name="MSIP_Label_00000000-0000-0000-0000-000000000000_Owner"><vt:lpwstr>jane@example.org</vt:lpwstr></property></Properties>'
refused "a name in single quotes" "a property in a form this script does not know" docProps/custom.xml <<<"$declaration"'<Properties><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name='"'"'MSIP_Label_00000000-0000-0000-0000-000000000000_Enabled'"'"'><vt:lpwstr>true</vt:lpwstr></property></Properties>'
refused "a second name inside an attribute" "a property in a form this script does not know" docProps/custom.xml <<<"$declaration"'<Properties><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="Owner" x='"'"' name="MSIP_Label_00000000-0000-0000-0000-000000000000_Enabled"'"'"'><vt:lpwstr>Jane Example</vt:lpwstr></property></Properties>'
refused "the owner of a label" "other than a sensitivity label" docProps/custom.xml <<<"$declaration"'<Properties><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="MSIP_Label_00000000-0000-0000-0000-000000000000_Owner"><vt:lpwstr>jane@example.org</vt:lpwstr></property></Properties>'
refused "a named range's comment" "a named range an attribute" xl/workbook.xml <<<"$declaration$workbook"'<sheets><sheet name="Tabelle1" sheetId="1"/></sheets><definedNames><definedName name="a" comment="Jane Example">Tabelle1!A1</definedName></definedNames></workbook>'
refused "a named range's comment with spaces" "a named range an attribute" xl/workbook.xml <<<"$declaration$workbook"'<sheets><sheet name="Tabelle1" sheetId="1"/></sheets><definedNames><definedName name="a"
	comment = "Jane Example">Tabelle1!A1</definedName></definedNames></workbook>'
refused "a processing instruction" "a processing instruction" docProps/core.xml <<<"$declaration"'<?note Jane Example?>'"$core"'<dc:creator></dc:creator></cp:coreProperties>'
# A large part, read to the end: a check that stopped at the first match
# would let the instruction through under pipefail.
{
  printf '%s\n<?note Jane Example?>\n<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\n' "$declaration"
  for row in $(seq 1 20000); do
    printf '<row r="%d"><c r="A%d"><v>1</v></c></row>\n' "$row" "$row"
  done
  printf '</sheetData></worksheet>'
} | refused "a processing instruction in a large sheet" "a processing instruction" xl/worksheets/sheet1.xml
refused "no custom property" "a property in a form this script does not know" docProps/custom.xml <<<"$declaration"'<Properties/>'
refused "a footer" "elements this script does not know" xl/worksheets/sheet1.xml <<<"$declaration"'<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/><headerFooter><oddFooter>&amp;LPrepared by Jane Example</oddFooter></headerFooter></worksheet>'
# A comment of the zip archive, which the copy would keep.
rm -f "$fixture/commented.xlsx" "$fixture/refused.xlsx"
cp "$fixture/received.xlsx" "$fixture/commented.xlsx"
echo "Jane Example" | zip -q -z "$fixture/commented.xlsx"
if ./scripts/delivery.sh "$fixture/commented.xlsx" "$fixture/refused.xlsx" 2>"$fixture/error.txt" ||
  [ -e "$fixture/refused.xlsx" ] || ! grep -qF "a comment in the zip archive" "$fixture/error.txt"; then
  echo "error: scripts/delivery.sh accepted a workbook with a comment in the zip archive, or refused it for another reason:" >&2
  cat "$fixture/error.txt" >&2
  exit 1
fi
iconv -f UTF-8 -t UTF-16 <<<"$declaration$core<dc:creator>Jane Example</dc:creator></cp:coreProperties>" |
  refused "a creator in UTF-16" "not in UTF-8" docProps/core.xml

echo "All checks passed."
