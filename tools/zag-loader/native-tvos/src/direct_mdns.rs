//! Windows direct-query DNS-SD fallback. No port 5353 bind or multicast listener.
//! Advertisements are hints only: callers must authenticate the selected peer.
use std::{collections::BTreeSet, io, net::{Ipv4Addr, UdpSocket}, time::{Duration, Instant}};
#[cfg(windows)]
use std::os::windows::io::AsRawSocket;

type Name = Vec<Vec<u8>>;
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Data { Ptr(Name), Srv(u16, Name), Txt(Vec<u8>), A(Ipv4Addr) }
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
struct Record { owner: Name, data: Data }
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Resolved { pub instance: String, pub host: String, pub port: u16, pub txt: Vec<u8>, pub address: Ipv4Addr, pub interface: u32 }
#[derive(Clone, Copy)]
struct Interface { ip: Ipv4Addr, mask: Ipv4Addr, index: u32 }
impl Interface {
    fn accepts(self, ip: Ipv4Addr) -> bool {
        let mask=u32::from(self.mask); let host=u32::from(ip); let base=u32::from(self.ip)&mask;
        ip.is_private() && ip != self.ip && host&mask == base && host != base && host != (base|!mask)
    }
}
fn eq(a: &Name,b: &Name)->bool { a.len()==b.len() && a.iter().zip(b).all(|(a,b)| a.eq_ignore_ascii_case(b)) }
fn suffix(a: &Name,b: &Name)->bool { a.len()>b.len() && a[a.len()-b.len()..].iter().zip(b).all(|(a,b)|a.eq_ignore_ascii_case(b)) }
fn named(s: &str)->Name { s.trim_end_matches('.').split('.').map(|p|p.as_bytes().to_vec()).collect() }
fn printable(n: &Name)->Option<String> {
    let s=n.iter().map(|p|std::str::from_utf8(p)).collect::<Result<Vec<_>,_>>().ok()?.join(".");
    (!s.is_empty() && s.len()<=255 && !s.chars().any(char::is_control)).then_some(s)
}
fn word(buf: &[u8],at: usize)->Option<u16> { Some(u16::from_be_bytes(buf.get(at..at+2)?.try_into().ok()?)) }
fn name(buf: &[u8],start:usize)->Option<(Name,usize)> {
    let mut pos=start; let mut end=None; let mut labels=Vec::new(); let mut seen=BTreeSet::new(); let mut total=0;
    for _ in 0..128 {
        if !seen.insert(pos) { return None; }
        let len=*buf.get(pos)? as usize; pos+=1;
        if len==0 { return Some((labels,end.unwrap_or(pos))); }
        if len&0xc0==0xc0 {
            let next=*buf.get(pos)? as usize;
            if end.is_none(){end=Some(pos+1);}
            pos=((len&63)<<8)|next;
        } else if len<=63 {
            total+=len+1; if total>254{return None;}
            labels.push(buf.get(pos..pos+len)?.to_vec()); pos+=len;
        } else {return None;}
    }
    None
}
fn parse(buf:&[u8])->Option<Vec<Record>> {
    if buf.len()<12 || word(buf,2)?&0x8000==0 || word(buf,2)?&0x780f!=0{return None;}
    let q=word(buf,4)? as usize; let n=word(buf,6)? as usize+word(buf,8)? as usize+word(buf,10)? as usize;
    if q+n>512{return None;}
    let mut pos=12; let mut rows=Vec::new();
    for _ in 0..q { let (_,end)=name(buf,pos)?; pos=end+4; if pos>buf.len(){return None;} }
    for _ in 0..n {
        let (owner,end)=name(buf,pos)?; pos=end;
        let typ=word(buf,pos)?; let class=word(buf,pos+2)?; let ttl=u32::from_be_bytes(buf.get(pos+4..pos+8)?.try_into().ok()?);
        let len=word(buf,pos+8)? as usize; pos+=10;
        let raw=buf.get(pos..pos+len)?; let end=pos+len;
        if ttl!=0 && class&0x7fff==1 {
            let data=match typ {
                12 => { let (v,stop)=name(buf,pos)?; if stop!=end{return None;} Some(Data::Ptr(v)) },
                33 if len>=7 => { let port=word(buf,pos+4)?; let (v,stop)=name(buf,pos+6)?; if stop!=end{return None;} if port>0{Some(Data::Srv(port,v))}else{None} },
                16 if len<=4096 => { let mut off=0; while off<raw.len(){off+=1+raw[off] as usize;if off>raw.len(){return None;}} Some(Data::Txt(raw.to_vec())) },
                1 if len==4 => Some(Data::A(Ipv4Addr::new(raw[0],raw[1],raw[2],raw[3]))),
                _=>None,
            };
            if let Some(data)=data{rows.push(Record{owner,data});}
        }
        pos=end;
    }
    Some(rows)
}
fn query(n:&Name,typ:u16)->Option<Vec<u8>> {
    let mut out=vec![0,0,0,0,0,1,0,0,0,0,0,0];
    for label in n { if label.is_empty()||label.len()>63{return None;}out.push(label.len() as u8);out.extend(label); }
    if out.len()>266{return None;}
    out.push(0);out.extend(typ.to_be_bytes());out.extend(0x8001u16.to_be_bytes());Some(out)
}
fn instances(rows:&BTreeSet<Record>,service:&Name)->BTreeSet<Name>{
    rows.iter().filter_map(|r|match &r.data {Data::Ptr(v) if eq(&r.owner,service)&&suffix(v,service)=>Some(v.clone()),_=>None}).take(64).collect()
}
fn hosts(rows:&BTreeSet<Record>,inst:&BTreeSet<Name>)->BTreeSet<Name>{
    rows.iter().filter_map(|r|match &r.data{Data::Srv(_,host) if inst.iter().any(|n|eq(n,&r.owner))&&suffix(host,&named("local"))=>Some(host.clone()),_=>None}).take(64).collect()
}
fn resolve(rows:&BTreeSet<Record>,service:&Name,interface:Interface, sources:&[(Name,Ipv4Addr)])->Vec<Resolved>{
    let mut out=Vec::new();
    for instance in instances(rows,service){
        let Some(label)=printable(&instance[..instance.len()-service.len()].to_vec()) else{continue};
        let txts: Vec<_>=rows.iter().filter_map(|r|match &r.data{Data::Txt(v) if eq(&r.owner,&instance)=>Some(v.clone()),_=>None}).take(8).collect();
        // Preserve repeated authTag entries inside each TXT record. Keep conflicting
        // SRV/TXT answers separate for the caller's ambiguity checks.
        let txts=if txts.is_empty(){vec![Vec::new()]}else{txts};
        let before=out.len();
        for r in rows.iter().filter(|r|eq(&r.owner,&instance)){
            let Data::Srv(port,host)=&r.data else{continue};
            if !suffix(host,&named("local")){continue;}
            let Some(hostname)=printable(host) else{continue};
            let mut ips:BTreeSet<_>=rows.iter().filter_map(|r|match &r.data{Data::A(ip) if eq(&r.owner,host)&&interface.accepts(*ip)=>Some(*ip),_=>None}).collect();
            // Only use the sender of the actual SRV response as fallback, not
            // the sender of an unrelated PTR or a different advertised device.
            if ips.is_empty(){ips.extend(sources.iter().filter(|(n,ip)|eq(n,&instance)&&interface.accepts(*ip)).map(|(_,ip)|*ip));}
            for ip in ips.into_iter().take(16){for txt in &txts{
                let result=Resolved{instance:label.clone(),host:format!("{hostname}."),port:*port,txt:txt.clone(),address:ip,interface:interface.index};
                if !out.contains(&result){out.push(result);if out.len()>=128{return out;}}
            }}
        }
        // Mobile Lockdown uses fixed port 62078; a PTR reply can identify a
        // candidate even when SRV resolution is incomplete. Never use this
        // shortcut for Apple TV, whose pairing port is dynamically assigned.
        if out.len()==before && eq(service,&named("_apple-mobdev2._tcp.local")) {
            for (_,ip) in sources.iter().filter(|(n,ip)|eq(n,&instance)&&interface.accepts(*ip)).take(16){for txt in &txts{
                let result=Resolved{instance:label.clone(),host:String::new(),port:62078,txt:txt.clone(),address:*ip,interface:interface.index};
                if !out.contains(&result){out.push(result);if out.len()>=128{return out;}}
            }}
        }
    }
    out
}
#[cfg(windows)]
#[link(name="iphlpapi")]
unsafe extern "system" { fn GetIpAddrTable(table:*mut u32,size:*mut u32,sort:i32)->u32; }
#[cfg(windows)]
#[link(name="ws2_32")]
unsafe extern "system" { fn setsockopt(s:usize,level:i32,opt:i32,value:*const u8,len:i32)->i32; }
#[cfg(windows)]
fn interfaces()->io::Result<Vec<Interface>>{
    let mut size=0u32;
    let result=unsafe{GetIpAddrTable(std::ptr::null_mut(),&mut size,0)};
    if result!=122 || !(4..=1_048_576).contains(&size){return Err(io::Error::other("IPv4 interface table unavailable"));}
    let mut table=vec![0u32;(size as usize+3)/4];
    let result=unsafe{GetIpAddrTable(table.as_mut_ptr(),&mut size,0)};
    if result!=0{return Err(io::Error::other("IPv4 interface table changed"));}
    let count=table[0] as usize;
    if count>(table.len()-1)/6 || 4+count*24>size as usize{return Err(io::Error::other("Invalid IPv4 interface table"));}
    let mut out=Vec::new();
    for row in table[1..1+count*6].chunks_exact(6){
        let ip=Ipv4Addr::from(row[0].to_ne_bytes()); let mask=Ipv4Addr::from(row[2].to_ne_bytes());
        let m=u32::from(mask); let prefix=m.count_ones();
        if ip.is_private() && row[1]>0 && (8..=30).contains(&prefix) && m==u32::MAX<<(32-prefix) && !out.iter().any(|i:&Interface|i.ip==ip){out.push(Interface{ip,mask,index:row[1]});}
    }
    out.truncate(8);Ok(out)
}
#[cfg(windows)]
fn browse_interface(interface:Interface,service:&Name,window:Duration)->io::Result<Vec<Resolved>>{
    let sock=UdpSocket::bind((interface.ip,0))?;
    let ip=interface.ip.octets();
    // IPPROTO_IP=0, IP_MULTICAST_IF=9 on Winsock, in_addr in network byte order.
    if unsafe{setsockopt(sock.as_raw_socket() as usize,0,9,ip.as_ptr(),4)}!=0{return Err(io::Error::last_os_error());}
    sock.set_multicast_ttl_v4(255)?;
    let send=|name:&Name,kind|->io::Result<()>{if let Some(q)=query(name,kind){sock.send_to(&q,(Ipv4Addr::new(224,0,0,251),5353))?;}Ok(())};
    send(service,12)?;
    let deadline=Instant::now()+window; let mut repeated=false;
    let mut rows=BTreeSet::new();let mut sources=Vec::new();let mut asked=BTreeSet::new();let mut buf=vec![0u8;65535];
    for _ in 0..256{
        let left=deadline.saturating_duration_since(Instant::now());if left.is_zero(){break;}
        sock.set_read_timeout(Some(left.min(Duration::from_millis(350))))?;
        match sock.recv_from(&mut buf){
            Ok((size,peer))=>{
                let std::net::IpAddr::V4(ip)=peer.ip() else{continue};
                if !interface.accepts(ip){continue;}
                let Some(packet)=parse(&buf[..size]) else{continue};
                for r in packet{
                    if rows.len()>=2048{break;}
                    if sources.len()<512 {
                        match &r.data {
                            Data::Srv(..)=>sources.push((r.owner.clone(),ip)),
                            Data::Ptr(n) if eq(service,&named("_apple-mobdev2._tcp.local"))&&eq(&r.owner,service)&&suffix(n,service)=>sources.push((n.clone(),ip)),
                            _=>{},
                        }
                    }
                    rows.insert(r);
                }
                for (n,k) in instances(&rows,service).into_iter().flat_map(|n|[(n.clone(),33),(n,16)]).chain(hosts(&rows,&instances(&rows,service)).into_iter().map(|n|(n,1))){
                    if asked.len()>=128{break;}if asked.insert((n.clone(),k)){let _=send(&n,k);}
                }
            },
            Err(e) if matches!(e.kind(),io::ErrorKind::TimedOut|io::ErrorKind::WouldBlock)=>{
                if !repeated {let _=send(service,12);repeated=true;}
            },
            Err(e)=>return Err(e),
        }
    }
    Ok(resolve(&rows,service,interface,&sources))
}
#[cfg(windows)]
pub fn browse(service:&str,window:Duration)->io::Result<Vec<Resolved>>{
    let interfaces=interfaces()?;let service=named(service);
    std::thread::scope(|scope|{
        let workers:Vec<_>=interfaces.into_iter().map(|i|{let n=&service;scope.spawn(move||browse_interface(i,n,window))}).collect();
        let mut out=Vec::new();let mut ok=false;
        for w in workers{if let Ok(Ok(rows))=w.join(){ok=true;for row in rows{if out.len()<128&&!out.contains(&row){out.push(row);}}}}
        if ok{Ok(out)}else{Err(io::Error::other("Direct mDNS query unavailable on active IPv4 interfaces"))}
    })
}
pub fn txt_values(raw:&[u8],key:&str)->Vec<Vec<u8>>{
    let mut offset=0;let mut out=Vec::new();
    while offset<raw.len(){let len=raw[offset] as usize;offset+=1;let Some(item)=raw.get(offset..offset+len) else{break};offset+=len;
        if let Some(i)=item.iter().position(|b|*b==b'='){if item[..i].eq_ignore_ascii_case(key.as_bytes()){out.push(item[i+1..].to_vec());}}
    }
    out
}
#[cfg(test)]
mod tests{
    use super::*;
    #[test] fn direct_query_and_pointer_bounds(){
        let q=query(&named("_apple-mobdev2._tcp.local"),12).unwrap();assert_eq!(&q[q.len()-4..], &[0,12,128,1]);
        assert!(name(&[0xc0,0],0).is_none());assert!(parse(&[0;12]).is_none());
        assert_eq!(name(&[1,b'a',0,0xc0,0],3).unwrap(),(named("a"),5));
    }
    #[test] fn resolve_dynamic_srv_and_duplicate_tags(){
        let service=named("_apple-mobdev2._tcp.local");let instance=named("Phone._apple-mobdev2._tcp.local");let host=named("phone.local");let ip=Ipv4Addr::new(192,168,50,26);
        let int=Interface{ip:Ipv4Addr::new(192,168,50,10),mask:Ipv4Addr::new(255,255,255,0),index:12};
        let txt=b"\x09authTag=a\x09authTag=b".to_vec();
        let rows=[Record{owner:service.clone(),data:Data::Ptr(instance.clone())},Record{owner:instance.clone(),data:Data::Srv(32498,host.clone())},Record{owner:instance,data:Data::Txt(txt.clone())},Record{owner:host,data:Data::A(ip)}].into_iter().collect();
        let resolved=resolve(&rows,&service,int,&[]);assert_eq!(resolved.len(),1);assert_eq!(resolved[0].address,ip);assert_eq!(resolved[0].port,32498);assert_eq!(resolved[0].txt,txt);assert_eq!(txt_values(&txt,"authTag"),vec![b"a".to_vec(),b"b".to_vec()]);
        assert!(!int.accepts(Ipv4Addr::new(192,168,51,26)));
    }
}
