# The world of the DNS checks. DNS servers on 127.0.1.x play the faults (fake-dns.ps1), and no real DNS server is asked. Every address of the
# good case is a public one. dns-checks.ps1 needs only this file, the others dns-node.ps1 as well.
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

$zone = 'privatelink.guestconfiguration.azure.com'
$corp = @{ 'corp.test' = 'A 10.0.0.1'; '_ldap._tcp.dc._msdcs.corp.test' = 'SRV dc1.corp.test dc2.corp.test'; 'dc1.corp.test' = 'A 10.0.0.1'; 'dc2.corp.test' = 'A 10.0.0.2'; '*.corp.test' = 'NX corp.test dc1.corp.test' }

# ---- a node: one port with a gateway, and one without a link. $made counts what -Fix would have changed.
$spot = { param($Server, $Port = 'Mgmt', $Index = 7, [bool]$Gate = $true) [pscustomobject]@{ Server = $Server; Port = $Port; Index = $Index; Family = 'IPv4'; Gate = $Gate } }
function Get-NetIPAddress { [CmdletBinding()] param($AddressFamily, $InterfaceIndex) [pscustomobject]@{ IPAddress = '10.0.0.15' } }
function Get-NetAdapter { [CmdletBinding()] param($InterfaceIndex) [pscustomobject]@{ Status = 'Up'; ifIndex = 7 }; [pscustomobject]@{ Status = 'Disconnected'; ifIndex = 8 } }
function Get-NetRoute { [CmdletBinding()] param($DestinationPrefix, $AddressFamily) [pscustomobject]@{ ifIndex = 7 } }
function Get-DnsClientServerAddress { [CmdletBinding()] param($AddressFamily)
    if ("$AddressFamily" -eq 'IPv6') { [pscustomobject]@{ InterfaceIndex = 7; InterfaceAlias = 'Mgmt'; ServerAddresses = @('fec0:0:0:ffff::1') }; return }
    [pscustomobject]@{ InterfaceIndex = 7; InterfaceAlias = 'Mgmt'; ServerAddresses = @($dnsNow) }; [pscustomobject]@{ InterfaceIndex = 8; InterfaceAlias = 'Old'; ServerAddresses = @('198.51.100.1') } }
$script:Place = Join-Path $temp 'dns'; $Folder = $script:Place; $null = New-Item -ItemType Directory -Path $script:Place -Force
$inCluster = $false; $wasCluster = ''; $isDns = $false; $HostsFile = Join-Path $temp 'hosts'; Set-Content -LiteralPath $HostsFile -Value '# nothing'
function Get-Service { [CmdletBinding()] param($Name) $on = $Name -eq 'Dnscache' -or ($Name -eq 'ClusSvc' -and $inCluster) -or ($Name -eq 'DNS' -and $isDns)
    if ($on) { [pscustomobject]@{ Status = 'Running'; StartType = 'Automatic' } } elseif ($Name -eq 'ClusSvc' -and $wasCluster) { [pscustomobject]@{ Status = 'Stopped'; StartType = $wasCluster } } }
function Set-DnsClientServerAddress { param($InterfaceIndex, $ServerAddresses, [switch]$ResetServerAddresses) $script:dnsNow = @($ServerAddresses | Where-Object { $_ }); $null = $made.Add("set $InterfaceIndex $($ServerAddresses -join ' ')") }
function Clear-DnsClientCache { $null = $made.Add('clear') }
function Read-Host { param($Prompt) if ($answers.Count) { return $answers.Dequeue() }; return '' }
$made = New-Object System.Collections.ArrayList; $answers = New-Object System.Collections.Queue
Assert-StandIn 'Get-NetIPAddress', 'Get-NetAdapter', 'Get-NetRoute', 'Get-DnsClientServerAddress', 'Set-DnsClientServerAddress', 'Clear-DnsClientCache', 'Get-Service', 'Read-Host'
