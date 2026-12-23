#region PART 1: THIS NODE =============================================================================================
# Purpose: is the node itself in order? Without an address, a gateway and one way out, every other test fails.
function Invoke-Part1 {
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Write-Say "$env:COMPUTERNAME, $($os.ProductName) $($os.DisplayVersion), build $($os.CurrentBuild).$($os.UBR), PowerShell $($PSVersionTable.PSVersion)"
    if (-not $script:IsAdmin) { Add-Note 'Not started as Administrator. The tests run, but some settings of the node stay unread.' }
    $ports = @(Get-NetAdapter @Quiet | Where-Object { "$($_.Status)" -eq 'Up' } | Sort-Object Name)
    $ways = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 @Quiet | Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric })
    foreach ($p in $ports) {
        $ip = @(Get-NetIPAddress -InterfaceIndex $p.ifIndex -AddressFamily IPv4 @Quiet)
        $dns = @(Get-DnsClientServerAddress -InterfaceIndex $p.ifIndex -AddressFamily IPv4 @Quiet | ForEach-Object { $_.ServerAddresses })
        $vlan = "$(@(Get-NetAdapterAdvancedProperty -Name $p.Name -RegistryKeyword 'VLANID' @Quiet | ForEach-Object { $_.RegistryValue }) -join '')"
        $gate = @($ways | Where-Object { $_.ifIndex -eq $p.ifIndex } | ForEach-Object { $_.NextHop })
        $text = "$($p.Name): "
        $text += if ($ip.Count) { @($ip | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join ' ' } else { 'no address' }
        if ($gate.Count) { $text += ", gateway $($gate -join ' ')" }
        if ($dns.Count) { $text += ", DNS $($dns -join ' ')" }
        if ($vlan -and $vlan -ne '0') { $text += ", VLAN $vlan" }
        Write-Say "$text, $($p.LinkSpeed)"
    }
    Test-WayOut $ways
    Test-OwnWall
    Test-HostsFile
}

# One gateway, on one network port, and it answers.
function Test-WayOut($Ways) {
    $nets = @($Ways | ForEach-Object { $_.ifIndex } | Select-Object -Unique)
    if (-not $Ways.Count) { Add-Fail 'No network port has a gateway. This node cannot leave its own network.' 'node-net'; return }
    if ($nets.Count -gt 1) {
        Add-Fail "$($nets.Count) network ports have a gateway. The answers can come back on the wrong port, and Azure Local allows only one." 'node-net'
    }
    $main = $Ways[0]
    $gate = $main.NextHop
    $mine = @(Get-NetIPAddress -InterfaceIndex $main.ifIndex -AddressFamily IPv4 @Quiet | ForEach-Object { $_.IPAddress })
    $script:From = @($mine | Where-Object { $_ -notlike '169.254.*' })[0]
    if (-not $script:From) { Add-Fail "The network port with the gateway has no address of its own ($($main.InterfaceAlias))." 'node-net'; return }
    if ($gate -eq '0.0.0.0') { Add-Ok "This node goes out from $script:From through $($main.InterfaceAlias)."; return }
    $ping = Send-Ping $gate 32
    $known = @(Get-NetNeighbor -InterfaceIndex $main.ifIndex -IPAddress $gate @Quiet | Where-Object { "$($_.State)" -notin 'Unreachable', 'Incomplete' })
    if ($ping) {
        Add-Ok "The gateway $gate answers. This node goes out from $script:From."
        if (-not (Send-Ping $gate 1472)) {
            Add-Note 'The gateway answers small packets, but none of the full size (1500 bytes). Look at the MTU of this network.'
        }
    }
    elseif ($known.Count) { Add-Note "The gateway $gate is there, but it does not answer a ping. Microsoft asks for ICMP from the nodes to their gateway." }
    else { Add-Fail "The gateway $gate does not answer at all. This node uses the address $script:From." 'node-net' }
}
function Send-Ping([string]$Target, [int]$Size) {
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($i in 1..2) {
            $back = $ping.Send($Target, 1500, (New-Object byte[] $Size), (New-Object System.Net.NetworkInformation.PingOptions 64, $true))
            if ("$($back.Status)" -eq 'Success') { return $true }
        }
        return $false
    }
    catch { return $false }
    finally { $ping.Dispose() }
}

# The firewall of Windows itself: does it forbid outgoing connections?
function Test-OwnWall {
    $shut = @(Get-NetFirewallProfile -PolicyStore ActiveStore @Quiet |
            Where-Object { "$($_.Enabled)" -eq 'True' -and "$($_.DefaultOutboundAction)" -eq 'Block' } | ForEach-Object { $_.Name })
    if ($shut.Count) {
        Add-Fail "The firewall of Windows blocks everything that goes out and has no rule of its own (profile $($shut -join ', '))." 'node-wall'
    }
    $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Direction Outbound -Action Block -Enabled True @Quiet)
    if ($rules.Count) {
        $some = @($rules | Select-Object -First 5 | ForEach-Object { $_.DisplayName }) -join '; '
        Add-Note "Rules of the Windows firewall that block outgoing connections: $($rules.Count), such as $some" 'node-wall'
    }
    if (-not $shut.Count -and -not $rules.Count) { Add-Ok 'The firewall of Windows blocks nothing that goes out.' }
}

# The hosts file wins over DNS. An old entry for a name of Microsoft leads to a wrong server.
$HostsFile = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$HostsWords = 'microsoft|azure|windows|digicert|globalsign|msft|visualstudio'
function Get-HostsLine([switch]$All) {
    $lines = @(Get-Content -LiteralPath $HostsFile @Quiet | ForEach-Object { ($_ -replace '#.*', '').Trim() } | Where-Object { $_ })
    return @($lines | Where-Object { $All -or $_ -match $HostsWords })
}
function Test-HostsFile {
    $lines = @(Get-HostsLine -All)
    $bad = @(Get-HostsLine)
    if ($bad.Count) { Add-Fail "The hosts file has $($bad.Count) entries for names of Microsoft: $(@($bad | Select-Object -First 3) -join '; ')" 'node-hosts' }
    elseif ($lines.Count) { Add-Note "The hosts file has $($lines.Count) entries, none for a name of Microsoft." }
    else { Add-Ok 'The hosts file is empty.' }
}
#endregion
