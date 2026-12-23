# The checks of part 2 (DNS): one server, one name, one setting. Run-Checks.ps1 loads this file after dns-world.ps1.

# ==== the way of a name
$r = Get-Dns (New-Dns)
Check 'Q-01' 'the way of a name is followed to its address' ($r.State -eq 'OK' -and ($r.Trail.Way -join ' ') -eq "gas.test $gas gas.traffic.test" -and $r.Trail.Ips[0] -eq '20.1.1.1' -and "$($Findings.State)" -eq 'OK') (& $tell $r)
$s = New-Dns; $s.OneStep = $true; $r = Get-Dns $s
Check 'Q-02' 'the same on a server that gives only one alias at a time' ($r.State -eq 'OK' -and $r.Trail.Way.Count -eq 3) (& $tell $r)
$r = Get-Dns (New-Dns @{ $gas = "NX $zone azureprivatedns.net" })
Check 'Q-03' 'a private zone without the name: the place, the zone and its holder are named' ($r.State -eq 'FAIL' -and $r.Cause -eq 'dns-zone' -and $r.Trail.At -eq $gas -and $r.Why -match "$zone says that it does not exist. It is held by azureprivatedns.net") (& $tell $r)
$s = New-Dns @{ $gas = "NX $zone azureprivatedns.net" }; $s.NoWay = $true; $r = Get-Dns $s
Check 'Q-04' 'the same on a server that says no without the way that led there' ($r.Cause -eq 'dns-zone' -and $r.Trail.At -eq $gas) (& $tell $r)
$s = New-Dns @{ $gas = "NX $zone azureprivatedns.net" }; $s.OneStep = $true; $r = Get-Dns $s
Check 'Q-05' 'the same on a server that gives one alias at a time' ($r.Cause -eq 'dns-zone' -and $r.Trail.At -eq $gas) (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'NX edge.test dc1.corp.test' })
Check 'Q-06' 'a zone of your own DNS server hides a name' ($r.Cause -eq 'dns-zone' -and $r.Why -match 'edge.test.*dc1.corp.test') (& $tell $r)
$r = Get-Dns (New-Dns @{ '*.test' = 'NX . dc1.corp.test' })
Check 'Q-07' 'a DNS server that holds the root zone' ($r.Cause -eq 'dns-zone' -and $r.Why -match 'root zone.*asks nobody') (& $tell $r)
$r = Get-Dns (New-Dns @{ $gas = 'NX azure.com ns1-39.azure-dns.com' })
Check 'Q-08' 'a no in the name of the public zone, while public DNS knows the name' ($r.Cause -eq 'dns-name' -and $r.Why -match 'public zone azure.com.*old one, or a filter') (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'NX' })
Check 'Q-09' 'a no without a zone, as filters say it' ($r.Cause -eq 'dns-name' -and $r.Why -match 'names no zone') (& $tell $r)
$r = Get-Dns (New-Dns @{ $gas = "EMPTY $zone azureprivatedns.net" })
Check 'Q-10' 'the name is in the private zone, but without an address' ($r.Cause -eq 'dns-zone' -and $r.Why -match 'no address for it') (& $tell $r)

