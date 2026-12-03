#!/bin/bash
# Copies Fresh's built-in themes into the app (Contents/Resources/FreshThemes), where the Git view reads the Editor theme's
# syntax colors from (doc/dev/git_spec.md 8.1). Fresh builds them into its binary only, so the app keeps a copy.
#   macos/tools/copy_fresh_themes.sh "<app bundle>"
set -euo pipefail
cd "$(dirname "$0")/../.."
app="${1:?copy_fresh_themes: give the app bundle}"
source_dir="$(grep '^FC_FRESH_SOURCE_DIR:' build-macos/CMakeCache.txt 2>/dev/null | cut -d= -f2- || true)"
[[ -n "$source_dir" ]] || source_dir="../editor-fresh"
themes="$source_dir/crates/fresh-editor-core/themes"
if ! ls "$themes"/*.json > /dev/null 2>&1; then
  echo "copy_fresh_themes: no themes in $themes; diffs will have no syntax colors" >&2
  exit 0
fi
target="$app/Contents/Resources/FreshThemes"
rm -rf "$target"
mkdir -p "$target"
cp "$themes"/*.json "$target/"
# The copy is the checkout's set, file for file.
diff -rq "$themes" "$target" > /dev/null || { echo "copy_fresh_themes: the copied themes differ from $themes" >&2; exit 1; }
echo "copy_fresh_themes: $(ls "$target" | wc -l | tr -d ' ') themes from $themes"
