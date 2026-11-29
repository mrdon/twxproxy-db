# rp_menudata: replay-test helper (not a shipped script).
# Waits 4 seconds, then asks the server for a sector display. Used to get server data arriving
# while the user has the proxy menu open: the proxy then re-wraps every server read.
setDelayTrigger fire :fire 4000
pause
:fire
send "d"
halt
