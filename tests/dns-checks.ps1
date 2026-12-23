# The checks of part 2 (DNS). Run-Checks.ps1 loads this file. DNS servers on 127.0.1.x play the faults (fake-dns.ps1), and no real
# DNS server is asked. Every address of the good case is a public one.
$DnsWait = 120, 160, 200
$FilterIp = $realFilter; ${function:Test-PrivateIp} = $realPrivate
$world = [FakeNames]::Public
$gas = 'gas.privatelink.guestconfiguration.azure.com'
$world['gas.test'] = "CNAME $gas"; $world[$gas] = 'CNAME gas.traffic.test'; $world['gas.traffic.test'] = 'A 20.1.1.1'
$world['k8s.test'] = 'CNAME k8s.edge.test'; $world['k8s.edge.test'] = 'A 20.1.1.2'
$world['plain.test'] = 'A 20.1.1.3 20.1.1.4'; $world['microsoft.com'] = 'A 20.1.1.5'
$item = { param($Name, $Need = 'register', [bool]$Own, [bool]$Gateway) [pscustomobject]@{ Name = $Name; Need = $Need; Port = '443'; Own = $Own; Gateway = $Gateway } }
$list = @('gas.test', 'k8s.test', 'plain.test' | ForEach-Object { & $item $_ })
$next = 10
function New-Dns([hashtable]$Own = @{}, [bool]$Udp = $true, [bool]$Tcp = $true) {
    $script:next++
    $ip = "127.0.1.$script:next"
    $s = New-Object FakeNames $ip, $Udp, $Tcp
    foreach ($k in $Own.Keys) { $s.Own[$k] = $Own[$k] }
    $DnsPort[$ip] = $s.Port
    $null = $servers.Add($s)
    $s | Add-Member -NotePropertyName Ip -NotePropertyValue $ip
    return $s
}
# Public DNS of the checks: over HTTPS on 127.0.0.30. Its port 53 is shut.
$webDns = & $start '127.0.0.30' 443 'tls' $good
$PublicDns = , '127.0.1.251'; $map['127.0.1.251'] = '127.0.0.30'
$NobodyIp = '127.0.1.250'; $DnsPort[$NobodyIp] = $shutPort; $DnsPort['127.0.1.251'] = $shutPort
# Asks one server for the list, and gives the row of the first name with everything that was found.
function Get-Dns($Server, $Items = $list) {
    Clear-Run; $script:PartNo = 2
    $script:NameItems = $Items
    $script:Screen = (Test-NameServer $Server.Ip $Items 6>&1 | ForEach-Object { "$_" }) -join "`n"
    $row = @($NameRows | Where-Object { $_.State -ne 'OK' })[0]
    if (-not $row) { $row = $NameRows[0] }
    return $row
}
$tell = { param($r) "$($r.State) $($r.Cause) | $($r.Why) | $($r.Trail.At) | $($r.Trail.Zone) $($r.Trail.Holder) $($r.Trail.Code) | $(@($Findings | ForEach-Object { "$($_.State) $($_.Text)" }) -join ' / ')" }

# ==== the way of a name
$r = Get-Dns (New-Dns)
Check 'Q-01' 'the way of a name is followed to its address' ($r.State -eq 'OK' -and ($r.Trail.Way -join ' ') -eq "gas.test $gas gas.traffic.test" -and $r.Trail.Ips[0] -eq '20.1.1.1' -and "$($Findings.State)" -eq 'OK') (& $tell $r)
$s = New-Dns; $s.OneStep = $true; $r = Get-Dns $s
Check 'Q-02' 'the same on a server that gives only one alias at a time' ($r.State -eq 'OK' -and $r.Trail.Way.Count -eq 3) (& $tell $r)
$zone = 'privatelink.guestconfiguration.azure.com'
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
$s = New-Dns @{ '*.test' = 'SILENT'; 'microsoft.com' = 'SILENT' }; $null = Get-Dns $s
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
Check 'Q-32' 'over HTTPS, a certificate of a firewall counts for nothing. Then port 53 is asked, unless a device answers there' ($said -eq '01' -and $badWeb.Seen.Count -eq 2) "$said $($badWeb.Seen.Count)"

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

