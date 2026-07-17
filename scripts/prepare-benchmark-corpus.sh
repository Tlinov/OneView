#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
MANIFEST="$ROOT/Benchmarks/corpus.manifest"
DESTINATION="$ROOT/Build/Benchmarks/ExternalCorpus"

mkdir -p "$DESTINATION"

while IFS='|' read -r expected filename source license; do
    [[ -z "$expected" || "$expected" == \#* ]] && continue
    target="$DESTINATION/$filename"
    actual=""
    if [[ -f "$target" ]]; then
        actual="$(shasum -a 256 "$target" | cut -d' ' -f1)"
    fi
    if [[ "$actual" != "$expected" ]]; then
        temporary="$target.download"
        rm -f "$temporary"
        curl --fail --location --silent --show-error --retry 2 "$source" --output "$temporary"
        actual="$(shasum -a 256 "$temporary" | cut -d' ' -f1)"
        if [[ "$actual" != "$expected" ]]; then
            rm -f "$temporary"
            print -u2 "Checksum mismatch for $filename"
            exit 1
        fi
        mv "$temporary" "$target"
    fi
    print "$filename | $license"
done < "$MANIFEST"

print "$DESTINATION"
