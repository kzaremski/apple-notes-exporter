#!/usr/bin/env bash
# Offline checks for the paths we can exercise without NoteStore / Full Disk Access:
# CLI help, --folder copy, sync-status history, missing-db export.
set -euo pipefail

CLI="${1:-}"
if [ -z "$CLI" ] || [ ! -x "$CLI" ]; then
  echo "usage: $0 /path/to/notes-export" >&2
  exit 2
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass() { echo "  ✓ $1"; }
fail() { echo "  ✗ $1" >&2; exit 1; }

echo "🧪 Offline CLI checks"
echo "   CLI: $CLI"

"$CLI" --help >/dev/null 2>&1 || fail "notes-export --help"
"$CLI" --help | grep -q "list-notes" || fail "root help lists list-notes"
pass "root help"

"$CLI" export --help 2>&1 | grep -q "folder id" || fail "export --help mentions folder id"
"$CLI" export --help 2>&1 | grep -q "subfolders" || fail "export --help mentions subfolders"
"$CLI" export --help 2>&1 | grep -q "include-deleted" || fail "export --help mentions include-deleted"
"$CLI" export --help 2>&1 | grep -q "shared-attachments" || fail "export --help mentions shared-attachments"
"$CLI" export --help 2>&1 | grep -q "html-indexes" || fail "export --help mentions html-indexes"
pass "export --folder help"

"$CLI" list-notes --help 2>&1 | grep -q "folder id" || fail "list-notes --help mentions folder id"
"$CLI" list-notes --help 2>&1 | grep -q "include-deleted" || fail "list-notes --help mentions include-deleted"
pass "list-notes --folder help"

"$CLI" sync-status --help 2>&1 | grep -q "history" || fail "sync-status --help mentions history"
pass "sync-status help"

mkdir -p "$TMP/empty"
empty_json=$("$CLI" sync-status -o "$TMP/empty")
python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d.get("manifestFound") is False, d
' <<< "$empty_json" || fail "sync-status without manifest"
pass "sync-status missing manifest"

mkdir -p "$TMP/with-history"
cat > "$TMP/with-history/AppleNotesExportSyncWatermark.json" << 'EOF'
{
  "version" : 1,
  "lastSync" : 1700000000,
  "notes" : {
    "1" : {
      "attachmentPaths" : [],
      "exportedPath" : "iCloud/Notes/Keep.md",
      "modificationDate" : 1700000000
    }
  },
  "history" : [
    {
      "timestamp" : 1700000100,
      "added" : [
        { "noteId" : "1", "path" : "iCloud/Notes/Keep.md" },
        { "noteId" : "2", "path" : "iCloud/Notes/Gone.md" }
      ],
      "updated" : [],
      "deleted" : []
    },
    {
      "timestamp" : 1700000200,
      "added" : [],
      "updated" : [
        { "noteId" : "1", "path" : "iCloud/Notes/Keep.md" }
      ],
      "deleted" : [
        { "noteId" : "2", "path" : "iCloud/Notes/Gone.md" }
      ]
    }
  ]
}
EOF

hist_json=$("$CLI" sync-status -o "$TMP/with-history")
python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert d.get("manifestFound") is True, d
assert d.get("trackedNotes") == 1, d
assert d.get("historyRuns") == 2, d
hist = d.get("history") or []
assert len(hist) == 2, hist
last = hist[-1]
assert last.get("deletedCount") == 1, last
assert last["deleted"][0]["path"] == "iCloud/Notes/Gone.md", last
assert last["updated"][0]["path"] == "iCloud/Notes/Keep.md", last
' <<< "$hist_json" || fail "sync-status history diff"
pass "sync-status file/folder history"

mkdir -p "$TMP/export-out"
set +e
"$CLI" export --output "$TMP/export-out" --format txt \
  --db "$TMP/missing/NoteStore.sqlite" >"$TMP/export-out/stdout.txt" 2>"$TMP/export-out/stderr.txt"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  fail "export against missing NoteStore should fail (rc=$rc)"
fi
if ! grep -q "databaseUnavailable" "$TMP/export-out/stderr.txt"; then
  fail "missing-db export should report databaseUnavailable"
fi
pass "export --db absolute missing path (rc=$rc)"

set +e
"$CLI" export --output "$TMP/export-out" --format txt \
  --db "~/definitely-not-notestore/NoteStore.sqlite" >"$TMP/tilde-stdout.txt" 2>"$TMP/tilde-stderr.txt"
trc=$?
set -e
if [ "$trc" -eq 0 ]; then
  fail "export --db with tilde should fail"
fi
if grep -q "definitely-not-notestore" "$TMP/tilde-stderr.txt" && grep -q "~/" "$TMP/tilde-stderr.txt"; then
  fail "error still contains an unexpanded tilde"
fi
pass "export --db expands tilde before open"

"$CLI" export --help 2>&1 | grep -q "docx-font" || fail "export --help mentions docx-font"
"$CLI" export --help 2>&1 | grep -q "docx-font-size" || fail "export --help mentions docx-font-size"
pass "export --docx-font help"

# Invalid DOCX typography is rejected with exit 2 before the database is
# opened, so a missing NoteStore does not mask the validation error.
for bad in "--docx-font comic-sans" "--docx-font-size 5" "--docx-font-size 100"; do
  set +e
  # shellcheck disable=SC2086
  "$CLI" export --output "$TMP/docx-bad" --format docx $bad \
    --db "$TMP/missing/NoteStore.sqlite" >"$TMP/docx-stdout.txt" 2>"$TMP/docx-stderr.txt"
  drc=$?
  set -e
  if [ "$drc" -ne 2 ]; then
    fail "export $bad should exit 2 (rc=$drc)"
  fi
  grep -qi "docx" "$TMP/docx-stderr.txt" || fail "export $bad should explain the DOCX error"
