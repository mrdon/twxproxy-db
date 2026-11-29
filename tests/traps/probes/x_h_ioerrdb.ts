# x_h_ioerrdb.ts: hand-written; loaded by h_ioerrdb.ts (a sector parameter, reported through a global)
setVar $d "started"
saveGlobal $d
getSectorParameter 7 "IOERR0" $d
saveGlobal $d
halt
