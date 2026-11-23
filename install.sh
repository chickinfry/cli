#!/bin/sh
set -eu

version='v0.5.0'
base="https://github.com/chickinfry/cli/releases/download/$version"
os=$(uname -s)
arch=$(uname -m)
case "$os" in Darwin) platform=darwin ;; Linux) platform=linux ;; *) platform= ;; esac
case "$arch" in arm64|aarch64) cpu=arm64 ;; x86_64|amd64) cpu=amd64 ;; *) cpu= ;; esac
if [ -z "$platform" ] || [ -z "$cpu" ]; then
  echo "Unsupported platform: $os/$arch." >&2
  exit 1
fi

install_dir=${CHIK_INSTALL_DIR:-"$HOME/.local/bin"}
if ! mkdir -p "$install_dir" || [ ! -w "$install_dir" ]; then
  echo "Installation directory is not writable: $install_dir. Set CHIK_INSTALL_DIR to a writable directory." >&2
  exit 1
fi
target="$install_dir/chik"
if [ -L "$target" ] || { [ -e "$target" ] && [ ! -f "$target" ]; }; then
  echo 'Installation target must be a regular file.' >&2
  exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
  digest() { sha256sum "$1" | cut -d ' ' -f 1; }
elif command -v shasum >/dev/null 2>&1; then
  digest() { shasum -a 256 "$1" | cut -d ' ' -f 1; }
else
  echo 'A SHA-256 tool is required (sha256sum or shasum).' >&2
  exit 1
fi

umask 077
temporary=$(mktemp -d)
pending_binary=
pending_licenses=
cleanup() {
  rm -rf "$temporary"
  [ -z "$pending_binary" ] || rm -f "$pending_binary"
  [ -z "$pending_licenses" ] || rm -rf "$pending_licenses"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
archive="chik-$version-$platform-$cpu.tar.gz"
curl -q -fL --proto '=https' --proto-redir '=https' -o "$temporary/checksums.txt" "$base/checksums.txt"
curl -q -fL --proto '=https' --proto-redir '=https' -o "$temporary/$archive" "$base/$archive"
checksum_failure() {
  echo 'Checksum verification failed; nothing was installed.' >&2
  exit 1
}
# A download missing its final LF is not accepted as a complete manifest.
[ -z "$(tail -c 1 "$temporary/checksums.txt")" ] || checksum_failure
if ! expected=$(LC_ALL=C awk -v version="$version" -v selected="$archive" '
  BEGIN {
    names["install.sh"]=1
    names["chik-" version "-darwin-arm64.tar.gz"]=1
    names["chik-" version "-darwin-amd64.tar.gz"]=1
    names["chik-" version "-linux-arm64.tar.gz"]=1
    names["chik-" version "-linux-amd64.tar.gz"]=1
  }
  {
    hash=substr($0,1,64); name=substr($0,67)
    if (length(hash)!=64 || hash !~ /^[0-9a-f]+$/ || substr($0,65,2)!="  " || !(name in names) || seen[name]++) bad=1
    if (name==selected) result=hash
  }
  END { if (bad || NR!=5 || result=="") exit 1; print result }
' "$temporary/checksums.txt"); then
  checksum_failure
fi
[ -s "$temporary/$archive" ] || checksum_failure
[ "$(digest "$temporary/$archive")" = "$expected" ] || checksum_failure

tar -tzf "$temporary/$archive" > "$temporary/paths"
tar -tvzf "$temporary/$archive" > "$temporary/types"
if ! LC_ALL=C awk '
  BEGIN { required["chik"]=1; required["LICENSE"]=1; required["LICENSES/Apache-2.0.txt"]=1; required["THIRD_PARTY_NOTICES.txt"]=1 }
  { if ($0=="LICENSES/" && !directory++) next; if (!($0 in required) || seen[$0]++) bad=1 }
  END { for (name in required) if (!seen[name]) bad=1; exit bad }
' "$temporary/paths" || ! LC_ALL=C awk '
  substr($0,1,1)!="-" && substr($0,1,1)!="d" { bad=1 }
  END { exit bad }
' "$temporary/types"; then
  echo 'Unsafe release archive; nothing was installed.' >&2
  exit 1
fi
mkdir "$temporary/unpacked"
tar -xzf "$temporary/$archive" --no-same-owner -C "$temporary/unpacked"
[ -f "$temporary/unpacked/chik" ] && [ -x "$temporary/unpacked/chik" ] && [ ! -L "$temporary/unpacked/chik" ]

licenses_root="$install_dir/chik-licenses"
licenses="$licenses_root/$version"
[ ! -L "$licenses_root" ] && [ ! -L "$licenses" ] || { echo 'License directory must not be a symlink.' >&2; exit 1; }
mkdir -p "$licenses_root"
if [ -e "$licenses" ]; then
  [ -d "$licenses" ] && [ ! -L "$licenses/LICENSES" ]
  for file in LICENSE LICENSES/Apache-2.0.txt THIRD_PARTY_NOTICES.txt; do
    if [ ! -f "$licenses/$file" ] || [ -L "$licenses/$file" ] || ! cmp -s "$temporary/unpacked/$file" "$licenses/$file"; then
      echo 'Installed license files differ; nothing was installed.' >&2
      exit 1
    fi
  done
else
  pending_licenses=$(mktemp -d "$licenses_root/.pending.XXXXXX")
  mkdir "$pending_licenses/LICENSES"
  for file in LICENSE LICENSES/Apache-2.0.txt THIRD_PARTY_NOTICES.txt; do
    cp "$temporary/unpacked/$file" "$pending_licenses/$file"
    chmod 0644 "$pending_licenses/$file"
  done
  chmod 0755 "$pending_licenses" "$pending_licenses/LICENSES"
fi
pending_binary=$(mktemp "$install_dir/.chik.XXXXXX")
cp "$temporary/unpacked/chik" "$pending_binary"
chmod 0755 "$pending_binary"
if [ -n "$pending_licenses" ]; then
  mv "$pending_licenses" "$licenses"
  pending_licenses=
fi
[ ! -L "$target" ] && { [ ! -e "$target" ] || [ -f "$target" ]; }
mv -f "$pending_binary" "$target"
pending_binary=
echo "Installed chik $version to $target."
case ":${PATH:-}:" in *":$install_dir:"*) ;; *) echo "Add $install_dir to your PATH." ;; esac
