#region PART 2: NAMES (DNS): WHAT IS ASKED, AND WHERE =================================================================
# Purpose: every DNS server of this node must give a right address for every name that Azure Local needs. The registration and
# the check before the deployment look them up. One server that does not know one name is enough to stop them.
#
# The names are those of the address table and the ones here. seen = on no list of Microsoft, but a running cluster in East US
# asked for it on 23 December 2026. When such a name fails, it is only a note.
$MoreNames = @'
Need;Name;Port
register;microsoft.com;asked only in DNS
deploy;time.windows.com;123 UDP
seen;eastus-qos.prod.warm.ingest.monitor.core.windows.net;443
seen;westus-mdm.prod.hot.ingest.monitor.core.windows.net;443
seen;cdn.oneget.org;443
'@
$NameRows = @()                               # the result of every name on every DNS server
$NameItems = @()                              # the list of names itself
$NameDead = @()                               # DNS servers without any answer of use
$NameBlind = @()                              # those of them that are there, but find out nothing. They can still know your domain
$Outside = @{}                                # what public DNS says about the names that fail
$OutShut = @{}                                # ways to public DNS that are shut: they are not tried again for the next server

function Get-NameList {
    $out = [ordered]@{}
    $rank = @($NeedShort.Keys)
    $add = {
        param($Name, $Need, $Port, [bool]$Own, [bool]$Gateway)
        $old = $out[$Name]
        if (-not $old) { $out[$Name] = [pscustomobject]@{ Name = $Name; Need = $Need; Port = "$Port"; Own = $Own; Gateway = $Gateway }; return }
        if ($rank.IndexOf($Need) -lt $rank.IndexOf($old.Need)) { $old.Need = $Need }
        if ("$Port" -notin ($old.Port -split ', ')) { $old.Port += ", $Port" }
        $old.Gateway = $old.Gateway -and $Gateway
    }
    foreach ($a in @(Get-Address (Get-Maker))) { & $add $a.Name $a.Need $a.Port ($a.Group -eq 'own') $a.Gateway }
    foreach ($m in @($MoreNames | ConvertFrom-Csv -Delimiter ';')) { & $add $m.Name $m.Need $m.Port $false $false }
    foreach ($n in $ExtraName) { & $add $n 'asked' '' $false $false }
    return @($out.Values)
}

# The DNS servers that are set on this node, with the network port of each. The addresses fec0:0:0:ffff::1 to 3 stand on every
# port without an IPv6 server of its own: they are no servers.
function Get-NameServer {
    $ports = @(Get-NetAdapter @Quiet | Where-Object { "$($_.Status)" -eq 'Up' } | ForEach-Object { $_.ifIndex })
    $gates = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 @Quiet | ForEach-Object { $_.ifIndex })
    foreach ($family in 'IPv4', 'IPv6') {
        foreach ($row in @(Get-DnsClientServerAddress -AddressFamily $family @Quiet)) {
            if ($ports.Count -and $row.InterfaceIndex -notin $ports) { continue }
            foreach ($ip in @($row.ServerAddresses | Where-Object { $_ -and $_ -notlike 'fec0:0:0:ffff::*' })) {
                if ($ip -match '^fe80:[^%]+$') { $ip = "$ip%$($row.InterfaceIndex)" }           # such an address holds only on its own port
                [pscustomobject]@{ Server = "$ip"; Port = "$($row.InterfaceAlias)"; Index = $row.InterfaceIndex; Family = $family
                    Gate = ($row.InterfaceIndex -in $gates) }
            }
        }
    }
}

# What one server is asked for. A public one cannot know names of your own, and they are nobody's business there.
function Get-AskList([string]$Server, $List) { return @($List | Where-Object { $_.Need -ne 'asked' -or $Server -notmatch $OpenDns }) }

