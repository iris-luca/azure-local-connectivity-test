#region PART 2: NAMES (DNS) ===========================================================================================
# Purpose: every DNS server that is set on the node must answer, and give public addresses for the names of Azure. The
# registration checks every server, also the second and the third one that nobody notices in daily work.
$DnsNames = 'login.microsoftonline.com', 'management.azure.com', 'gbl.his.arc.azure.com', 'eastus-gas.guestconfiguration.azure.com',
    'hciarcvmscontainerregistry.azurecr.io'
function Invoke-Part2 {
    $up = @(Get-NetAdapter @Quiet | Where-Object { $_.Status -eq 'Up' } | ForEach-Object { $_.ifIndex })
    $servers = @(Get-DnsClientServerAddress -AddressFamily IPv4 @Quiet | Where-Object { -not $up.Count -or $_.InterfaceIndex -in $up } |
            ForEach-Object { $_.ServerAddresses } | Where-Object { $_ } | Select-Object -Unique)
    if (-not $servers.Count) { Add-Fail 'No DNS server is set on this node.' 'dns-dead'; return }
    if ($script:Way) { Write-Say 'With a proxy, the proxy looks up the names of Azure. The DNS servers matter for the proxy and for your domain.' }
    foreach ($server in $servers) { Test-DnsServer $server }
    if (-not $script:Way) { Test-ArcNames }
}

# Asks one server for five names of Azure.
function Test-DnsServer([string]$Server) {
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $none = New-Object System.Collections.ArrayList
    $dead = 0
    foreach ($name in $DnsNames) {
        try {
            $got = @(Resolve-DnsName -Name $name -Type A -Server $Server -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop | Where-Object { $_.IPAddress })
            if (-not $got.Count) { $null = $none.Add($name) }
        }
        catch {
            # 9003 = the server says that the name does not exist. 1460 and the like = no answer.
            if ("$($_.Exception.NativeErrorCode)" -in '9003', '9501', '9002', '9005') { $null = $none.Add($name) } else { $dead++; if ($dead -ge 2) { break } }
        }
    }
    $ms = [Math]::Round($time.ElapsedMilliseconds / $DnsNames.Count)
    $tcp = Test-Port $Server 53
    if ($dead -ge 2) {
        $text = "The DNS server $Server gives no answer."
        if ($script:Way) { Add-Note $text 'dns-dead' $Server } else { Add-Fail $text 'dns-dead' $Server }
        return
    }
    if ($none.Count) {
        $text = "The DNS server $Server does not know $($none.Count) of $($DnsNames.Count) names: $($none -join ', ')"
        if ($script:Way) { Add-Note $text } else { Add-Fail $text 'dns-name' $Server }
        return
    }
    Add-Ok "The DNS server $Server knows all $($DnsNames.Count) names (about $ms ms each)."
    if ($tcp -ne 'open') { Add-Note "The DNS server $Server answers on UDP, but not on TCP port 53. Long answers need TCP." }
}

# The names of Azure Arc must lead to public addresses: Azure Local does not support an Azure Arc private link scope.
function Test-ArcNames {
    $names = 'gbl.his.arc.azure.com', 'eastus-gas.guestconfiguration.azure.com', 'eastus.dp.kubernetesconfiguration.azure.com'
    $known = 0
    $inside = @(foreach ($name in $names) {
            $ip = @(Resolve-DnsName -Name $name -Type A -DnsOnly @Quiet | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
            if ($ip.Count) { $known++ }
            if (@($ip | Where-Object { Test-PrivateIp $_ }).Count) { "$name = $($ip -join ', ')" }
        })
    if ($inside.Count) { Add-Fail "Names of Azure Arc lead to private addresses: $($inside -join '; ')" 'dns-private' }
    elseif ($known -eq $names.Count) { Add-Ok 'The names of Azure Arc lead to public addresses.' }
    else { Write-Say "Only $known of $($names.Count) names of Azure Arc gave an address, so it is not known whether they lead to public ones." }
}
#endregion

#region PART 3: CLOCK =================================================================================================
# Purpose: a sign-in at Azure and at the domain is refused when the clock is wrong. Five minutes are the limit.
function Invoke-Part3 {
    $source = 'only an administrator can read it'
    if ($script:IsAdmin) { $source = ("$(& w32tm.exe /query /source)" -replace '\s+', ' ').Trim() }
    Write-Say "This node says: $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss')) UTC. Its time source: $source"
    $ntp = Get-NtpOffset 'time.windows.com'
    if ($null -ne $ntp) { Write-Clock $ntp 'time.windows.com' }
    else {
        $web = @(Invoke-Probe @([pscustomobject]@{ Name = 'www.msftconnecttest.com'; Port = 80; Tls = $false; Path = '/connecttest.txt' }))[0]
        if ($null -ne $web.Clock) { Write-Clock $web.Clock 'a web server of Microsoft' }
        Add-Note ('time.windows.com does not answer on port 123 (UDP). That is fine when your nodes use a time server of your own. ' +
            'Then enter it in the deployment: the resource bridge needs it too.')
        if ($null -eq $web.Clock) { Add-Note 'No clock outside could be asked, so the time of this node is not checked.' }
    }
    if ($source -match 'Local CMOS|Free-running|0x80070426') { Add-Note 'No time server is in use on this node. Its clock will drift.' 'clock' }
}
function Write-Clock([double]$Offset, [string]$Who) {
    $off = [Math]::Abs($Offset)
    $text = if ($off -lt 2) { "The clock of this node is right. It was compared with $Who." }
    else { "The clock of this node and $Who differ by $([Math]::Round($off)) seconds." }
    if ($off -gt 240) { Add-Fail $text 'clock' } elseif ($off -gt 30) { Add-Note $text 'clock' } else { Add-Ok $text }
}

# Asks a time server (NTP, UDP port 123) and gives the difference in seconds, or nothing when it does not answer.
function Get-NtpOffset([string]$Server, [int]$Port = 123) {
    foreach ($i in 1..2) {
        $sent = [DateTime]::UtcNow
        $got = Read-Ntp $Server $Port
        $back = [DateTime]::UtcNow
        if (-not $got -or $got.Length -lt 48) { continue }
        # Bytes 40 to 47: when the server answered, in seconds since 1900 and parts of a second
        $whole = ([uint64]$got[40] * 16777216) + ([uint64]$got[41] * 65536) + ([uint64]$got[42] * 256) + $got[43]
        $rest = (([uint64]$got[44] * 16777216) + ([uint64]$got[45] * 65536)) / 4294967296
        if ($whole -eq 0) { continue }
        $their = (New-Object DateTime 1900, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)).AddSeconds($whole + $rest)
        return ($sent.AddTicks([long](($back - $sent).Ticks / 2)) - $their).TotalSeconds
    }
    return $null
}
function Read-Ntp([string]$Server, [int]$Port) {
    $udp = New-Object System.Net.Sockets.UdpClient
    $ask = New-Object byte[] 48
    $ask[0] = 0x23                                         # version 4, client
    try {
        $udp.Client.ReceiveTimeout = 3000
        $udp.Connect($Server, $Port)
        $null = $udp.Send($ask, 48)
        $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        return $udp.Receive([ref]$from)
    }
    catch { return $null }                                 # only the network can fail in here: no answer
    finally { $udp.Dispose() }
}
#endregion
