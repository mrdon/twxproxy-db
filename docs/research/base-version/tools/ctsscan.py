import sys,struct,collections
sc=collections.Counter(); cm=collections.Counter(); bad=0; files=collections.Counter()
def par(b,i,t,ids):
    if t==1:
        i+=4; n=b[i]; i+=1
        for _ in range(n): t2=b[i]; i=par(b,i+1,t2,ids)
    elif t==2: i+=4
    elif t==3:
        w,=struct.unpack_from('<H',b,i); ids.add(w); i+=2; n=b[i]; i+=1
        for _ in range(n): t2=b[i]; i=par(b,i+1,t2,ids)
    elif t==5: i+=1
    elif t==4: pass
    else: raise ValueError(t)
    return i
want=int(sys.argv[1])
for p in sys.argv[2:]:
    b=open(p,'rb').read(); ver,=struct.unpack_from('<H',b,12)
    if ver!=want: continue
    ds,cs=struct.unpack_from('<ii',b,16); code=b[24+ds:24+ds+cs]; i=0; ids=set(); cids=set()
    try:
        while i<len(code):
            i+=3; c,=struct.unpack_from('<H',code,i); i+=2; cids.add(c)
            while True:
                t=code[i]; i+=1
                if t==0: break
                i=par(code,i,t,ids)
    except Exception as e: bad+=1; continue
    for x in ids: sc[x]+=1
    for x in cids: cm[x]+=1
    files[p.split('/Installer/')[-1].split('/')[0]]+=1
print('ok files',sum(files.values()),'bad',bad)
print('sysconst ids >=108:',sorted((k,v) for k,v in sc.items() if k>=108))
print('max cmd id',max(cm) if cm else None, 'cmd ids>=115:',sorted((k,v) for k,v in cm.items() if k>=115))