# ==== your domain
$corp = @{ 'corp.test' = 'A 10.0.0.1'; '_ldap._tcp.dc._msdcs.corp.test' = 'SRV dc1.corp.test dc2.corp.test'; 'dc1.corp.test' = 'A 10.0.0.1'; 'dc2.corp.test' = 'A 10.0.0.2'; '*.corp.test' = 'NX corp.test dc1.corp.test' }
$dom = { param([hashtable]$More, [string[]]$Mine = @('10.0.0.15')) $s = New-Dns $corp; foreach ($k in $More.Keys) { $s.Own[$k] = $More[$k] }
    Clear-Run; $script:PartNo = 2; Test-DomainOn $s.Ip 'corp.test' $Mine *> $null; @($Findings | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / ' }
$said = & $dom @{}; Check 'Q-40' 'a server that knows the domain and its domain controllers' ($said -match '^OK .*its 2 domain controllers\.$') $said
$said = & $dom @{ '_ldap._tcp.dc._msdcs.corp.test' = 'NX corp.test dc1.corp.test' }; Check 'Q-41' 'a server that does not know the domain controllers' ($said -match '^FAIL dns-domain .*_ldap._tcp.dc._msdcs.corp.test') $said
$said = & $dom @{ 'corp.test' = 'EMPTY corp.test dc1.corp.test' }; Check 'Q-42' 'a server without an address for the domain itself, which Microsoft asks for' ($said -match '^FAIL dns-domain .*the name corp.test itself') $said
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
$said = & $look @{ 'k8s.test' = @('10.7.7.7') }; Check 'Q-53' 'Windows goes to another place than the DNS servers say' ($said -match '^FAIL dns-client .*k8s\.test = 10\.7\.7\.7') $said

# ==== the settings of the node
$place = { param($Server, $Port = 'Mgmt', $Index = 7, [bool]$Gate = $true) [pscustomobject]@{ Server = $Server; Port = $Port; Index = $Index; Family = 'IPv4'; Gate = $Gate } }
function Get-NetIPAddress { [CmdletBinding()] param($AddressFamily, $InterfaceIndex) [pscustomobject]@{ IPAddress = '10.0.0.15' } }
$set = { param($Places) Clear-Run; $script:PartNo = 2; Test-NameSettings $Places *> $null; @($Findings | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / ' }
$said = & $set @((& $place '10.0.0.1'), (& $place '10.0.0.2')); Check 'Q-60' 'settings that are in order' ($said -match '^OK [^/]*in order\.$') $said
$said = & $set @((& $place '127.0.0.1'), (& $place '10.0.0.15')); Check 'Q-61' 'a node that asks itself' (@([regex]::Matches($said, 'FAIL dns-set This node asks itself')).Count -eq 2) $said
$said = & $set @((& $place '10.96.0.10'), (& $place '8.8.8.8'), (& $place '10.112.0.1')); Check 'Q-62' 'a server in the range of Kubernetes, and a public one' ($said -match '10\.96\.0\.10 lies in a range' -and $said -match '8\.8\.8\.8 is a public one' -and $said -notmatch '10\.112') $said
$said = & $set @((& $place '10.0.0.1'), (& $place '10.0.0.3' 'Storage' 9 $false)); Check 'Q-63' 'a DNS server on a port without a gateway' ($said -match 'NOTE dns-set .*without a gateway: Storage \(10\.0\.0\.3\)') $said
Remove-Item function:Get-NetIPAddress
function Get-NetAdapter { [CmdletBinding()] param($InterfaceIndex) [pscustomobject]@{ Status = 'Up'; ifIndex = 7 }; [pscustomobject]@{ Status = 'Disconnected'; ifIndex = 8 } }
function Get-NetRoute { [CmdletBinding()] param($DestinationPrefix, $AddressFamily) [pscustomobject]@{ ifIndex = 7 } }
function Get-DnsClientServerAddress { [CmdletBinding()] param($AddressFamily)
    if ("$AddressFamily" -eq 'IPv6') { [pscustomobject]@{ InterfaceIndex = 7; InterfaceAlias = 'Mgmt'; ServerAddresses = @('fec0:0:0:ffff::1') }; return }
    [pscustomobject]@{ InterfaceIndex = 7; InterfaceAlias = 'Mgmt'; ServerAddresses = @($dnsNow) }; [pscustomobject]@{ InterfaceIndex = 8; InterfaceAlias = 'Old'; ServerAddresses = @('198.51.100.1') } }
$dnsNow = , '10.0.0.1'; $said = @(Get-NameServer | ForEach-Object { "$($_.Server) $($_.Port) $($_.Gate)" }) -join ' | '
Check 'D-01' 'the DNS server of a port without a link is left out, and the three empty ones of IPv6 as well' ($said -eq '10.0.0.1 Mgmt True') $said

# ==== the whole part 2, with its real list. Every name of Microsoft is known in the fake world.
foreach ($end in 'com', 'net', 'org', 'ms', 'io') { $world["*.$end"] = 'A 20.1.2.3' }
$world['eastus-gas.guestconfiguration.azure.com'] = 'CNAME eastus-gas.privatelink.guestconfiguration.azure.com'
$world['eastus-gas.privatelink.guestconfiguration.azure.com'] = 'CNAME gas.traffic.test'
$world['eastus.dp.kubernetesconfiguration.azure.com'] = 'CNAME eastus.privatelink.dp.kubernetesconfiguration.azure.com'
$world['eastus.privatelink.dp.kubernetesconfiguration.azure.com'] = 'CNAME k8s.edge.test'
$Domain = 'corp.test'; $script:Place = Join-Path $temp 'dns'; $Folder = $script:Place; $null = New-Item -ItemType Directory -Path $script:Place -Force
$inCluster = $false; $isDns = $false; $cleared = 0; $HostsFile = Join-Path $temp 'hosts'; Set-Content -LiteralPath $HostsFile -Value '# nothing'
function Get-Service { [CmdletBinding()] param($Name) $on = $Name -eq 'Dnscache' -or ($Name -eq 'ClusSvc' -and $inCluster) -or ($Name -eq 'DNS' -and $isDns); if ($on) { [pscustomobject]@{ Status = 'Running' } } }
function Set-DnsClientServerAddress { param($InterfaceIndex, $ServerAddresses, [switch]$ResetServerAddresses) $script:dnsNow = @($ServerAddresses | Where-Object { $_ }); $null = $made.Add("set $InterfaceIndex $($ServerAddresses -join ' ')") }
function Clear-DnsClientCache { $null = $made.Add('clear') }
function Read-Host { param($Prompt) if ($answers.Count) { return $answers.Dequeue() }; return '' }
function Get-NetIPAddress { [CmdletBinding()] param($AddressFamily, $InterfaceIndex) [pscustomobject]@{ IPAddress = '10.0.0.15' } }
${function:Get-WindowsAnswer} = { param([string[]]$Names) $o = @{}; foreach ($n in $Names) { $o[$n] = @('20.1.2.3') }; $o }
$made = New-Object System.Collections.ArrayList; $answers = New-Object System.Collections.Queue
$realSelf = $SelfDns; $SelfDns = '^nobody$'                                     # the DNS servers of the checks lie on 127.0.1.x
$zone2 = 'privatelink.dp.kubernetesconfiguration.azure.com'
$whole = New-Dns $corp; $hides = New-Dns ($corp + @{ "*.$zone" = "NX $zone azureprivatedns.net"; "*.$zone2" = "NX $zone2 azureprivatedns.net" })
function Invoke-Dns([string[]]$Now, [string[]]$Say = @()) {
    Clear-Run; $script:PartNo = 2; $script:IsAdmin = $true; $script:dnsNow = $Now; $made.Clear(); $answers.Clear(); foreach ($x in $Say) { $answers.Enqueue($x) }
    $script:Screen = (Invoke-Part2 6>&1 | ForEach-Object { "$_" }) -join "`n"
    return @($Findings | Where-Object { $_.State -ne 'OK' } | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / '
}
$said = Invoke-Dns @($whole.Ip); Check 'Q-70' 'a good DNS server: no fault, and every name of the list is asked' (-not $said -and $NameRows.Count -eq @(Get-NameList).Count -and $NameRows.Count -gt 80) "$said $($NameRows.Count)"
$said = Invoke-Dns @($whole.Ip, $hides.Ip)
Check 'Q-71' 'as at a customer: one of two servers has private zones without the names. Both are named, and only for that server' (@($Findings | Where-Object { $_.State -eq 'FAIL' -and $_.Cause -eq 'dns-zone' -and $_.Item -eq $hides.Ip }).Count -eq 2 -and $said -notmatch [regex]::Escape($whole.Ip)) $said
$text = @(Get-DnsText) -join "`n"
Check 'Q-72' 'the text for the DNS team: the zone, its holder, the way here and in public DNS' ($text -match "DNS SERVER $($hides.Ip): 1 NAME" -and $text -match "the zone $zone, held by azureprivatedns.net" -and $text -match "here it breaks: NXDOMAIN[\s\S]*in public DNS:[\s\S]*gas.traffic.test\s+= 20\.1\.1\.1") $text
Check 'Q-73' 'and the commands that show and repair it' ($text -match "Get-DnsServerZone -Name '$zone'" -and $text -match 'eastus-gas   CNAME   gas.traffic.test' -and $text -match 'Enable fallback to internet' -and $text -match "-Part 2 -DnsServer $($whole.Ip),$($hides.Ip)") $text
Save-NameFiles $script:Place; $page = @(Get-Content -LiteralPath (Join-Path $script:Place 'DNS-Names.txt')) -join "`n"; $table = @(Import-Csv -LiteralPath (Join-Path $script:Place 'DNS-Names.csv'))
Check 'Q-74' 'the list holds every name, the domains behind them and the zones that must not be there' (-not @(Get-NameList | Where-Object { $page -notmatch "(?m)^\s+$([regex]::Escape($_.Name))$" }).Count -and $page -match '(?m)^\s+arc-msedge\.net$' -and $page -match "(?m)^\s+$zone2$") $page.Length
$row = @($table | Where-Object { $_.Name -eq 'eastus-gas.guestconfiguration.azure.com' })[0]
Check 'Q-75' 'the table: one row for a name, one column for a server' ($table.Count -eq $NameItems.Count -and $row.Result -eq 'FAIL' -and $row.($whole.Ip) -eq '20.1.1.1' -and $row.($hides.Ip) -match 'private zone' -and $row.HeldBy -eq 'azureprivatedns.net') "$($table.Count) $row"
Check 'Q-76' 'every domain on the way of a name is in the list of the domains' (-not @($NameItems | ForEach-Object { $_.Name.Split('.')[-2..-1] -join '.' } | Where-Object { $_ -notin $NameDomains }).Count)
$html = (Get-NamePage) -join ''; Check 'Q-77' 'the web page has the names that fail, with a column for every server' ($html -match 'DNS: 2 of \d+ names without' -and $html -match "<th>$($hides.Ip)</th>") $html.Length

# ==== part 5 takes over the reason
$none = @{ Step = 'name'; Code = 'HostNotFound'; Ips = @(); Proxy = ''; Chain = @(); Error = '' }
$ask5 = { param($Name, $Code = 'HostNotFound') $none.Code = $Code; $v = Get-Verdict (New-Target $Name 443) $none; "$($v.State) $($v.Cause) $($v.Text)" }
$said = & $ask5 'eastus-gas.guestconfiguration.azure.com'; Check 'Q-78' 'part 5 names the server and the reason that part 2 found' ($said -match "^FAIL dns-zone no address\. DNS server $($hides.Ip): the private zone $zone") $said
$said = & $ask5 'graph.microsoft.com'; Check 'Q-79' 'Windows does not find a name that the DNS servers gave to part 2' ($said -match '^FAIL dns-client ') $said
$none.Ips = @('146.112.61.106'); $none.Step = 'tls'; $said = & $ask5 'graph.microsoft.com'; $none.Ips = @(); $none.Step = 'name'
Check 'Q-80' 'the address of a filter is a fault of DNS, whoever answers there' ($said -match '^FAIL dns-sink .*146\.112\.61\.106') $said
Clear-Run; $said = & $ask5 'graph.microsoft.com'; $said += ', ' + (& $ask5 'graph.microsoft.com' 'TryAgain')
Check 'Q-81' 'without part 2, only the fact is known' ($said -match '^FAIL dns-name DNS does not know this name, FAIL dns-dead') $said

# ==== from run to run
Remove-Item -LiteralPath (Join-Path $Folder 'DNS-History.csv'); $null = Invoke-Dns @($hides.Ip); $first = $Screen
$wasOwn = $hides.Own["*.$zone"]; $null = $hides.Own.Remove("*.$zone"); $null = Invoke-Dns @($hides.Ip); $hides.Own["*.$zone"] = $wasOwn
Check 'Q-82' 'the second run says what is repaired and what still fails' ($first -notmatch 'compared with' -and ($Screen -replace '\s+', ' ') -match 'good again: 1 \(eastus-gas[^)]*\), new faults: 0, still without a right address: 1\.') $Screen
$rows = @(Import-Csv -LiteralPath (Join-Path $Folder 'DNS-History.csv')); Check 'Q-83' 'the history has one line for a run and a server' ($rows.Count -eq 2 -and [int]$rows[0].Good -eq [int]$rows[1].Good - 1 -and $rows[1].NoRightAddress -match '^eastus\.dp\.') ($rows | Out-String)

# ==== -Fix
$Fix = $true; $dead = New-Dns @{} $false $false; $undo = Join-Path $script:Place 'DNS-Undo.ps1'
$said = Invoke-Dns @($dead.Ip, $whole.Ip) @('', 'y')
Check 'Q-84' '-Fix takes the dead server out after a yes, tests again, and only the second result counts' (-not $said -and ($made -join '|') -eq "set 7 $($whole.Ip)|clear") "$said $($made -join '|') $Screen"
Check 'Q-85' 'the way back is written down before' ((Get-Content -LiteralPath $undo -Raw) -match "Set-DnsClientServerAddress -InterfaceIndex 7 -ServerAddresses '$($dead.Ip)', '$($whole.Ip)'") (Get-Content -LiteralPath $undo -Raw)
$said = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', ''); Check 'Q-86' 'without a yes, nothing is changed' (-not $made.Count -and $said -match 'dns-dead' -and $Screen -match 'It stays as it was') "$($made -join '|') $said"
$realDhcp = ${function:Test-DhcpDns}; function Test-DhcpDns { return $true }; $null = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y'); ${function:Test-DhcpDns} = $realDhcp
$said = @(Get-Content -LiteralPath $undo)[-1]; Check 'Q-106' 'when the servers came from DHCP, the way back is DHCP' ($said -eq 'Set-DnsClientServerAddress -InterfaceIndex 7 -ResetServerAddresses') $said
$inCluster = $true; $said = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y', 'y'); $inCluster = $false
Check 'Q-87' 'on a running cluster, the DNS servers stay' (-not $made.Count -and $Screen -match 'part of a running cluster') ($made -join '|')
$DnsServer = , $whole.Ip; $said = Invoke-Dns @($hides.Ip) @('y'); $DnsServer = @()
Check 'Q-88' 'the servers of -DnsServer are set when they have no fault' ($made -join '|' -eq "set 7 $($whole.Ip)|clear") "$($made -join '|') $Screen"
$DnsServer = , $hides.Ip; $said = Invoke-Dns @($whole.Ip) @('n', 'y'); $DnsServer = @()
Check 'Q-89' 'and they are not set when they have one' (-not $made.Count -and $Screen -match 'faults of their own') "$($made -join '|') $Screen"
Set-Content -LiteralPath $HostsFile -Value '# login.microsoftonline.com', '10.1.1.1 login.microsoftonline.com', '10.1.1.2 printer'
$null = Invoke-Dns @($hides.Ip) @('n', 'y'); $said = @(Get-Content -LiteralPath $HostsFile) -join '|'; & ([scriptblock]::Create(@(Get-Content -LiteralPath $undo)[-1])); $back = @(Get-Content -LiteralPath $HostsFile).Count
Check 'Q-90' 'the hosts file loses only the lines with names of Microsoft, and the way back brings them again' ($said -eq '# login.microsoftonline.com|10.1.1.2 printer' -and $back -eq 3) "$said $back"
Set-Content -LiteralPath $HostsFile -Value '# nothing'
Clear-Run; $script:IsAdmin = $false; $script:PartNo = 2; Add-Fail 'x' 'dns-dead' *> $null; $said = "$(Invoke-NameFix @() 6>&1)"; Check 'Q-91' 'without an administrator, -Fix changes nothing and says so' ($said -match 'only in PowerShell as Administrator') $said
$said = Invoke-Dns @($whole.Ip); Check 'Q-92' '-Fix without a fault asks nothing' ($Screen -match 'there is nothing to\s+repair') $Screen
$Fix = $false

# ==== -WatchMinutes
$turns = New-Dns @{ 'k8s.edge.test' = 'TURN A 20.1.1.2 | NX | NX | A 20.1.1.2' }; $WatchSeconds = 0.1
Clear-Run; $script:PartNo = 2; $said = (Watch-Name @($turns.Ip, $dead.Ip) $list 2 6>&1 | ForEach-Object { "$_" }) -join "`n"
$rows = @(Import-Csv -LiteralPath (Join-Path $script:Place 'DNS-Watch.csv'))
Check 'Q-93' 'a name that comes and goes is seen, with the time, and a server that stays dead is one line' ($said -match 'k8s\.test has no address: NXDOMAIN at k8s\.edge\.test' -and $said -match 'k8s\.test has an address again' -and @($rows | Where-Object { $_.Server -eq $dead.Ip }).Count -eq 1 -and @($Findings | Where-Object { $_.Cause -eq 'dns-flap' }).Count -eq 1) "$said $($rows.Count) $($Findings.Count)"
Clear-Run; $null = Watch-Name @($whole.Ip) $list 0.3 6>&1; Check 'Q-94' 'answers that stay the same are good' ("$($Findings.State)" -eq 'OK') "$($Findings.Text)"

# ==== on the DNS server itself
$isDns = $true; $forward = , $hides.Ip
function Get-DnsServerZone { [CmdletBinding()] param() [pscustomobject]@{ ZoneName = $zone2; ZoneType = 'Primary'; IsReverseLookupZone = $false; MasterServers = $null }
    [pscustomobject]@{ ZoneName = 'corp.test'; ZoneType = 'Primary'; IsReverseLookupZone = $false; MasterServers = $null }
    [pscustomobject]@{ ZoneName = 'azurecr.io'; ZoneType = 'Forwarder'; IsReverseLookupZone = $false; MasterServers = @($dead.Ip) } }
function Get-DnsServerForwarder { [CmdletBinding()] param() [pscustomobject]@{ IPAddress = $forward; UseRootHint = $true } }
function Get-DnsServerRecursion { [CmdletBinding()] param() [pscustomobject]@{ Enable = $true } }
$DnsServer = , $hides.Ip; $said = Invoke-Dns @($hides.Ip); $DnsServer = @(); $isDns = $false
Check 'Q-95' 'on the DNS server itself: its own zone that hides a name is named' ($said -match "FAIL dns-zone This DNS server holds the zone $zone2 itself \(Primary\).*Missing there: eastus\.dp\.kubernetesconfiguration\.azure\.com" -and $said -notmatch 'holds the zone corp\.test') $said
Check 'Q-96' 'and every forwarder is tested: one hides names, one is dead' ($said -match "The forwarder $($hides.Ip) gives no address for 1 name \(eastus-gas" -and $said -match "The forwarder $($dead.Ip) for the zone azurecr.io gives no answer") $said
Check 'Q-97' 'both stand in the text for the DNS team' ((@(Get-DnsText) -join "`n") -match "ALSO SEEN[\s\S]*The forwarder $($dead.Ip) for the zone azurecr\.io") (@(Get-DnsText) -join "`n")
function Get-DnsServerZone { [CmdletBinding()] param() [pscustomobject]@{ ZoneName = '.'; ZoneType = 'Primary'; IsReverseLookupZone = $false; MasterServers = $null } }
$roots = New-Dns @{ '*.com' = 'NX . dc1.corp.test'; '*.net' = 'NX . dc1.corp.test'; '*.ms' = 'NX . dc1.corp.test'; '*.org' = 'NX . dc1.corp.test' }
$isDns = $true; $DnsServer = , $roots.Ip; $said = Invoke-Dns @($roots.Ip); $DnsServer = @()
$Fix = $true; $script:Screen = "$(Invoke-NameFix @() 6>&1)"; $Fix = $false; $isDns = $false
Check 'Q-107' '-Fix changes nothing on a DNS server' (-not $made.Count -and $Screen -match 'This computer is a DNS server, so nothing was changed') $Screen
Check 'Q-105' 'on a DNS server with the root zone: one sentence, not a list of all names' ($said -match "FAIL dns-zone This DNS server holds the root zone '\.' itself \(Primary\)\. So it asks nobody else" -and $said -notmatch 'Missing there') $said
Remove-Item function:Get-DnsServerZone, function:Get-DnsServerForwarder, function:Get-DnsServerRecursion
$more = 'eastus2-gas.guestconfiguration.azure.com', 'agentserviceapi.guestconfiguration.azure.com'
foreach ($n in $more) { $a = $n.Replace('.guest', '.privatelink.guest'); $world[$n] = "CNAME $a"; $world[$a] = "CNAME $($n.Split('.')[0]).traffic.test"; $world["$($n.Split('.')[0]).traffic.test"] = 'A 20.1.1.9' }
$own = New-Dns ($corp + @{ "*.$zone" = "NX $zone dc1.corp.test" }); $null = Invoke-Dns @($own.Ip); $text = @(Get-DnsText) -join "`n"
$said = @([regex]::Matches($text, "Add-DnsServerResourceRecordCName -ZoneName '$zone' -Name '([^']+)' -HostNameAlias '([^']+)'") | ForEach-Object { "$($_.Groups[1].Value)=$($_.Groups[2].Value)" }) -join ' '
Check 'Q-103' 'a zone on your own server: one command for every missing name' ($said -eq 'eastus-gas=gas.traffic.test eastus2-gas=eastus2-gas.traffic.test agentserviceapi=agentserviceapi.traffic.test' -and $text -notmatch 'Azure portal') "$said $text"
foreach ($n in $more) { $null = $world.Remove($n) }

# ==== what was given at the start
$wrong = { param([string[]]$Dns = @(), [string[]]$Extra = @(), [string]$Dom = '', [string]$Clu = '') $DnsServer = $Dns; $ExtraName = $Extra; $Domain = $Dom; $ClusterName = $Clu; Get-WrongName }
$Chosen = , '2'; $said = @((& $wrong @('dc1')), (& $wrong @() @('10.0.0.1')), (& $wrong @() @('server1')), (& $wrong @() @() 'contoso..com'), (& $wrong @() @() '' 'a name'), (& $wrong @('10.0.0.1', 'fd00::1') @('a.contoso.com') 'contoso.com' 'clu-1'))
Check 'Q-98' 'a wrong address or name is refused before anything is asked' (($said[0..4] -match '^-(DnsServer|ExtraName|Domain|ClusterName) takes').Count -eq 5 -and -not $said[5]) ($said -join ' | ')
$Chosen = , '5'; $said = & $wrong @('10.0.0.1'); Check 'Q-99' '-DnsServer without part 2 is refused' ($said -match 'belong to part 2') $said
$Domain = ''
