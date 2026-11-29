# bad_h_ioerr.ts: hand-written; loaded by h_ioerr.ts. Includes a .inc that does not exist (not named
# x_*: run_probes.sh would stop on its compile error)
setVar $ran 1
saveGlobal $ran
include "h_ioerr-nothere.inc"
halt
