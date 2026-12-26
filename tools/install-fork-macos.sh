#!/bin/sh
# tools/install-fork-macos.sh — build this checkout's compiler as a release does (the macOS job of
# .github/workflows/compiler-release.yml: thin LTO, profile-guided, stripped, ad-hoc signed) and
# make it this Mac's default toolchain, next to the official one of the same version.
#
# It lands in ~/.blood/toolchains/v<version>-<commit>. What the fork doesn't change (blood-dev,
# share/, the licenses) is the official toolchain's, which also builds it: install that first with
# `blood toolchain install <version>`. Go back with `blood toolchain default <version>`; `blood update`
# goes back too, to the latest official release.
set -eu
die() { printf 'install-fork-macos: %s\n' "$*" >&2; exit 1; }

cd "$(dirname "$0")/.."
[ "$(uname -sm)" = "Darwin arm64" ] || die "for Macs with Apple silicon"
[ -z "$(git status --porcelain)" ] || die "commit first: the toolchain is named after the commit"
version=$(sed -n 's/^pub const BLOOD_VERSION_M[A-Z]*: u16 = \([0-9]*\)u16$/\1/p; s/^pub const BLOOD_VERSION_PATCH: u16 = \([0-9]*\)u16$/\1/p' compiler/ir/version.blood | paste -sd. -)
case $version in *.*.*) ;; *) die "no version in compiler/ir/version.blood" ;; esac
chains=$HOME/.blood/toolchains
official=$chains/v$version
name=v$version-$(git rev-parse --short=9 HEAD)
[ -x "$official/blood" ] || die "run 'blood toolchain install $version' first"
[ ! -e "$chains/$name" ] || die "$name is already installed"

work=$(mktemp -d "${TMPDIR:-/tmp}/blood-fork.XXXXXX")
ws=$work/ws stage=$work/stage
mkdir "$stage" "$work/raw"
sh tools/stage-bootstrap-ws.sh "$ws"
export BLOOD_CC=/usr/bin/clang BLOOD_STD_STORE=0 BLOOD_TOOLCHAIN=local
unset BLOOD_NO_LTO LLVM_PROFILE_FILE

echo "1/4 build with profiling"
(cd "$ws" && BLOOD_LTO=thin BLOOD_PGO_GENERATE=$work/raw "$official/blood" --db "$work/db" build blood.drive.main -o "$work/gen")
codesign --force --sign - --timestamp=none "$work/gen"
echo "2/4 profile it on its own source"
(cd "$ws" && BLOOD_CALLS=off BLOOD_CACHE_DIR=$work/train LLVM_PROFILE_FILE=$work/raw/blood-%p-%m.profraw "$work/gen" check .)
xcrun llvm-profdata merge -o "$work/profdata" "$work"/raw/*.profraw
echo "3/4 build for good"
(cd "$ws" && BLOOD_LTO=thin BLOOD_PGO_USE=$work/profdata "$official/blood" --db "$work/db" build blood.drive.main -o "$stage/blood")
strip -x "$stage/blood"
codesign --force --sign - --timestamp=none "$stage/blood"
codesign --verify --strict "$stage/blood"
echo "4/4 seal the standard library"
(cd "$ws" && "$stage/blood" build --std-store "$stage/std-store")
[ -s "$stage/std-store/sysroot.k2" ] || die "the standard library wasn't sealed"

for part in blood-dev share LICENSE README.md THIRD-PARTY-NOTICES.md UNICODE-LICENSE.txt; do
    cp -Rp "$official/$part" "$stage/"
done
mv "$stage" "$chains/$name"
ln -sfn "toolchains/$name" "$HOME/.blood/default"
"$HOME/.blood/bin/blood" --version
echo "installed $chains/$name; the build's leftovers are in $work"
