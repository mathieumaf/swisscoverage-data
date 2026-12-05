#!/usr/bin/env bash
#
# Prepares a workbook that OFCOM sent under the Freedom of Information Act for
# the archive: writes a copy without the names that Excel records of the
# people who saved it, and prints the checksums of both files.
#
#   scripts/delivery.sh <workbook as received> <copy to write>
#
# Excel keeps, besides the cells:
#
#   docProps/core.xml   the names of who created the workbook and of who
#                       saved it last (dc:creator, cp:lastModifiedBy)
#   xl/workbook.xml     the folder it was last saved in (x15ac:absPath),
#                       which names a user's home folder
#
# The copy has both names emptied and the folder removed. Every other part of
# the workbook is copied as it is, compressed bytes included: the script
# checks that their sizes and CRC-32 are those of the original, so the cells
# are the ones OFCOM sent. It stops, and the workbook is checked by hand
# first, on what it does not know: a part such as comments, which name their
# authors, or a part given twice; in the parts that describe the workbook and
# in its sheets, an element Excel did not write in OFCOM's workbooks, such as
# the person who reserved it (fileSharing), a manager, a title, a template's
# path, a sheet's header or footer, a named range's comment, or a processing
# instruction; a comment of the zip archive or of one of its parts; such a
# part in another encoding than UTF-8; a name or a folder in another form than
# the one it removes; and a custom property other than a sensitivity label's.
#
# Needs zip, unzip and sha256sum (shasum on macOS). Uploads nothing and
# commits nothing.

set -euo pipefail

fail() {
  echo "error: $*" >&2
  exit 1
}

[ "$#" -eq 2 ] || fail "usage: scripts/delivery.sh <workbook as received> <copy to write>"
original="$1"
copy="$2"
[ -f "$original" ] || fail "$original is not a file"
[ ! -e "$copy" ] && [ ! -L "$copy" ] || fail "$copy exists already; the script never writes over a file"
# A path that starts with a dash would read as an option of unzip or zip.
case "$original" in -*) original="./$original" ;; esac
case "$copy" in -*) copy="./$copy" ;; esac
case "$copy" in
*.xlsx) ;;
*) fail "the copy must be named .xlsx" ;;
esac

sha256() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}

unzip -tqq "$original" >/dev/null 2>&1 || fail "$original is not a readable zip archive, as an .xlsx file is"

# The parts of the workbooks OFCOM has sent, docProps/custom.xml in the
# smaller ones of Swisscom. Anything else is new, and may hold a name:
# comments, threaded comments and their persons, a custom XML.
known='^(\[Content_Types\]\.xml|_rels/\.rels|docProps/(core|app|custom)\.xml|xl/workbook\.xml|xl/_rels/workbook\.xml\.rels|xl/worksheets/sheet[0-9]+\.xml|xl/theme/theme[0-9]+\.xml|xl/styles\.xml|xl/sharedStrings\.xml)$'
parts="$(zipinfo -1 "$original")"
unknown="$(grep -Ev "$known" <<<"$parts" || true)"
[ -z "$unknown" ] || fail "$original holds parts this script does not know, which may name people; check them by hand: $(tr '\n' ' ' <<<"$unknown")"
# unzip reads one of two parts of the same name, and the checks below compare
# names: the other could carry the names into the copy.
twice="$(sort <<<"$parts" | uniq -d)"
[ -z "$twice" ] || fail "$original holds a part twice: $(tr '\n' ' ' <<<"$twice")"
grep -qx 'docProps/core.xml' <<<"$parts" || fail "$original has no docProps/core.xml"
grep -qx 'xl/workbook.xml' <<<"$parts" || fail "$original has no xl/workbook.xml"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/parts/docProps" "$work/parts/xl"
unzip -p "$original" docProps/core.xml >"$work/core.xml"
unzip -p "$original" xl/workbook.xml >"$work/workbook.xml"

