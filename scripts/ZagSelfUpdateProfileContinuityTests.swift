import Foundation
@main struct Tests {
 static func main() throws {
  let team="TEAM123456", bundle="com.example.zag", app="TEAM123456.com.example.zag", group="TEAM123456.shared"
  let now=Date(timeIntervalSince1970: 1000), exp=now.addingTimeInterval(100)
  let tk="com.apple.developer.team-identifier", ak="application-identifier", kg="keychain-access-groups", dk="get-task-allow"
  let actual:[String:Any]=[tk:team,ak:app,kg:[app,group],dk:false]
  func profile(_ pattern:String, _ groups:[String], _ t:String=team, _ e:Date=exp, _ debug:Bool=false) throws -> ZagSelfUpdateProfileContinuity {
   try .init(plist:["TeamIdentifier":[t],"ExpirationDate":e,"Entitlements":[tk:t,ak:pattern,kg:groups,dk:debug]],role:"test")
  }
  let exact=try profile(app,[app,group]), wild=try profile(team+".*",[team+".*"])
  var count=0
  func check(_ name:String,_ shouldPass:Bool,_ original:ZagSelfUpdateProfileContinuity,_ replacement:ZagSelfUpdateProfileContinuity,_ new:[String:Any]=actual) {
   var ok=false; do { try ZagSelfUpdateProfileContinuity.validate(installed:original,replacement:replacement,original:actual,candidate:new,bundleID:bundle,now:now);ok=true } catch {}
   precondition(ok==shouldPass,name);count += 1;print("PASS: \(name)")
  }
  check("minimal profile without display-only or DER fields",true,exact,exact)
  check("wildcard installed to explicit replacement",true,wild,exact)
  check("explicit installed to wildcard replacement",true,exact,wild)
  check("both wildcard profiles",true,wild,wild)
  check("unrelated application identifier",false,exact,try profile(team+".other",[team+".*"]))
  check("different team",false,exact,try profile(app,[team+".*"],"OTHERTEAM1"))
  check("expired replacement",false,exact,try profile(app,[team+".*"],team,now))
  check("profile omits existing shared group",false,exact,try profile(app,[app]))
  var bad=actual;bad[kg]=[app];check("candidate loses keychain group",false,exact,wild,bad)
  bad=actual;bad[ak]=team+".other";check("candidate application identity differs",false,exact,wild,bad)
  bad=actual;bad[tk]="OTHERTEAM1";check("candidate signed by different team",false,exact,wild,bad)
  bad=actual;bad[dk]=true;check("candidate changes debug mode",false,exact,wild,bad)
  check("profile changes debug mode",false,exact,try profile(app,[app,group],team,exp,true))
  precondition(!ZagSelfUpdateProfileContinuity.allows(team+".*","OTHERTEAM1.x"));count+=1
  do { _=try ZagSelfUpdateProfileContinuity(plist:[:],role:"test");fatalError("Accepted missing required fields") } catch {count+=1}
  print("SUCCESS: \(count) self-update structural continuity checks")
 }
}
