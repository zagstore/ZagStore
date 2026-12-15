"""Bounded, interface-scoped Apple Bonjour candidate discovery.
Returns candidate IPs only; all trust comes from the native pinned pairing check.
No network scan, pairing export or credential material is performed here.
"""
import concurrent.futures, ipaddress, json, socket, struct, sys, time
SERVICE=b'_apple-mobdev2._tcp.local'

def name(data,offset):
    labels=[]; end=None; seen=set()
    for _ in range(128):
        if offset>=len(data) or offset in seen: raise ValueError('name')
        seen.add(offset); n=data[offset]; offset+=1
        if n==0: return b'.'.join(labels).lower(), end if end is not None else offset
        if n&0xc0==0xc0:
            if offset>=len(data): raise ValueError('ptr')
            if end is None: end=offset+1
            offset=((n&63)<<8)|data[offset]
        elif n<=63 and offset+n<=len(data): labels.append(data[offset:offset+n]); offset+=n
        else: raise ValueError('label')
    raise ValueError('long name')

def records(data):
    _,flags,qd,an,ns,ar=struct.unpack_from('!6H',data)
    if not flags&0x8000 or qd+an+ns+ar>512: return []
    off=12; found=[]
    for _ in range(qd): _,off=name(data,off); off+=4
    for _ in range(an+ns+ar):
        owner,off=name(data,off)
        kind,cls,ttl,length=struct.unpack_from('!HHIH',data,off); off+=10
        end=off+length
        if end>len(data): raise ValueError('record')
        if ttl and cls&0x7fff==1:
            if kind==12:
                target,stop=name(data,off)
                if stop<=end: found.append((owner,kind,target))
            elif kind==33 and length>=7:
                _,_,port=struct.unpack_from('!3H',data,off)
                target,stop=name(data,off+6)
                if stop<=end: found.append((owner,kind,(port,target)))
            elif kind==1 and length==4: found.append((owner,kind,socket.inet_ntoa(data[off:end])))
        off=end
    return found

def query(sock,n,k):
    labels=n.split(b'.')
    if any(not 1<=len(p)<=63 for p in labels): return
    q=b''.join(bytes([len(p)])+p for p in labels)+b'\0'
    sock.sendto(struct.pack('!6H',0,0,1,0,0,0)+q+struct.pack('!HH',k,0x8001),('224.0.0.251',5353))

def local(ip,interface):
    v=ipaddress.IPv4Address(ip)
    return v in interface.network and v not in (interface.ip,interface.network.network_address,interface.network.broadcast_address) and any(v in net for net in PRIVATE)
PRIVATE=tuple(map(ipaddress.IPv4Network,('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')))

def candidates(interface, packets):
    all_rows=set(r for rows,_ in packets for r in rows)
    instances={v for o,k,v in all_rows if o==SERVICE and k==12 and v.endswith(b'.'+SERVICE)}
    hosts={v[1] for o,k,v in all_rows if k==33 and o in instances and v[1].endswith(b'.local') and 0<v[0]<=65535}
    # Include source address only for a response carrying an actual service
    # PTR or SRV; never treat unrelated mDNS traffic as a device candidate.
    ips={v for o,k,v in all_rows if k==1 and o in hosts}
    for rows,peer in packets:
        if any((o==SERVICE and k==12 and v in instances) or (k==33 and o in instances and v[1] in hosts) for o,k,v in rows):
            ips.add(peer)
    return sorted(ip for ip in ips if local(ip,interface))[:8]

def browse(interface):
    packets=[]; found=set(); asked={(SERVICE,12)}
    try:
        with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as s:
            s.bind((str(interface.ip),0))
            s.setsockopt(socket.IPPROTO_IP,socket.IP_MULTICAST_IF,socket.inet_aton(str(interface.ip)))
            s.setsockopt(socket.IPPROTO_IP,socket.IP_MULTICAST_TTL,255)
            query(s,SERVICE,12)
            deadline=time.monotonic()+3.0
            for _ in range(128):
                left=deadline-time.monotonic()
                if left<=0: break
                s.settimeout(left)
                try: data,peer=s.recvfrom(65535)
                except socket.timeout: break
                if not local(peer[0],interface): continue
                try: rows=records(data)
                except (ValueError,struct.error): continue
                packets.append((rows,peer[0])); found.update(rows)
                instances={v for o,k,v in found if o==SERVICE and k==12 and v.endswith(b'.'+SERVICE)}
                hosts={v[1] for o,k,v in found if k==33 and o in instances and v[1].endswith(b'.local')}
                for n,k in [(n,33) for n in sorted(instances)[:8]]+[(n,1) for n in sorted(hosts)[:8]]:
                    if (n,k) not in asked and len(asked)<17: query(s,n,k); asked.add((n,k))
    except OSError: pass
    return candidates(interface,packets)

def main():
    interfaces=[]
    for arg in sys.argv[1:9]:
        try: item=ipaddress.IPv4Interface(arg)
        except ValueError: continue
        if any(item.ip in net for net in PRIVATE): interfaces.append(item)
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        ips=sorted(set(ip for result in pool.map(browse,interfaces) for ip in result))[:8]
    print(json.dumps({'addresses':ips}))
if __name__=='__main__': main()
