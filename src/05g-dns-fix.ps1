#region PART 2: -FIX AND -WATCHMINUTES ================================================================================
# -Fix repairs what is wrong on this node itself. Every change is shown as a command, and it is done only after a yes. The command
# that takes it back goes into DNS-Undo.ps1 first. The script never changes a DNS server: DNS-To-Ask-For.txt is for its team.
function Get-NameFix($Places) {
    if (@($Findings | Where-Object { $_.Part -eq 2 -and $_.State -ne 'OK' }).Count) {
        @{ Text = 'Clear the memory of the DNS client. Windows forgets its old answers.'; Run = 'Clear-DnsClientCache'; Back = '' }
    }
    if (@(Get-HostsLine).Count) {
        $copy = Join-Path $script:Place 'hosts.before'
        $keep = "Where-Object { `$_ -match '^\s*#' -or `$_ -notmatch '$HostsWords' }"
        @{ Text = 'Take the lines with names of Microsoft out of the hosts file.'; Back = "Copy-Item -LiteralPath '$copy' -Destination '$HostsFile' -Force"
            Run = "Copy-Item -LiteralPath '$HostsFile' -Destination '$copy'; " +
                "Set-Content -LiteralPath '$HostsFile' -Value @(Get-Content -LiteralPath '$copy' | $keep)" }
    }
    if ("$((Get-Service ClusSvc @Quiet).Status)" -eq 'Running') {
        Write-Say 'This node is part of a running cluster, so its DNS servers stay: Microsoft does not support a change after the deployment.'
        return
    }
    $set = { param($Index, $To) "Set-DnsClientServerAddress -InterfaceIndex $Index -ServerAddresses $(@($To | ForEach-Object { "'$_'" }) -join ', ')" }
    $none = { param($Index) "Set-DnsClientServerAddress -InterfaceIndex $Index -ResetServerAddresses" }
    $main = @($Places | Where-Object { $_.Gate -and $_.Family -eq 'IPv4' })
    foreach ($g in @($Places | Where-Object { -not $_.Gate -and $_.Family -eq 'IPv4' -and $main.Count } | Group-Object Index)) {
        @{ Text = "Take the DNS servers off the port $($g.Group[0].Port). It has no gateway."; Run = (& $none $g.Name)
            Back = (& $set $g.Name @($g.Group | ForEach-Object { $_.Server })) }
    }
    $want = @(Get-WantedServer $main)
    if (-not $want.Count) { return }
    $ways = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 @Quiet | ForEach-Object { $_.ifIndex })
    $index = @(@($main | ForEach-Object { $_.Index }) + $ways)[0]
    if (-not $index) { return }
    $old = @($main | Where-Object { $_.Index -eq $index } | ForEach-Object { $_.Server })
    @{ Text = "Set the DNS servers of the port with the gateway to: $($want -join ', '). Before: $(if ($old.Count) { $old -join ', ' } else { 'none' })"
        Run = "$(& $set $index $want); Clear-DnsClientCache"
        Back = $(if ($old.Count -and -not (Test-DhcpDns $index)) { & $set $index $old } else { & $none $index }) }
}
# Did the DNS servers of a port come from DHCP? Then the way back is to forget the ones that were typed, not to type the old ones.
function Test-DhcpDns([int]$Index) {
    $id = (Get-NetAdapter -InterfaceIndex $Index @Quiet).InterfaceGuid
    if (-not $id) { return $false }
    $set = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$id" @Quiet
    return -not $set.NameServer -and [bool]$set.DhcpNameServer
}
# The DNS servers that the port should have: those of -DnsServer when they are without a fault, else the old ones without the dead ones.
function Get-WantedServer($Main) {
    $now = @($Main | ForEach-Object { $_.Server } | Select-Object -Unique)
    $alive = @($NameRows | ForEach-Object { $_.Server } | Select-Object -Unique)
    if (-not $DnsServer.Count) {
        $live = @($now | Where-Object { $_ -in $alive })
        if ($live.Count -and $live.Count -lt $now.Count) { return $live }
        return
    }
    $bad = @($DnsServer | Where-Object { $s = $_; $s -notin $alive -or @($NameRows | Where-Object { $_.Server -eq $s -and $_.State -eq 'FAIL' }).Count })
    if ($bad.Count) { Write-Say "The servers of -DnsServer are not set on this node, because they have faults of their own: $($bad -join ', ')"; return }
    if (($now -join ' ') -ne ($DnsServer -join ' ')) { return $DnsServer }
}

