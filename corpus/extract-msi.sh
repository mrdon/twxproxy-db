#!/usr/bin/env bash
# Re-runnable extraction of the script packs from the MSIs into corpus/scripts/.
# Needs msitools (msiextract); intended for the twx/toolchain image. Run from anywhere.
# The MSIs are untrusted data: we only unpack them, never execute anything from them.
# Output is byte-exact (no line-ending conversion). Binaries (.exe .dll .wav) are skipped.
#
# Layout: pack root = the MSI's TWXProxy/Scripts/ directory. Non-script top-level
# files shipped next to Scripts/ (readmes, licences, html docs, zip) go to <pack>/_root/.
set -euo pipefail
export LC_ALL=C

repo=$(cd "$(dirname "$0")/.." && pwd)
out="$repo/corpus/scripts"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# pack-dir  source-msi (relative to repo)
packs=(
  "twxs27            msi/TWXS27-Pre1.msi"
  "mombot47          msi/Mombot47-Pre1.msi"
  "zedbot220         msi/Zedbot220-Pre1.msi"
  "twxp27-2.6.21a    msi/TWXP27-Pre1.msi"
  "twxp27-2.7.00a    oracle/TWXP27-2.7.00a.msi"
)

for entry in "${packs[@]}"; do
  read -r pack msi <<<"$entry"
  src="$tmp/$pack"
  mkdir -p "$src"
  msiextract -C "$src" "$repo/$msi" >/dev/null
  root="$src/Program Files/AppFolder/TWXProxy"
  dest="$out/$pack"
  rm -rf "$dest"
  mkdir -p "$dest"
  if [ -d "$root/Scripts" ]; then
    # --no-preserve=mode,timestamps keeps results independent of the MSI
    cp -a --no-preserve=mode,ownership,timestamps "$root/Scripts/." "$dest/"
  fi
  # non-binary files beside Scripts/
  while IFS= read -r -d '' f; do
    mkdir -p "$dest/_root"
    cp --no-preserve=mode,ownership,timestamps "$f" "$dest/_root/"
  done < <(find "$root" -maxdepth 1 -type f ! -iname '*.exe' ! -iname '*.dll' ! -iname '*.wav' -print0 | sort -z)
  # drop binaries that live inside Scripts/ too
  find "$dest" -type f \( -iname '*.exe' -o -iname '*.dll' -o -iname '*.wav' \) -delete
  chmod -R u+rwX,go+rX,go-w "$dest"
  echo "$pack: $(find "$dest" -type f | wc -l) files from $msi"
done
