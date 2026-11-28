#!/bin/sh
# Wrapper so lazbuild works for any UID: primary config path goes to a
# writable location (override with LAZ_PCP).
LAZ_PCP="${LAZ_PCP:-/tmp/lazarus-config}"
mkdir -p "$LAZ_PCP" 2>/dev/null
exec /usr/share/lazarus/4.8.0/lazbuild --pcp="$LAZ_PCP" "$@"
