import sys,struct,collections
res=collections.Counter()
for p in sys.argv[1:]:
    b=open(p,'rb').read()
    ver,=struct.unpack_from('<H',b,12); ds,cs=struct.unpack_from('<ii',b,16)
    off=24+ds+cs
    if off>=len(b): res[(ver,'bad')]+=1; continue
    t=b[off]; 
    if t==0: res[(ver,'noparams')]+=1; continue
    ln,=struct.unpack_from('<i',b,off+1); s=bytes(c^113 for c in b[off+5:off+5+ln])
    utf16 = ln>=4 and s[1::2].count(0)>len(s)//4
    res[(ver,'utf16' if utf16 else 'ansi')]+=1
    if 0: print(p,ver,ds,cs,ln,s[:40])
print(res)