done
pass "export rejects invalid --docx-font / --docx-font-size"

for flag in docx-page-size docx-landscape docx-margin docx-line-spacing; do
  "$CLI" export --help 2>&1 | grep -q -- "--$flag" || fail "export --help mentions $flag"
done
pass "export --docx page setup help"

# Invalid DOCX/ODT page setup is rejected the same way.
for bad in "--docx-page-size b9" "--docx-margin 10" "--docx-margin 3in" "--docx-margin wide" "--docx-line-spacing 3"; do
  set +e
  # shellcheck disable=SC2086
  "$CLI" export --output "$TMP/docx-bad" --format odt $bad \
    --db "$TMP/missing/NoteStore.sqlite" >"$TMP/docx-stdout.txt" 2>"$TMP/docx-stderr.txt"
  drc=$?
  set -e
  if [ "$drc" -ne 2 ]; then
    fail "export $bad should exit 2 (rc=$drc)"
  fi
  grep -qi "docx" "$TMP/docx-stderr.txt" || fail "export $bad should explain the DOCX error"
done
pass "export rejects invalid --docx page setup"

# Invalid PDF page setup is rejected with exit 2 before the database is opened.
for bad in "--page-size b9" "--split ipad-12" "--page-size legal --split half"; do
  set +e
  # shellcheck disable=SC2086
  "$CLI" export --output "$TMP/pdf-bad" --format pdf-vector $bad \
    --db "$TMP/missing/NoteStore.sqlite" >"$TMP/pdf-stdout.txt" 2>"$TMP/pdf-stderr.txt"
  prc=$?
  set -e
  if [ "$prc" -ne 2 ]; then
    fail "export $bad should exit 2 (rc=$prc)"
  fi
  grep -q "Unknown" "$TMP/pdf-stderr.txt" "$TMP/pdf-stdout.txt" || fail "export $bad should explain the error"
done
pass "export rejects invalid --page-size / --split"

# MCP export_notes takes page_size, landscape and split, advertises the same
# lists as the CLI, and rejects bad values with the CLI's messages. Only
# invalid calls are sent: they fail before the Notes database is opened, and
# the server has no database override, so a valid call would read the real
# NoteStore.
MCP="$(dirname "$CLI")/notes-export-mcp"
if [ -x "$MCP" ]; then
  mcp_out="$TMP/mcp-out"
  {
    echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"offline-test","version":"1"}}}'
    echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
    echo '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    id=10
    for args in '"page_size":"b9"' '"split":"ipad-12"' '"page_size":"legal","split":"half"' '"landscape":"yes"' '"page_size":5' '"split":true' '"docx_margin":200' '"docx_margin":true' '"docx_margin":"9in"'; do
      echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"method\":\"tools/call\",\"params\":{\"name\":\"export_notes\",\"arguments\":{\"output\":\"$mcp_out\",\"format\":\"pdf-vector\",$args}}}"
      id=$((id + 1))
    done
    sleep 2
  } | "$MCP" >"$TMP/mcp-responses.txt" 2>/dev/null || true
  python3 - "$TMP/mcp-responses.txt" <<'PY' || fail "MCP page setup arguments"
import json, sys
responses = {}
for line in open(sys.argv[1]):
    line = line.strip()
    if line:
        message = json.loads(line)
        responses[message.get("id")] = message.get("result", {})
props = [t for t in responses[2]["tools"] if t["name"] == "export_notes"][0]["inputSchema"]["properties"]
assert props["page_size"]["enum"] == ["letter", "a4", "a5", "legal", "tabloid"], props["page_size"]
assert props["landscape"]["type"] == "boolean", props["landscape"]
assert props["docx_margin"]["type"] == ["number", "string"], props["docx_margin"]
assert props["split"]["enum"] == ["fit-page", "ipad-11-portrait", "ipad-11-landscape",
                                  "ipad-13-portrait", "ipad-13-landscape"], props["split"]
splits = "Valid splits: fit-page, ipad-11-portrait, ipad-11-landscape, ipad-13-portrait, ipad-13-landscape."
sizes = "Valid sizes: letter, a4, a5, legal, tabloid."
expected = {
    10: "Unknown page size 'b9'. " + sizes,
    11: "Unknown split 'ipad-12'. " + splits,
    12: "Unknown split 'half'. " + splits,
    13: "'landscape' must be a boolean.",
    14: "'page_size' must be a string. " + sizes,
    15: "'split' must be a string. " + splits,
    # A JSON number is quoted the way the CLI quotes --docx-margin 200.
    16: "DOCX/ODT margin must be between 18 and 144 points (0.25in to 2in); got '200'.",
    17: "'docx_margin' must be a number of points or a string such as \"1in\".",
    18: "DOCX/ODT margin must be between 18 and 144 points (0.25in to 2in); got '9in'.",
}
for call_id, text in expected.items():
    result = responses[call_id]
    assert result.get("isError") is True, (call_id, result)
    assert result["content"][0]["text"] == text, (call_id, result["content"][0]["text"])
PY
  [ ! -e "$mcp_out" ] || fail "MCP created the output directory for a rejected call"
  pass "MCP page_size / landscape / split / docx_margin schema and rejection"
else
  fail "MCP not found at $MCP"
fi

echo "✅ Offline CLI checks passed"
