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
# are the ones OFCOM sent. A part it does not know, such as comments, which
# name their authors, stops it: such a workbook is checked by hand first.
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
[ ! -e "$copy" ] || fail "$copy exists already; the script never writes over a file"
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

# The parts of the workbooks OFCOM has sent. Anything else is new, and may
# hold a name: comments, threaded comments and their persons, a custom XML.
known='^(\[Content_Types\]\.xml|_rels/\.rels|docProps/(core|app|custom)\.xml|xl/workbook\.xml|xl/_rels/workbook\.xml\.rels|xl/worksheets/sheet[0-9]+\.xml|xl/theme/theme[0-9]+\.xml|xl/styles\.xml|xl/sharedStrings\.xml)$'
parts="$(zipinfo -1 "$original")"
unknown="$(grep -Ev "$known" <<<"$parts" || true)"
[ -z "$unknown" ] || fail "$original holds parts this script does not know, which may name people; check them by hand: $(tr '\n' ' ' <<<"$unknown")"
grep -qx 'docProps/core.xml' <<<"$parts" || fail "$original has no docProps/core.xml"
grep -qx 'xl/workbook.xml' <<<"$parts" || fail "$original has no xl/workbook.xml"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/parts/docProps" "$work/parts/xl"
unzip -p "$original" docProps/core.xml >"$work/core.xml"
unzip -p "$original" xl/workbook.xml >"$work/workbook.xml"

# Excel writes each part on one line, and these elements hold text only.
sed -E \
  -e 's#<dc:creator>[^<]*</dc:creator>#<dc:creator></dc:creator>#g' \
  -e 's#<cp:lastModifiedBy>[^<]*</cp:lastModifiedBy>#<cp:lastModifiedBy></cp:lastModifiedBy>#g' \
  "$work/core.xml" >"$work/parts/docProps/core.xml"
sed -E \
  -e 's#<mc:AlternateContent[^>]*><mc:Choice Requires="x15"><x15ac:absPath [^>]*/></mc:Choice></mc:AlternateContent>##g' \
  "$work/workbook.xml" >"$work/parts/xl/workbook.xml"

# What must be gone, whatever form the original gave it.
if grep -Eq '<dc:creator>[^<]|<cp:lastModifiedBy>[^<]' "$work/parts/docProps/core.xml"; then
  fail "a name is left in docProps/core.xml, in a form this script does not know"
fi
if grep -q 'absPath' "$work/parts/xl/workbook.xml"; then
  fail "the folder is left in xl/workbook.xml, in a form this script does not know"
fi
if unzip -p "$original" docProps/app.xml 2>/dev/null | grep -Eq '<Manager>[^<]'; then
  fail "docProps/app.xml names a manager; check it by hand"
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
[ "$(others "$original")" = "$(others "$work/copy.xlsx")" ] ||
  fail "the copy's other parts differ from the original's; nothing was written"
[ "$(zipinfo -1 "$work/copy.xlsx" | sort)" = "$(sort <<<"$parts")" ] ||
  fail "the copy does not hold the same parts as the original; nothing was written"
unzip -tqq "$work/copy.xlsx" >/dev/null || fail "the copy is not a readable zip archive; nothing was written"

cp "$work/copy.xlsx" "$copy"
echo "original=$(sha256 "$original")"
echo "sha256=$(sha256 "$copy")"
