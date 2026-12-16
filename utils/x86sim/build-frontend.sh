#!/bin/bash
# x86Sim's swift-frontend: this branch's compiler (a swift.org release plus x86Sim's commits on top of its tag), built
# for Linux x86_64. Only swift-frontend and what it links are built (LLVM and clang libraries, cmark, swift-syntax); it
# runs with the stock swift.org toolchain of the same release beside it (x86Sim's `x86sim dev setup` installs both).
#   utils/x86sim/build-frontend.sh OUT   writes OUT/swift-frontend, OUT/VERSION, OUT/LICENSE
#   WORK   where the other repositories and the build trees go (default: the directory this checkout is in, as
#          build-script expects: llvm-project, cmark, ... beside swift; about 15 GB)
#   JOBS   parallel compile jobs (default nproc); link jobs: 1 (an LLVM link takes GBs)
#   BUILD  the release's x86Sim build number (default 1): VERSION is `swift-<v>-RELEASE x86sim<BUILD>`
# Needs: git, cmake, ninja, clang, lld, python3 and swift.org's toolchain of the same release on PATH (the Swift parts of
# the compiler are built with it).
set -euo pipefail
SWIFT=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$(mkdir -p "$1" && cd "$1" && pwd)
WORK=${WORK:-$(dirname "$SWIFT")}
JOBS=${JOBS:-$(nproc)}
# the swift.org release this branch is on (its tag; the other repositories are cloned at the same tag)
TAG=$(cat "$SWIFT/utils/x86sim/RELEASE")
case $TAG in swift-*-RELEASE) ;; *) echo "build-frontend: utils/x86sim/RELEASE names no release ($TAG)" >&2; exit 1 ;; esac
for t in git cmake ninja clang clang++ ld.lld python3 swiftc; do
	command -v "$t" >/dev/null || { echo "build-frontend: $t is needed" >&2; exit 1; }
done
TC=$(dirname "$(readlink -f "$(command -v swiftc)")")
export PATH=$TC:$PATH
case "$(swiftc --version 2>&1 | head -1)" in *"($TAG)"*) ;; *) echo "build-frontend: the swiftc on PATH must be $TAG" >&2; exit 1 ;; esac
t0=$(date +%s)
step() { echo "== $1 ($(( $(date +%s) - t0 )) s)"; }

# update-checkout's scheme for the tag names these repositories at the same tag; build-script wants them beside swift
step "sources ($TAG)"
mkdir -p "$WORK"
[ "$(readlink -f "$WORK/swift")" = "$SWIFT" ] || ln -sfn "$SWIFT" "$WORK/swift"
export SWIFT_SOURCE_ROOT=$WORK
for r in llvm-project swift-syntax swift-experimental-string-processing swift-corelibs-libdispatch cmark:swift-cmark; do
	d=${r%%:*} n=${r#*:}
	[ "$(git -C "$WORK/$d" describe --tags --exact-match 2>/dev/null)" = "$TAG" ] && continue
	rm -rf "$WORK/$d"
	git clone -q -c advice.detachedHead=false --depth 1 --branch "$TAG" "https://github.com/swiftlang/$n.git" "$WORK/$d"
done

# build-script configures LLVM (clang, the targets an iOS / macOS / Linux compiler needs, no tests) and Swift (its Swift
# parts with the host swiftc; no runtime, no tests) as swift.org's Linux release does. That includes no zstd, whatever
# this machine has: the frontend compresses the diagnostics it caches with zstd when LLVM has it, and the toolchain's
# lib_InternalSwiftScan.so, which Swift Build replays cached compile jobs through, reads them with zlib only
B=$WORK/build/fe
step "configure"
(cd "$WORK" && swift/utils/build-script --skip-build --release --no-assertions --build-subdir=fe \
	--llvm-targets-to-build "X86;ARM;AArch64" --bootstrapping=hosttools --skip-early-swift-driver \
	--skip-build-benchmarks --swift-include-tests=0 --llvm-include-tests=0 \
	--use-linker=lld --jobs "$JOBS" \
	--llvm-cmake-options=-DLLVM_PARALLEL_LINK_JOBS=1 --llvm-cmake-options=-DLLVM_ENABLE_ZSTD=OFF \
	--swift-cmake-options=-DSWIFT_PARALLEL_LINK_JOBS=1) \
	> "$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log"; exit 1; }
SB=$B/swift-linux-x86_64
# only what swift-frontend links from the LLVM and cmark trees
step "LLVM and cmark libraries"
for d in llvm cmark; do
	deps=$(ninja -C "$SB" -t inputs swift-frontend | grep "^$B/$d-linux-x86_64/" | sed "s|^$B/$d-linux-x86_64/||" || true)
	[ -z "$deps" ] || ninja -C "$B/$d-linux-x86_64" -j"$JOBS" $deps > "$WORK/$d.log" 2>&1 \
		|| { grep -E 'FAILED|error:' "$WORK/$d.log" | head -30; tail -20 "$WORK/$d.log"; exit 1; }
done
step "swift-frontend"
ninja -C "$SB" -j"$JOBS" swift-frontend > "$WORK/swift.log" 2>&1 \
	|| { grep -E 'FAILED|error:' "$WORK/swift.log" | head -30; tail -20 "$WORK/swift.log"; exit 1; }
cp "$SB/bin/swift-frontend" "$OUT/swift-frontend"
strip --strip-debug "$OUT/swift-frontend"
cp "$SWIFT/LICENSE.txt" "$OUT/LICENSE"
echo "$TAG x86sim${BUILD:-1}" > "$OUT/VERSION"
step "done: $OUT ($(cat "$OUT/VERSION"))"