# ==== a server that cannot, or does not want to
$r = Get-Dns (New-Dns @{ 'k8s.test' = 'SERVFAIL' }); Check 'Q-11' 'a server that cannot find a name out' ($r.Cause -eq 'dns-fail' -and $r.Why -match 'SERVFAIL') (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'SIGNED A 20.1.1.2' }); Check 'Q-12' 'a server that rejects a signature' ($r.Cause -eq 'dns-fail' -and $r.Why -match 'DNSSEC') (& $tell $r)
$r = Get-Dns (New-Dns @{ '*.test' = 'REFUSED' }); Check 'Q-13' 'a server that refuses' ($r.Cause -eq 'dns-refuse' -and @($Findings).Count -eq 1 -and $Findings[0].Text -match '3 names') (& $tell $r)
$s = New-Dns @{ '*.test' = 'EMPTY' }; $s.NoLook = $true; $r = Get-Dns $s
Check 'Q-14' 'a server that looks up nothing for others' ($r.Cause -eq 'dns-refuse' -and $r.Why -match 'recursion is off') (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'SILENT' })
Check 'Q-15' 'a server that stays silent for one name' ($r.Cause -eq 'dns-fail' -and $r.Why -match 'stays silent for it' -and @($NameRows | Where-Object { $_.State -eq 'OK' }).Count -eq 2) (& $tell $r)
$s = New-Dns; $s.Mute = $true; $null = Get-Dns $s
Check 'Q-16' 'a dead server: one finding, and it is on the list of the dead' ("$($Findings.State) $($Findings.Cause)" -eq 'FAIL dns-dead' -and $NameDead[0] -eq $s.Ip -and -not $NameRows.Count) (& $tell $null)
$null = Get-Dns (New-Dns @{} $false $false); Check 'Q-17' 'a computer that is no DNS server' ($Findings[0].Text -match 'it is no DNS server') (& $tell $null)
$null = Get-Dns (New-Dns @{} $false $true); Check 'Q-18' 'UDP is blocked, TCP is open' ($Findings[0].Text -match 'something blocks UDP port 53') (& $tell $null)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'CUT A 20.1.1.2' })
Check 'Q-19' 'an answer that is too long for UDP comes over TCP' ($r.State -eq 'OK' -and @($NameRows | Where-Object { $_.Name -eq 'k8s.test' })[0].Trail.Tcp) (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'CUT A 20.1.1.2' } $true $false)
Check 'Q-20' 'the same, but TCP is blocked' ($r.Cause -eq 'dns-tcp' -and $r.Why -match 'too long for UDP' -and @($Findings | Where-Object { $_.Text -match 'not over TCP port 53' }).Count -eq 1) (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'GARBAGE' }); Check 'Q-21' 'an answer that nobody can read' ($r.Cause -eq 'dns-fail' -and $r.Why -match 'of no use') (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'CNAME k8s.test' }); Check 'Q-22' 'aliases that lead in a ring' ($r.Cause -eq 'dns-name' -and $r.Why -match 'ring') (& $tell $r)

# ==== wrong addresses
$said = @(foreach ($a in 'A 146.112.61.106', 'A 0.0.0.0', 'A 127.0.0.1', 'A 208.91.112.55', 'CNAME sinkhole.paloaltonetworks.com') {
        $world['sinkhole.paloaltonetworks.com'] = 'A 198.135.184.22'; $r = Get-Dns (New-Dns @{ 'k8s.edge.test' = $a }); "$($r.State) $($r.Cause)" })
Check 'Q-23' 'the addresses of filters' (($said -join ',') -eq (@('FAIL dns-sink') * 5 -join ',')) ($said -join ',')
$arc = @((& $item 'x.guestconfiguration.azure.com'), (& $item 'plain.test'), (& $item 'my.vault.azure.net' 'deploy' $true))
$r = Get-Dns (New-Dns @{ 'x.guestconfiguration.azure.com' = 'A 10.1.1.1'; 'plain.test' = 'A 10.1.1.2'; 'my.vault.azure.net' = 'A 10.1.1.3' }) $arc
$said = @($NameRows | ForEach-Object { "$($_.State) $($_.Cause)".Trim() }) -join ','
Check 'Q-24' 'a private address: a fault for Azure Arc, a note for other names, right for a key vault of your own' ($said -eq 'FAIL dns-private,NOTE dns-private,OK') $said
$s = New-Dns @{ 'k8s.edge.test' = 'NX' }; $s.List = 'rpz.filter.example'; $r = Get-Dns $s
Check 'Q-25' 'the list of a DNS filter is named' ($r.Cause -eq 'dns-name' -and $r.Why -match 'filter list.*rpz.filter.example') (& $tell $r)

