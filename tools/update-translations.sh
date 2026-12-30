#!/bin/sh
# Refreshes translations/*.ts from the texts in qml/ and the tr!("...") texts in src/ (new texts are added, removed ones
# are marked obsolete).
# Add a language by adding its code to the list: the file is created on the first run.
cd "$(dirname "$0")/.." || exit 1
sh tools/rust-texts.sh || exit 1
LUPDATE=$(command -v lupdate6 || command -v lupdate || echo "$(qmake6 -query QT_INSTALL_BINS)/lupdate")
for code in es ru tr da bg de fr pt_BR it pl nl uk ja ko sv zh_CN; do
    "$LUPDATE" -no-obsolete -locations none qml translations/rust_texts.cpp -source-language en -target-language "$code" -ts "translations/easyboard_$code.ts" || exit 1
done
"$LUPDATE" -no-obsolete -locations none qml translations/rust_texts.cpp -source-language en -ts translations/easyboard.ts
