# x_h_ioerr.ts: hand-written; loaded by h_ioerr.ts (RAN: report that it ran; GSV: getScriptVersion,
# which is I/O-checked: a pending error stops the script)
setVar $xid TWXPARAM[1]
if ($xid = "RAN")
  setVar $ran 1
  saveGlobal $ran
end
if ($xid = "GSV")
  setVar $ran 2
  saveGlobal $ran
  getScriptVersion "ioerr_gsv.txt" $v
  setVar $ran 3
  saveGlobal $ran
end
halt