# The checks below read text: the parts that describe the workbook, and its
# sheets, must be in UTF-8, as Excel writes them, and begin as it begins them. In UTF-16, a name
# would match none of them.
for part in docProps/core.xml xl/workbook.xml docProps/app.xml docProps/custom.xml $(grep -E '^xl/worksheets/sheet[0-9]+\.xml$' <<<"$parts"); do
  grep -qx "$part" <<<"$parts" || continue
  unzip -p "$original" "$part" >"$work/declared"
  [ "$(head -c 55 "$work/declared")" = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' ] &&
    [ "$(tr -d '\000' <"$work/declared" | wc -c)" = "$(wc -c <"$work/declared")" ] ||
    fail "$part is not in UTF-8 as Excel writes it; check it by hand"
done

# Excel writes each part on one line, and these elements hold text only.
sed -E \
  -e 's#<dc:creator>[^<]*</dc:creator>#<dc:creator></dc:creator>#g' \
  -e 's#<cp:lastModifiedBy>[^<]*</cp:lastModifiedBy>#<cp:lastModifiedBy></cp:lastModifiedBy>#g' \
  "$work/core.xml" >"$work/parts/docProps/core.xml"
sed -E \
  -e 's#<mc:AlternateContent[^>]*><mc:Choice Requires="x15"><x15ac:absPath [^>]*/></mc:Choice></mc:AlternateContent>##g' \
  "$work/workbook.xml" >"$work/parts/xl/workbook.xml"

# How many lines of the standard input match grep's arguments, read to the
# end. A check never ends a pipeline with grep -q: it stops at the first
# match, the command before it then fails on a closed pipe, and under
# pipefail the whole pipeline reads as no match.
matches() {
  LC_ALL=C grep -c "$@" || true
}

# What must be gone, whatever form the original gave it. Once the two empty
# elements are set aside, any trace of them is a form the sed above does not
# know: with a prefix or an attribute of its own, or across lines. The script
# stops rather than guess.
if [ "$(sed -e 's#<dc:creator></dc:creator>##' -e 's#<cp:lastModifiedBy></cp:lastModifiedBy>##' "$work/parts/docProps/core.xml" |
  matches -Ei 'creator|lastModifiedBy')" -gt 0 ]; then
  fail "a name may be left in docProps/core.xml, in a form this script does not know"
fi
if grep -Eiq 'absPath' "$work/parts/xl/workbook.xml"; then
  fail "the folder may be left in xl/workbook.xml, in a form this script does not know"
fi
# A named range can carry free text in its attributes, such as a comment.
# Each one, read on one line, must have only the attributes Excel gave those
# of OFCOM's workbooks, in the form Excel writes them: any other attribute,
# or spaces around an equals sign, stops the script.
named="$(LC_ALL=C tr '\t\r\n' '   ' <"$work/parts/xl/workbook.xml" | { LC_ALL=C grep -Eo '<definedName[^A-Za-z0-9_:.-][^>]*>' || true; })"
if [ "$(grep -v '^$' <<<"$named" | matches -Evx '<definedName( (name|localSheetId|hidden)="[^"]*")*>')" -gt 0 ]; then
  fail "xl/workbook.xml gives a named range an attribute this script does not know, which may name people; check it by hand"
fi
# The zip archive itself can carry comments, which the copy would keep.
if [ -n "$(unzip -zq "$original")" ] ||
  [ "$(zipinfo -v "$original" | grep 'length of file comment:' | matches -v ' 0 characters')" -gt 0 ]; then
  fail "$original has a comment in the zip archive, which may name people; check it by hand"
fi

# The parts that describe the workbook, and its sheets, hold only the
# elements Excel wrote in OFCOM's workbooks. Anything else, such as a sheet's
# header or footer, or a section that is not an element (CDATA, a comment, a
# declaration of entities), may hold a name.
only() {
  # The part's name and the names its elements may have; its content is
  # read from the standard input.
  local name="$1" allowed="$2" extra
  LC_ALL=C cat >"$work/only"
  # After the declaration, which is 55 bytes as checked above, a processing
  # instruction (<?…?>) is free text too.
  if LC_ALL=C grep -q '<!' "$work/only" || [ "$(tail -c +56 "$work/only" | matches '<?')" -gt 0 ]; then
    fail "$name holds CDATA, a comment, a declaration or a processing instruction, which may name people; check it by hand"
  fi
  extra="$(LC_ALL=C grep -Eo '<[^/?!][^ />]*' "$work/only" | cut -c 2- | LC_ALL=C sort -u | grep -Evx "$allowed" || true)"
  [ -z "$extra" ] || fail "$name holds elements this script does not know, which may name people; check them by hand: $(tr '\n' ' ' <<<"$extra")"
}
only docProps/core.xml 'cp:coreProperties|dc:creator|cp:lastModifiedBy|dcterms:created|dcterms:modified' \
  <"$work/parts/docProps/core.xml"
only xl/workbook.xml 'workbook|fileVersion|workbookPr|xr:revisionPtr|bookViews|workbookView|sheets|sheet|definedNames|definedName|calcPr|extLst|ext|x15:workbookPr|xcalcf:calcFeatures|xcalcf:feature|xlwcv:version' \
  <"$work/parts/xl/workbook.xml"
if grep -qx 'docProps/app.xml' <<<"$parts"; then
  unzip -p "$original" docProps/app.xml |
    only docProps/app.xml 'Properties|Application|DocSecurity|ScaleCrop|HeadingPairs|TitlesOfParts|vt:vector|vt:variant|vt:lpstr|vt:i4|Company|LinksUpToDate|SharedDoc|HyperlinksChanged|AppVersion|TotalTime'
fi
while read -r sheet; do
  unzip -p "$original" "$sheet" |
    only "$sheet" 'worksheet|dimension|sheetViews|sheetView|selection|pane|sheetFormatPr|cols|col|sheetData|row|c|v|f|is|t|autoFilter|pageMargins'
done < <(grep -E '^xl/worksheets/sheet[0-9]+\.xml$' <<<"$parts")
# A sensitivity label writes its own properties, none of which names a
# person, except the one of who set it (_Owner) in some versions of Office.
# Any other property may hold anything.
if grep -qx 'docProps/custom.xml' <<<"$parts"; then
  unzip -p "$original" docProps/custom.xml | only docProps/custom.xml 'Properties|property|vt:lpwstr|vt:bool|vt:filetime|vt:i4'
  label='^MSIP_Label_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}_(ActionId|ContentBits|Enabled|Method|Name|SetDate|SiteId|Tag)$'
  # On one line, whatever spaces and line breaks the part has: a property
  # whose attributes start on the next line is a property still. Every one
  # must give its name in the form read here, or the counts differ.
  unzip -p "$original" docProps/custom.xml | LC_ALL=C tr '\t\r\n' '   ' >"$work/custom.xml"
  # Each tag in the form Excel writes, with its name last: a second name
  # inside another attribute cannot pass for the property's own.
  properties="$(LC_ALL=C grep -Eo '<property [^>]*>' "$work/custom.xml" |
    sed -nE 's#^<property fmtid="\{[0-9A-F-]{36}\}" pid="[0-9]+" name="([^"]*)">$#\1#p' || true)"
  count="$({ LC_ALL=C grep -Eo '<property[ />]' "$work/custom.xml" || true; } | wc -l | tr -d ' ')"
  [ "$count" -gt 0 ] && [ "$(grep -c . <<<"$properties" || true)" = "$count" ] ||
    fail "docProps/custom.xml has a property in a form this script does not know; check it by hand"
  extra="$(grep -Ev "$label" <<<"$properties" || true)"
  [ -z "$extra" ] || fail "docProps/custom.xml has properties other than a sensitivity label's; check them by hand: $(tr '\n' ' ' <<<"$extra")"
fi

# zip replaces the two parts in a copy and leaves the others as they are,
# compressed bytes included. A fixed date and no extra fields make the new
# parts the same from one run to the next.
cp "$original" "$work/copy.xlsx"
touch -t 198001010000 "$work/parts/docProps/core.xml" "$work/parts/xl/workbook.xml"
(cd "$work/parts" && zip -q -X "$work/copy.xlsx" docProps/core.xml xl/workbook.xml)

# Every other part must have the size and CRC-32 it had: the cells are the
# ones OFCOM sent.
others() {
  # Length, method, compressed size, CRC-32 and name of each part.
  unzip -lv "$1" | awk '$7 ~ /^[0-9a-f]{8}$/ && $NF != "docProps/core.xml" && $NF != "xl/workbook.xml" { print $1, $2, $3, $7, $NF }' | sort
}
# Two empty lists would be equal too: the list must name every other part.
[ "$(others "$original" | grep -c .)" -eq "$(($(grep -c . <<<"$parts") - 2))" ] ||
  fail "unzip -lv printed a list this script cannot read; nothing was written"
[ "$(others "$original")" = "$(others "$work/copy.xlsx")" ] ||
  fail "the copy's other parts differ from the original's; nothing was written"
[ "$(zipinfo -1 "$work/copy.xlsx" | sort)" = "$(sort <<<"$parts")" ] ||
  fail "the copy does not hold the same parts as the original; nothing was written"
unzip -tqq "$work/copy.xlsx" >/dev/null || fail "the copy is not a readable zip archive; nothing was written"

# noclobber refuses a file, or a link, that appeared at that path meanwhile.
(set -o noclobber && cat "$work/copy.xlsx" >"$copy") || fail "$copy could not be written"
echo "original=$(sha256 "$original")"
echo "sha256=$(sha256 "$copy")"
