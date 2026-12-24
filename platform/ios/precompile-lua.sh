#!/bin/bash
# Precompile every .lua under $1 to LuaJIT bytecode in place.
#
# iOS' LuaJIT runs interpreter-only (the iOS sandbox forbids W^X), so parsing
# some 600 source files is a large part of a cold launch. Bytecode under the
# same name and path loads without it.
#
# Bytecode only loads in the LuaJIT version that made it, so a host LuaJIT is
# built from the very source the app's was, into build/hostluajit.

set -euo pipefail

if [ $# -lt 1 ] || [ ! -d "$1" ]; then
    echo "usage: $0 <app-asset-dir>" >&2
    exit 1
fi

TARGET_DIR="$(cd "$1" && pwd)"
IOS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${IOS_DIR}/../.." && pwd)"
IOS_BUILD="${REPO_ROOT}/base/build/arm64-apple-ios14.0"
HOST_DIR="${REPO_ROOT}/build/hostluajit"
HOST_LUAJIT="${HOST_DIR}/src/luajit"

lua_version() { strings - "$1" | grep -oE 'LuaJIT 2\.1\.[0-9]+' | head -1; }

APP_VERSION="$(lua_version "${IOS_BUILD}/libs/libluajit.dylib")"
if [ -z "${APP_VERSION}" ]; then
    echo "error: precompile-lua: can't tell the app's LuaJIT version" >&2
    exit 1
fi

if [ ! -x "${HOST_LUAJIT}" ] || [ "$(lua_version "${HOST_LUAJIT}")" != "${APP_VERSION}" ]; then
    echo "[precompile-lua] building a host ${APP_VERSION}"
    rm -rf "${HOST_DIR}"
    mkdir -p "${HOST_DIR}"
    rsync -a --exclude '*.o' --exclude '*.a' --exclude '*.dylib' --exclude '*.so' \
        --exclude '/src/luajit' --exclude '/src/host/minilua' --exclude '/src/host/buildvm' \
        --exclude '/src/host/buildvm_arch.h' --exclude '/src/lj_bcdef.h' --exclude '/src/lj_ffdef.h' \
        --exclude '/src/lj_libdef.h' --exclude '/src/lj_recdef.h' --exclude '/src/lj_folddef.h' \
        --exclude '/src/lj_vm.S' --exclude '/src/jit/vmdef.lua' \
        "${IOS_BUILD}/thirdparty/luajit/source/" "${HOST_DIR}/"
    # Without Xcode's settings, which are for the device.
    env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="${HOME}" \
        MACOSX_DEPLOYMENT_TARGET="$(sw_vers -productVersion | cut -d. -f1).0" \
        make -C "${HOST_DIR}/src" -j"$(sysctl -n hw.ncpu)" luajit >"${HOST_DIR}/build.log" 2>&1 \
        || { tail -20 "${HOST_DIR}/build.log" >&2; echo "error: precompile-lua: no host LuaJIT" >&2; exit 1; }
    if [ "$(lua_version "${HOST_LUAJIT}")" != "${APP_VERSION}" ]; then
        echo "error: precompile-lua: the host LuaJIT isn't ${APP_VERSION}" >&2
        exit 1
    fi
fi

# Left as source: settings that are written back as text, and patches meant to
# be read and edited.
cd "${TARGET_DIR}"
find . -type f -name '*.lua' \
    ! -name 'defaults.lua' ! -name '*.persistent.lua' ! -path '*/userpatch/*' \
    | sed 's|^\./||' | LC_ALL=C sort | "${HOST_LUAJIT}" "${IOS_DIR}/precompile-lua.lua"
