#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build.noindex
xcrun swiftc -D TESTING -module-cache-path "$PWD/build.noindex/modules" lid-lock.swift -o build.noindex/test
build.noindex/test --self-test
./lid-lock --help
if ./lid-lock --invalid 2>/dev/null; then exit 1; else test "$?" = 64; fi