function Invoke-Part2 {
    $places = @(Get-NameServer)
    $mine = @($places | ForEach-Object { $_.Server } | Select-Object -Unique)
    $servers = if ($DnsServer.Count) { $DnsServer } else { $mine }
    if (-not $servers.Count) { Add-Fail 'No DNS server is set on this node.' 'dns-set'; return }
    $same = -not @($servers | Where-Object { $_ -notin $mine }).Count -and -not @($mine | Where-Object { $_ -notin $servers }).Count
    if (Test-DnsRole) { $same = $false; Write-Say 'This computer is a DNS server itself. So its own zones and forwarders are tested too.' }
    elseif (-not $same) { Write-Say 'These are not the DNS servers that this computer uses. So its own settings are left out.' }
    $list = @(Get-NameList)
    $script:NameItems = $list
    Write-Say "$($list.Count) names are looked up, three times on every DNS server: $($servers -join ', ')"
    if ($script:Way) { Write-Say 'With a proxy, the proxy looks up the names of Azure. So a name that fails here is only a note. Your domain is no note.' }
    Test-AllNames $places $servers $list $same
    if ($Fix -and (Invoke-NameFix $places)) {
        Write-Say 'Something was changed. So the names are tested again. Only this second result counts.'
        foreach ($f in @($Findings | Where-Object { $_.Part -eq 2 })) { $Findings.Remove($f) }
        $places = @(Get-NameServer)
        if (-not $DnsServer.Count) { $servers = @($places | ForEach-Object { $_.Server } | Select-Object -Unique) }
        Test-AllNames $places $servers $list $true
    }
    Save-NameHistory $servers
    if ($WatchMinutes) { Watch-Name $servers $list (60 * $WatchMinutes) }
}
# A dead server can be only a note: an IPv6 one, or any with a proxy. But when all of them are dead, nothing was tested, and that is never good.
# With a proxy, a server that finds out no name of Azure is good enough: the proxy looks these names up.
function Add-NothingTested([string[]]$Servers) {
    if (@($Findings | Where-Object { $_.State -eq 'FAIL' -and $_.Item -in $Servers }).Count) { return }
    if ($NameBlind.Count -and $script:Way) { return }
    if ($NameBlind.Count) { Add-Fail "No DNS server finds out a name of Azure: $($NameBlind -join ', ')." 'dns-fail' $NameBlind[0]; return }
    Add-Fail 'No DNS server answered, so not one name was tested. A node needs DNS also with a proxy: for its domain and for the cluster.' 'dns-dead'
}
function Test-AllNames($Places, [string[]]$Servers, $List, [bool]$Same) {
    $script:NameRows = @()
    $script:NameDead = @()
    $script:NameBlind = @()
    if ($Same) { Test-NameSettings $Places }
    Test-NameCaught
    foreach ($s in $Servers) { Test-NameServer $s $List }
    if (-not $NameRows.Count) { Add-NothingTested $Servers }
    if (Test-DnsRole) { Show-DnsRole $List }
    if ($Same) { Test-WindowsLookup $List ([bool]@($Servers | Where-Object { $_ -match $OpenDns }).Count) }
    Test-NameDomain $Servers $Same
}

# The settings of this node. What Microsoft asks for: the same DNS servers on every node, each of them knows the domain and the
# internet, and none lies in the ranges that the resource bridge and Kubernetes use for themselves.
$SelfDns = '^127\.|^::1$'
# Google, Cloudflare, Quad9, OpenDNS, Level 3, Neustar, AdGuard, CleanBrowsing, Control D, Comodo, Yandex, and the one of Azure itself.
$OpenDns = '^((8\.8\.[48]\.[48]|1\.[01]\.[01]\.[123]|9\.9\.9\.\d+|149\.112\.112\.\d+|208\.67\.22[02]\.\d+|4\.2\.2\.[1-6]|64\.6\.6[45]\.6|' +
    '156\.154\.7[01]\.\d+|94\.140\.1[45]\.\d+|185\.228\.16[89]\.\d+|76\.76\.(2|10)\.\d+|8\.(26\.56|20\.247)\.\d+|77\.88\.8\.\d+|168\.63\.129\.16)$|' +
    '2001:4860:4860::|2606:4700:4700::|2620:fe::|2620:119:(35|53)::)'
function Test-NameSettings($Places) {
    $before = $Findings.Count
    $own = @(Get-NetIPAddress @Quiet | ForEach-Object { $_.IPAddress })
    foreach ($s in @($Places | ForEach-Object { $_.Server } | Select-Object -Unique)) {
        if ($s -match $SelfDns -or $s -in $own) { Add-Fail "This node asks itself for names ($s), but a node is no DNS server." 'dns-set' $s }
        elseif ($s -match '^10\.(9[6-9]|10\d|11[01]|244)\.') {
            Add-Note "The DNS server $s lies in a range that Kubernetes uses inside of the cluster (10.96.0.0/12 or 10.244.0.0/16)." 'dns-set' $s
        }
        elseif ($s -match $OpenDns) {
            Add-Note "The DNS server $s is a public one. It cannot know your domain, and Microsoft does not support it here." 'dns-set' $s
        }
    }
    if (-not @($Places | Where-Object { $_.Family -eq 'IPv4' }).Count) {
        Add-Note 'Only IPv6 DNS servers are set on this node. The deployment of Azure Local takes IPv4 addresses of DNS servers only.' 'dns-set'
    }
    $names = @($Places | Group-Object Port | ForEach-Object { $_.Name })
    $odd = @($Places | Where-Object { -not $_.Gate })
    if ($odd.Count -and $odd.Count -lt $Places.Count) {
        $some = @($odd | ForEach-Object { "$($_.Port) ($($_.Server))" }) -join ', '
        Add-Note "DNS servers are also set on a network port without a gateway: $some. Windows can ask them too." 'dns-set'
    }
    elseif ($names.Count -gt 1) { Add-Note "DNS servers are set on $($names.Count) network ports: $($names -join ', '). One is enough." 'dns-set' }
    $rule = "$((Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' @Quiet).SearchList)"
    if ($rule) { Add-Note "A group policy sets the list of DNS suffixes ($rule). Microsoft does not support that on Azure Local." 'dns-set' }
    $service = Get-Service Dnscache @Quiet
    if ($service -and "$($service.Status)" -ne 'Running') { Add-Fail 'The service "DNS Client" of Windows does not run.' 'dns-client' }
    if ($Findings.Count -eq $before) { Add-Ok 'The DNS settings of this node are in order.' }
    if (@($Places | ForEach-Object { $_.Server } | Select-Object -Unique).Count -eq 1) {
        Write-Say 'Only one DNS server is set. After the deployment you cannot add a second one: decide this before.'
    }
}
#endregion