# ==== now yes, now no
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'TURN A 20.1.1.2 | A 20.1.1.2 | NX edge.test dc1.corp.test | NX edge.test dc1.corp.test' })
Check 'Q-26' 'a server that says no in one of three tries is a note' ("$($r.State) $($r.Cause)" -eq 'NOTE dns-flap' -and $r.Why -match '1 of 3 tries.*edge.test') (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = "TURN A 20.1.1.2$(' | NX' * 14)" })
Check 'Q-27' 'in two of three tries it is a fault' ("$($r.State) $($r.Cause)" -eq 'FAIL dns-flap' -and $r.Why -match '2 of 3 tries') (& $tell $r)

# ==== public DNS as the measure
$gone = @((& $item 'gone.test'), (& $item 'my.vault.azure.net' 'deploy' $true), (& $item 'plain.test'))
$world['gone.test'] = 'NX test ns1.azure-dns.com'; $world['my.vault.azure.net'] = 'NX azure.net ns1.azure-dns.com'
$webDns.Seen.Clear(); $r = Get-Dns (New-Dns) $gone
$said = @($NameRows | ForEach-Object { "$($_.State) $($_.Cause)".Trim() }) -join ','
Check 'Q-28' 'a name that public DNS does not know either is a note, with a hint for a key vault of your own' ($said -eq 'NOTE dns-gone,NOTE dns-gone,OK' -and $NameRows[1].Why -match 'not made yet, or it is written wrong') $said
Check 'Q-29' 'public DNS is asked only about names that fail' ($Outside.Count -eq 2 -and -not $Outside.ContainsKey('plain.test')) ($Outside.Keys -join ' ')
$asked = @((& $item 'app.corp.test' 'asked'), (& $item 'plain.test')); $webDns.Seen.Clear()
$r = Get-Dns (New-Dns @{ 'app.corp.test' = 'NX corp.test dc1.corp.test' }) $asked
Check 'Q-30' 'a name from -ExtraName is never asked outside' ($r.Name -eq 'app.corp.test' -and $r.State -eq 'FAIL' -and -not $webDns.Seen.Count) (& $tell $r)
$NoPublicDns = $true; $webDns.Seen.Clear(); $r = Get-Dns (New-Dns @{ $gas = "NX $zone azureprivatedns.net" }); $NoPublicDns = $false
Check 'Q-31' 'with -NoPublicDns nobody outside is asked, and the zone is found all the same' ($r.Cause -eq 'dns-zone' -and -not $webDns.Seen.Count) (& $tell $r)
$badWeb = & $start '127.0.0.31' 443 'tls' $fake; $s = New-Dns; $PublicDns = , $s.Ip; $map[$s.Ip] = '127.0.0.31'
Clear-Run; $script:Caught = $true; Find-Outside @('plain.test'); $said = "$($Outside.Count)"; $script:Caught = $false; Find-Outside @('plain.test'); $said += "$($Outside.Count)"
$PublicDns = , '127.0.1.251'
Check 'Q-32' 'over HTTPS, a certificate of a firewall counts for nothing. Then port 53 is asked, unless a device answers there' ($said -eq '01' -and $badWeb.Seen.Count -eq 1) "$said $($badWeb.Seen.Count)"

