#!/bin/zsh
# Compiles the module as Embedded Swift with strict memory safety and warnings as errors, and checks that it never says `unsafe`.
# Usage: Tools/audit.sh [path to swiftc]      (after `swift build`, which fetches swift-simd)
set -e
root=${0:A:h:h}
swiftc=${1:-swiftc}
simd=$root/.build/checkouts/swift-simd/Sources
out=$(mktemp -d)
trap "rm -rf '$out'" EXIT
export SDKROOT=${SDKROOT:-$(xcrun --show-sdk-path)}
for module in SIMDKit JSON; do
    [[ $module = SIMDKit ]] && folder=$simd/SIMDKit || folder=$root/Sources/JSON
    $swiftc -O -wmo -parse-as-library -swift-version 6 -enable-experimental-feature Embedded -enable-experimental-feature Lifetimes \
        -enable-upcoming-feature InternalImportsByDefault -enable-upcoming-feature NonisolatedNonsendingByDefault -strict-memory-safety -warnings-as-errors \
        -I $out -I $simd/CMatrix -module-name $module -emit-module -emit-module-path $out/$module.swiftmodule -emit-object -o $out/$module.o $folder/*.swift
done
print "JSON: ok ($(stat -f %z $out/JSON.o) bytes)"
if sed 's,//.*,,' $root/Sources/JSON/*.swift | grep -nE '(^|[^a-zA-Z])(unsafe|@safe|@unchecked)([^a-zA-Z]|$)|Unsafe[A-Z][a-zA-Z]*Pointer'; then
    print "contains unsafe code"; exit 1
fi
