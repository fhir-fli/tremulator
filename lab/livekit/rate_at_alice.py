import subprocess,sys,re,collections
# kbit/s per 10 s window of IP+UDP bytes arriving at Alice (before her shaper), split by direction
for d in sys.argv[1:]:
    out=subprocess.run(['tcpdump','-nn','-tt','-r',f'{d}/g2c-alice_media.pcap'],capture_output=True,text=True).stdout
    ip=None
    rows=[]
    for l in out.splitlines():
        m=re.match(r'(\d+\.\d+) IP (\S+)\.\d+ > (\S+)\.\d+: UDP, length (\d+)',l)
        if m: rows.append((float(m[1]),m[2],m[3],int(m[4])))
    # Alice's ip = most common dst among packets whose src is not it... pick ip that appears as both; use most frequent src
    both=collections.Counter()
    for r in rows: both[r[1]]+=1; both[r[2]]+=1
    alice=both.most_common(1)[0][0]  # in every packet on her own eth0
    t0=rows[0][0]
    win=collections.Counter(); up=collections.Counter()
    for t,s,dd,n in rows:
        if dd==alice: win[int((t-t0)//10)]+=n+28
        else: up[int((t-t0)//10)]+=n+28
    print(d,alice,'IN',' '.join(f'{int(win[k]*8/10/1000)}' for k in range(max(win)+1)),flush=True)
    print(d,alice,'OUT',' '.join(f'{int(up[k]*8/10/1000)}' for k in range(max(up)+1)),flush=True)
