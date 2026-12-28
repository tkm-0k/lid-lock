#!/bin/sh
set -eu
cd "$(dirname "$0")"
case "$*" in --install|"") ;; *) echo 'Usage: ./build.sh [--install]' >&2; exit 2;; esac
if [ -f ../app-install/swift-cache.sh ]; then . ../app-install/swift-cache.sh; fi
mkdir -p build.noindex
xcrun swiftc -O -module-cache-path "${cache:-$PWD/build.noindex/modules}" lid-lock.swift -o build.noindex/lid-lock
mv build.noindex/lid-lock ./lid-lock
if [ "$#" -gt 0 ]; then ./lid-lock --test && ./lid-lock --install; fi