# ==== a device on the way, private zones that are whole
$s = New-Dns; $wasNobody = $NobodyIp; $NobodyIp = $s.Ip; Clear-Run; $script:PartNo = 2; Test-NameCaught *> $null; $NobodyIp = $wasNobody
Check 'Q-33' 'a device that answers in place of an address where nobody is' ($script:Caught -and $Findings[0].Cause -eq 'dns-caught') $Findings.Count
Clear-Run; Test-NameCaught *> $null; Check 'Q-34' 'and nothing is said when nobody answers there' (-not $script:Caught -and -not $Findings.Count) $Findings.Count
$r = Get-Dns (New-Dns @{ "SOA $zone" = 'azureprivatedns.net' })
$said = @($Findings | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / '
Check 'Q-35' 'a private zone in which nothing is missing yet is a note' ($r.State -eq 'OK' -and $said -match "NOTE dns-zone .*has a private zone $zone, held by azureprivatedns.net.*does not support") $said
Clear-Run; $script:PartNo = 2; $null = Get-Dns (New-Dns @{ "SOA $zone" = 'azureprivatedns.net' })
Check 'Q-104' 'and it stands in the text for the DNS team' ((Test-DnsAsk) -and (@(Get-DnsText) -join "`n") -match "WHAT IS WRONG\s+- The DNS server \S+ has a private zone $zone") (@(Get-DnsText) -join "`n")
$r = Get-Dns (New-Dns @{ "SOA $zone" = 'azureprivatedns.net'; $gas = "NX $zone azureprivatedns.net" })
Check 'Q-36' 'a private zone with a missing name is said once, not twice' (@($Findings | Where-Object { $_.Cause -eq 'dns-zone' }).Count -eq 1) (& $tell $r)
$r = Get-Dns (New-Dns @{ 'SOA privatelink.monitor.azure.com' = 'ns1-05.azure-dns.com' })
Check 'Q-100' 'a public zone of Microsoft with privatelink in its name is no private zone' (@($Findings).Count -eq 1 -and $Findings[0].State -eq 'OK') (& $tell $r)
$r = Get-Dns (New-Dns @{ $gas = "NX $zone ns1-05.azure-dns.com" })
Check 'Q-101' 'and a no of such a zone is not blamed on a private one' ($r.Cause -eq 'dns-name' -and $r.Why -match "the public zone $zone") (& $tell $r)
Clear-Run; $script:PartNo = 2; Add-Note 'a' 'dns-zone' 6>$null; Add-Fail 'b' 'dns-domain' 6>$null
$said = @(Get-Problem | ForEach-Object { "$($_.No) $($_.Key)" }) -join ', '
Check 'Q-102' 'the faults stand before the notes' ($said -eq '1 dns-domain, 2 dns-zone') $said

# ==== with a proxy, with an Arc gateway, names that were only seen
$one = { param($Items) $r = Get-Dns (New-Dns @{ 'k8s.edge.test' = 'NX' }) $Items; "$($r.State) $($r.Cause)" }
$said = & $one @((& $item 'k8s.test' 'seen')); $ArcGateway = 'https://one.gw.arc.azure.com'; $said += ', ' + (& $one @((& $item 'k8s.test' 'register' $false $true))) + ', ' + (& $one @((& $item 'k8s.test'))); $ArcGateway = ''
Check 'Q-37' 'a name that was only seen, or that goes through the Arc gateway, is a note' ($said -eq 'NOTE dns-name, NOTE dns-name, FAIL dns-name') $said

# ==== what the first review of these checks has found
$said = @(foreach ($no in 'NX', 'REFUSED', 'SERVFAIL', 'SILENT', 'EMPTY') { $r = Get-Dns (New-Dns @{ 'A? gas.test' = $no }); "$($r.State) $($r.Trail.Code) $($r.Trail.At) $($r.Why -match 'Yet it knows the alias')" }) -join ', '
Check 'Q-108' 'a server that says no to the address and yes to the alias: a program gets only the no' ($said -eq 'FAIL NXDOMAIN gas.test True, FAIL REFUSED gas.test True, FAIL SERVFAIL gas.test True, FAIL silent gas.test True, FAIL EMPTY gas.test True') $said
$s = New-Dns; $DnsPort[$s.Ip] = 70000; $null = Get-Dns $s
Check 'Q-109' 'a server to which no way leads: one finding, and the test goes on' ("$($Findings.State) $($Findings.Cause)" -eq 'FAIL dns-dead' -and $Findings[0].Text -match 'has no way to the DNS server' -and $NameDead[0] -eq $s.Ip) (& $tell $null)
$s = New-Dns @{ '*.test' = 'SILENT'; 'microsoft.com' = 'SILENT' }; $null = Get-Dns $s
Check 'Q-110' 'a server that is there, but finds out nothing in time: its forwarders are blamed' ("$($Findings.State) $($Findings.Cause)" -eq 'FAIL dns-fail' -and $Findings[0].Text -match 'is there, but it finds out no name of Azure.*none of its forwarders') (& $tell $null)
$s = New-Dns ($corp + @{ 'gas.test' = 'SERVFAIL'; 'k8s.test' = 'SILENT'; 'plain.test' = 'SERVFAIL' }); $null = Get-Dns $s; $Domain = 'corp.test'; Test-NameDomain @($s.Ip) $false *> $null; $Domain = ''
$said = @($Findings | ForEach-Object { "$($_.State) $($_.Cause)".Trim() }) -join ', '
Check 'Q-140' 'as a real server with dead forwarders: SERVFAIL for some, silence for others. One fault, TCP is not blamed, and your domain is tested all the same' ($said -eq 'FAIL dns-fail, OK' -and $NameBlind[0] -eq $s.Ip -and -not $NameRows.Count) "$said $(& $tell $null)"
$t = New-DnsTrail '127.0.1.1' 'a1.test'; $clock2 = [System.Diagnostics.Stopwatch]::StartNew()
Step-DnsTrail $t @{ State = 'answer'; Ms = 1; Way = 'UDP'; Reply = @{ Code = 'NOERROR'; Own = $false; Looks = $true; Rows = @(1..1000 | ForEach-Object { @{ Part = 1; Type = 5; Name = "a$_.test"; Value = "a$($_ + 1).test"; Ttl = 1 } }) } }
Check 'Q-153' 'a thousand aliases in one answer hold nobody up' ($t.Done -and $t.Code -eq 'too many aliases' -and $t.Way.Count -le 21 -and $clock2.Elapsed.TotalSeconds -lt 5) "$($t.Code) $($t.Way.Count) $($clock2.Elapsed.TotalSeconds)"
$said = try { $null = Read-DnsRow ([byte[]](1, 97, 0, 0, 1, 0, 1, 0, 0, 0, 9, 0, 0, 1, 2, 3, 4)) 0; 'read' } catch { "$_" }
Check 'Q-154' 'an address without its four bytes is no address' ($said -match 'an address of a wrong length') $said
$r = Get-Dns (New-Dns @{ '*.test' = 'SIGNED A 20.1.1.2' }); Check 'Q-141' 'a server that rejects every signature is not taken for one without forwarders' ($r.Cause -eq 'dns-fail' -and $r.Why -match 'DNSSEC' -and $Findings.Count -eq 1 -and $Findings[0].Text -match '3 names') (& $tell $r)
$r = Get-Dns (New-Dns @{ 'k8s.edge.test' = "TURN SERVFAIL$(' | SILENT' * 40)" })
Check 'Q-111' 'of three tries, the one with an answer gives the reason, not the last one that was silent' ($r.State -eq 'FAIL' -and $r.Why -match 'SERVFAIL') (& $tell $r)
$b = New-Object System.Collections.Generic.List[byte]; foreach ($x in 0, 1, 129, 128, 0, 1, 0, 0, 0, 0, 0, 0) { $b.Add([byte]$x) }
foreach ($i in 1..2000) { $b.Add(1); $b.Add(97) }; $b.Add(192); $b.Add(12); $time = [System.Diagnostics.Stopwatch]::StartNew()
$said = try { $null = Read-DnsReply $b.ToArray(); 'read' } catch { "$($_.Exception.Message)" }
Check 'Q-112' 'an answer with an endless name is refused at once' ($said -match 'too long' -and $time.ElapsedMilliseconds -lt 2000) "$said $($time.ElapsedMilliseconds) ms"
$r = Get-Dns (New-Dns @{ $gas = "CNAME x';calc;'y.traffic.test" }); $said = "$($r.Trail.Code)"
$r = Get-Dns (New-Dns @{ $gas = "NX $zone dc1';calc;'.corp.test" }); $said += " $($r.Trail.Holder)"
Check 'Q-113' 'a name with characters that no name has never comes into a text: an alias counts for nothing, a holder is shown with ?' ($said -eq 'broken dc1??calc??.corp.test') $said
$umlaut = "dc-b$([char]0xFC)ro.corp.test"; $s = New-Dns (@{} + $corp); $s.Own['_ldap._tcp.dc._msdcs.corp.test'] = "SRV $umlaut"; $s.Own[$umlaut] = 'A 10.0.0.3'
Clear-Run; $script:PartNo = 2; Test-DomainOn $s.Ip 'corp.test' @() *> $null
Check 'Q-114' 'a domain controller with a letter of another language in its name is no fault' ("$($Findings.State)" -eq 'OK') "$($Findings.Text)"
$said = @(foreach ($t in 'A 20.1.1.2 | A 146.112.61.106 | A 146.112.61.106', 'A 20.1.1.2 | A 20.1.1.2 | A 146.112.61.106', 'A 20.1.1.2 | A 10.1.1.1 | A 10.1.1.1') {
        $r = Get-Dns (New-Dns @{ 'k8s.edge.test' = "TURN $t" }); "$($r.State) $($r.Cause) $([regex]::Match($r.Why, '^in \d of 3 tries').Value)" }) -join ', '
Check 'Q-115' 'a right address first and a wrong one later: every try counts' ($said -eq 'FAIL dns-sink in 2 of 3 tries, FAIL dns-sink in 1 of 3 tries, NOTE dns-private in 2 of 3 tries') $said
$inline = New-Dns @{ '*.test' = 'NX' }; $wasPublic = $PublicDns; $PublicDns = , $inline.Ip; $map[$inline.Ip] = '127.0.0.31'; $r = Get-Dns (New-Dns @{ '*.test' = 'NX' }); $said = "$($r.State) $($r.Cause) $($Outside.Count)"
$inline.Own['*.test'] = 'NX test ns1.azure-dns.com'; $r = Get-Dns (New-Dns @{ '*.test' = 'NX' }); $said += ", $($r.State) $($r.Cause) $($Outside.Count)"
$inline.Own['*.test'] = 'A 10.1.1.1'; $r = Get-Dns (New-Dns @{ '*.test' = 'NX' }); $said += ", $($r.State) $($r.Cause) $($Outside.Count)"; $PublicDns = $wasPublic
Check 'Q-116' 'over port 53, only a no of a zone that somebody outside holds counts as public DNS, and no private address' ($said -eq 'FAIL dns-name 0, NOTE dns-gone 3, FAIL dns-name 0') $said
$badWeb.Seen.Clear(); Clear-Run; $script:PartNo = 2; $PublicDns = , '127.0.1.249'; $map['127.0.1.249'] = '127.0.0.31'; $DnsPort['127.0.1.249'] = $shutPort
foreach ($i in 1, 2) { Test-NameServer (New-Dns @{ '*.test' = 'NX' }).Ip $list *> $null }; $PublicDns = $wasPublic
Check 'Q-117' 'a way to public DNS that is shut is tried once for a run, not once for every server' ($badWeb.Seen.Count -eq 1 -and $OutShut.Count -eq 2) "$($badWeb.Seen.Count) $($OutShut.Count)"
$pub = New-Dns; $wasOpen = $OpenDns; $OpenDns = "^$([regex]::Escape($pub.Ip))$"; $null = Get-Dns $pub (@($list) + (& $item 'app.corp.test' 'asked')); $Domain = 'corp.test'; Test-NameDomain @($pub.Ip) $false *> $null; $Domain = ''; $OpenDns = $wasOpen
$said = @($Findings | Where-Object { $_.State -ne 'OK' } | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / '
Check 'Q-118' 'a public DNS server is never asked for your domain, this node or a name from -ExtraName, and it says so' (-not @($pub.Seen | Where-Object { $_ -match 'corp\.test' }).Count -and $pub.Seen.Count -and $Screen -match 'not asked for\s+names of your own' -and $said -match '^FAIL dns-domain .*a public one.*corp\.test, so it was not asked') "$said $($pub.Seen -join ' ')"
$said = @('8.8.8.8', '1.1.1.1', '9.9.9.9', '4.2.2.2', '2001:4860:4860::8888', '2606:4700:4700::1111' | Where-Object { $_ -notmatch $OpenDns }) + @('8.8.8.80', '10.8.8.8', '1.1.1.10', '172.16.0.1', '2001:db8::53' | Where-Object { $_ -match $OpenDns })
Check 'Q-119' 'the public DNS servers are known, and no other address is taken for one' (-not $said.Count) ($said -join ' ')
$v6 = New-Dns; $v6.Mute = $true; Clear-Run; $script:PartNo = 2; $DnsPort['fe80::53%1'] = 70000; Test-NameServer 'fe80::53%1' $list *> $null
Check 'Q-120' 'a dead IPv6 server is a note: the check of Microsoft does not ask it, Windows does' ("$($Findings.State) $($Findings.Cause)" -eq 'NOTE dns-dead' -and $Findings[0].Text -match 'asks only the IPv4 servers') "$($Findings.State) $($Findings.Text)"
$chain = @{}; foreach ($i in 1..25) { $chain["n$i.test"] = "CNAME n$($i + 1).test" }; $chain['n26.test'] = 'A 20.1.1.1'; $s = New-Dns $chain; $s.OneStep = $true; $world['n1.test'] = 'A 20.1.1.1'; $r = Get-Dns $s @(& $item 'n1.test')
Check 'Q-121' 'a way that never ends is a fault with a reason' ($r.State -eq 'FAIL' -and $r.Why -match 'too many aliases') (& $tell $r)

# ==== your domain
$dom = { param([hashtable]$More, [string[]]$Mine = @('10.0.0.15')) $s = New-Dns $corp; foreach ($k in $More.Keys) { $s.Own[$k] = $More[$k] }
    Clear-Run; $script:PartNo = 2; Test-DomainOn $s.Ip 'corp.test' $Mine *> $null; @($Findings | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / ' }
$said = & $dom @{}; Check 'Q-40' 'a server that knows the domain and its domain controllers' ($said -match '^OK .*its 2 domain controllers\.$') $said
$said = & $dom @{ '_ldap._tcp.dc._msdcs.corp.test' = 'NX corp.test dc1.corp.test' }; Check 'Q-41' 'a server that does not know the domain controllers' ($said -match '^FAIL dns-domain .*_ldap._tcp.dc._msdcs.corp.test') $said
$said = & $dom @{ 'corp.test' = 'EMPTY corp.test dc1.corp.test' }; Check 'Q-42' 'a server without an address for the domain itself, which Microsoft asks for' ($said -match '^FAIL dns-domain .*the name corp.test itself') $said
$many = 'SRV ' + (@(1..30 | ForEach-Object { "dc$_.corp.test" }) -join ' '); $s = New-Dns $corp $true $false; $s.Own['_ldap._tcp.dc._msdcs.corp.test'] = "CUT $many"
Clear-Run; $script:PartNo = 2; Test-DomainOn $s.Ip 'corp.test' @() *> $null; $said = @($Findings | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / '
Check 'Q-122' 'a big domain and no TCP: the server knows the domain, and only the long answer does not come' ($said -match '^FAIL dns-tcp .*knows the domain corp\.test, but its answer is too long') $said
$said = & $dom @{ 'dc2.corp.test' = 'NX corp.test dc1.corp.test' }; Check 'Q-43' 'a domain controller without an address' ($said -match 'NOTE dns-domain .*no address for: dc2.corp.test') $said
$said = & $dom @{ "$env:COMPUTERNAME.corp.test" = 'A 10.0.0.99' }; Check 'Q-44' 'an old entry for this node' ($said -match 'NOTE dns-own .*old entry for this node.*10\.0\.0\.99') $said
$said = & $dom @{ "$env:COMPUTERNAME.corp.test" = 'A 10.0.0.15' }; Check 'Q-45' 'the right entry for this node is fine' ($said -notmatch 'dns-own') $said
$said = & $dom @{ '*.corp.test' = 'A 10.9.9.9' }; Check 'Q-46' 'an entry * for the whole domain' ($said -match 'NOTE dns-own .*for every name in corp.test') $said
$ClusterName = 'CLU1'; $said = & $dom @{ 'clu1.corp.test' = 'A 10.0.0.50' }; $said2 = & $dom @{}; $ClusterName = ''
Check 'Q-47' 'an old entry for the new cluster, and none' ($said -match 'NOTE dns-own .*CLU1 = 10\.0\.0\.50' -and $said2 -match 'OK .*no old entry for the cluster CLU1') "$said // $said2"

# ==== Windows itself
$real = Get-WindowsAnswer @('localhost', 'no-such-name.invalid')
Check 'Q-50' 'the lookup of Windows itself' ($real['localhost'] -match '^(127\.0\.0\.1|::1)$' -and -not @($real['no-such-name.invalid']).Count) "$($real['localhost'])"
$realWindows = ${function:Get-WindowsAnswer}
$look = { param([hashtable]$Say) $null = Get-Dns (New-Dns); $Findings.Clear(); $script:windowsSays = $Say
    ${function:Get-WindowsAnswer} = { param([string[]]$Names) $o = @{}; foreach ($n in $Names) { $o[$n] = @(if ($windowsSays.ContainsKey($n)) { $windowsSays[$n] } else { '20.1.1.1' }) }; $o }
    Test-WindowsLookup $list *> $null; ${function:Get-WindowsAnswer} = $realWindows; @($Findings | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / ' }
$said = & $look @{}; Check 'Q-51' 'Windows finds what the DNS servers know' ($said -match '^OK ') $said
$said = & $look @{ 'k8s.test' = @() }; Check 'Q-52' 'Windows does not find a name that the DNS servers know' ($said -match '^FAIL dns-client .*1 name that.*k8s\.test') $said
$said = & $look @{ 'k8s.test' = @('10.7.7.7') }; Check 'Q-53' 'Windows goes to another place than the DNS servers say' ($said -match '^FAIL dns-client .*k8s\.test = 10\.7\.7\.7' -and $said -notmatch 'hosts file') $said
Set-Content -LiteralPath $HostsFile -Value '# nothing', '10.7.7.7 k8s.test'; $said = & $look @{ 'k8s.test' = @('10.7.7.7') }; Set-Content -LiteralPath $HostsFile -Value '# nothing'
Check 'Q-145' 'and when the hosts file is the reason, its line is named' ($said -match '^FAIL dns-client .*Its hosts file says so in line 2\.') $said

# ==== the settings of the node
$set = { param($Places) Clear-Run; $script:PartNo = 2; Test-NameSettings $Places *> $null; @($Findings | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / ' }
$said = & $set @((& $spot '10.0.0.1'), (& $spot '10.0.0.2')); Check 'Q-60' 'settings that are in order' ($said -match '^OK [^/]*in order\.$') $said
$said = & $set @((& $spot '127.0.0.1'), (& $spot '10.0.0.15')); Check 'Q-61' 'a node that asks itself' (@([regex]::Matches($said, 'FAIL dns-set This node asks itself')).Count -eq 2) $said
$said = & $set @((& $spot '10.96.0.10'), (& $spot '8.8.8.8'), (& $spot '10.112.0.1')); Check 'Q-62' 'a server in the range of Kubernetes, and a public one' ($said -match '10\.96\.0\.10 lies in a range' -and $said -match '8\.8\.8\.8 is a public one' -and $said -notmatch '10\.112') $said
$said = & $set @((& $spot '10.0.0.1'), (& $spot '10.0.0.3' 'Storage' 9 $false)); Check 'Q-63' 'a DNS server on a port without a gateway' ($said -match 'NOTE dns-set .*without a gateway: Storage \(10\.0\.0\.3\)') $said
$dnsNow = , '10.0.0.1'; $said = @(Get-NameServer | ForEach-Object { "$($_.Server) $($_.Port) $($_.Gate)" }) -join ' | '
Check 'D-01' 'the DNS server of a port without a link is left out, and the three empty ones of IPv6 as well' ($said -eq '10.0.0.1 Mgmt True') $said
$dnsNow = 'fe80::1', 'fe80::2%9'; $said = @(Get-NameServer | ForEach-Object { $_.Server }) -join ' '
Check 'D-02' 'an IPv6 address that holds only on its own network port gets the number of this port' ($said -eq 'fe80::1%7 fe80::2%9') $said
