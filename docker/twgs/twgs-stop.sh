#!/bin/bash
# Stop twgs.exe and the whole Wine session, waiting for files to be released.
rm -f /tmp/twgs.ready
wineserver -k 2>/dev/null || true
wineserver -w 2>/dev/null || true
exit 0
