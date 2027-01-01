#!/bin/sh
# Collects the texts of qml/ and the tr!("...") texts of src/ (into a temporary folder), then brings lang/*.json
# up to date: a new text gets an id in lang/en_US.json (check the id!) and its English text in every other language
# file, where it waits for its translation; a text that is gone is removed.
# Add a language by adding lang/<locale>.json (and a line to LANGUAGES in src/i18n.rs).
cd "$(dirname "$0")/.." || exit 1
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
sh tools/rust-texts.sh "$TMP/rust_texts.cpp" || exit 1
LUPDATE=$(command -v lupdate6 || command -v lupdate || echo "$(qmake6 -query QT_INSTALL_BINS)/lupdate")
"$LUPDATE" -no-obsolete -locations none qml "$TMP/rust_texts.cpp" -source-language en -ts "$TMP/easyboard.ts" || exit 1
python3 tools/sync-lang.py "$TMP/easyboard.ts"