function Invoke-NameFix($Places) {
    if (-not $script:IsAdmin) { Write-Say '-Fix works only in PowerShell as Administrator. Nothing was changed.'; return $false }
    if (Test-DnsRole) { Write-Say '-Fix repairs the settings of a node. This computer is a DNS server, so nothing was changed.'; return $false }
    $fixes = @(Get-NameFix $Places)
    if (-not $fixes.Count) { Write-Say '-Fix: there is nothing to repair on this node.'; return $false }
    $done = 0
    foreach ($f in $fixes) {
        Write-Host ''
        Write-Marked 'FIX   ' $f.Text 'Cyan'
        Write-Marked '      ' " $($f.Run)"
        $said = try { Read-Host '        Do this now? [y/N]' } catch { '' }
        if ("$said" -notmatch '^\s*(y|yes)\s*$') { Write-Marked '      ' 'It stays as it was.'; continue }
        try {
            if ($f.Back) { Add-Content -LiteralPath (Join-Path $script:Place 'DNS-Undo.ps1') -Value $f.Back -Encoding UTF8 }
            $null = & ([scriptblock]::Create($f.Run))
            $done++
            Write-Marked '      ' $(if ($f.Back) { 'Done. DNS-Undo.ps1 takes it back.' } else { 'Done.' })
        }
        catch { Write-Marked '      ' "This did not work: $(Get-ErrorText $_)" 'Red' }
    }
    Write-Host ''
    return [bool]$done
}

# -WatchMinutes looks up all names twice a minute and shows only what changes. So a fault that comes and goes is caught before the
# deployment meets it. Every change goes into DNS-Watch.csv at once: Ctrl+C loses nothing.
function Watch-Name([string[]]$Servers, $List, [double]$Seconds) {
    $names = @($List | ForEach-Object { $_.Name })
    $file = Join-Path $script:Place 'DNS-Watch.csv'
    $end = [DateTime]::Now.AddSeconds($Seconds)
    Write-Host ''
    Write-Say "Watching these names until $($end.ToString('HH:mm')), twice a minute. Only changes are shown. Ctrl+C ends it: DNS-Watch.csv keeps them."
    Set-Content -LiteralPath $file -Value 'Time,Server,Name,Now,BreaksAt' -Encoding UTF8
    $last = @{}; $count = @{}; $round = 0
    while ([DateTime]::Now -lt $end) {
        $round++
        $next = [DateTime]::Now.AddSeconds($WatchSeconds)
        foreach ($s in $Servers) {
            $got = Get-DnsTrail $s $names $DnsWait[0..1]
            $alive = [bool]@($got | Where-Object { $_.Good -or $_.Code -notin 'silent', 'closed' }).Count
            Write-Change $s @{ Name = 'any name'; Good = $alive; Code = 'the server is silent'; At = 'any name' } $last $count $file
            if ($alive) { foreach ($t in $got) { Write-Change $s $t $last $count $file } }
        }
        while ([DateTime]::Now -lt $next -and [DateTime]::Now -lt $end) { Start-Sleep -Milliseconds 200 }
    }
    $some = @($count.Keys | Where-Object { $count[$_] -lt $round } | Sort-Object)
    if (-not $some.Count) { Add-Ok "The answers stayed the same in all $round rounds."; return }
    foreach ($k in $some) {
        $text = "While it was watched, $($k -replace '\|', ' gave no right answer for ') in $($count[$k]) of $round rounds."
        if ($count[$k] -gt 1) { Add-Fail $text 'dns-flap' } else { Add-Note $text 'dns-flap' }
    }
}
function Write-Change([string]$Server, $Trail, $Last, $Count, [string]$File) {
    $key = "$Server|$($Trail.Name)"
    $now = if ($Trail.Good) { 'OK' } else { $Trail.Code }
    if (-not $Trail.Good) { $Count[$key] = 1 + $Count[$key] }
    $before = if ($Last[$key]) { $Last[$key] } else { 'OK' }
    $Last[$key] = $now
    if ($now -eq $before) { return }
    $time = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')
    Add-Content -LiteralPath $File -Value "$time,$Server,$($Trail.Name),$now,$($Trail.At)" -Encoding UTF8
    $text = if ($Trail.Good) { 'has an address again' } else { "has no address: $now$(if ($Trail.At -ne $Trail.Name) { " at $($Trail.At)" })" }
    Write-Marked "$($time.Substring(11))  " "${Server}: $($Trail.Name) $text" $(if ($Trail.Good) { 'Green' } else { 'Red' })
}
$WatchSeconds = 30
#endregion
