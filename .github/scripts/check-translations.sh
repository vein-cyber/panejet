#!/usr/bin/env bash

set -euxo pipefail

old=$(mktemp -d)
trap 'rm -rf "$old"' EXIT
command_po="$old/command.catalog"
untranslated_po="$old/untranslated.catalog"
fuzzy_po="$old/fuzzy.catalog"

cp po/*.po po/com.mitchellh.ghostty.pot "$old"/
zig build update-translations

# Compare previous POT to current POT
msgcmp "$old"/com.mitchellh.ghostty.pot po/com.mitchellh.ghostty.pot --use-untranslated

# Compare committed POs (before regeneration) to current POT
for f in "$old"/*.po; do
  # Ignore untranslated entries; any diagnostic means the `.po` is out of sync
  if ! out=$(msgcmp --use-untranslated "$f" po/com.mitchellh.ghostty.pot 2>&1) || [ -n "$out" ]; then
    echo "$out" >&2
    exit 1
  fi
done

# The macOS command palette and App Intents expose core command metadata through
# gettext. Simplified Chinese must therefore keep every command title and
# description translated and non-fuzzy.
msgfmt --check --check-format -o /dev/null po/zh_CN.po
msggrep -N src/input/command.zig po/zh_CN.po > "$command_po"
msgattrib --force-po --untranslated --no-obsolete --no-wrap "$command_po" \
  -o "$untranslated_po"
msgattrib --force-po --only-fuzzy --no-obsolete --no-wrap "$command_po" \
  -o "$fuzzy_po"

if grep -q '^msgid "[^"]' "$untranslated_po"; then
  echo "po/zh_CN.po has untranslated command metadata" >&2
  exit 1
fi

if grep -q '^msgid "[^"]' "$fuzzy_po"; then
  echo "po/zh_CN.po has fuzzy command metadata" >&2
  exit 1
fi
