#region PART 2: -FIX AND -WATCHMINUTES ================================================================================
# -Fix repairs what is wrong on this node itself. Every change is shown as a command, and it is done only after a yes. The command
# that takes it back goes into DNS-Undo.ps1 first. The script never changes a DNS server: DNS-To-Ask-For.txt is for its team.
function Get-NameFix($Places) {
    if (@($Findings | Where-Object { $_.Part -eq 2 -and $_.State -ne 'OK' }).Count) {
        @{ Text = 'Clear the memory of the DNS client. Windows forgets its old answers.'; Run = 'Clear-DnsClientCache'; Back = '' }
    }
    Get-HostsFix
    if (Test-Member) {
        Write-Say 'This node is part of a cluster, so its DNS servers stay: Microsoft does not support a change after the deployment.'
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
    $text = "Set the DNS servers of the port with the gateway to: $($want -join ', '). Before: $(if ($old.Count) { $old -join ', ' } else { 'none' })."
    if (-not (Get-DomainName)) { $text += ' Nobody has tested whether they know your domain: -Domain contoso.com does that.' }
    @{ Text = $text
        Run = "$(& $set $index $want); Clear-DnsClientCache"
        Back = $(if ($old.Count -and -not (Test-DhcpDns $index)) { & $set $index $old } else { & $none $index }) }
}
# The lines of the hosts file that hold nothing but names of Microsoft. A line with a name of your own as well is left to you. The file
# is read and written byte by byte (28591 = one character for every byte), so nothing else in it changes, whatever its characters are.
function Get-HostsFix {
    $lines = @(Get-HostsLine | Where-Object { $_.Theirs.Count })
    foreach ($m in @($lines | Where-Object { $_.Theirs.Count -lt $_.Names.Count })) {
        Write-Say "Line $($m.No) of the hosts file has a name of Microsoft and one of your own. Mend it by hand: $($m.Text)"
    }
    $lines = @($lines | Where-Object { $_.Theirs.Count -eq $_.Names.Count })
    if (-not $lines.Count) { return }
    if (([System.IO.File]::ReadAllBytes($HostsFile)[0..1] -join ' ') -in '255 254', '254 255') {
        Write-Say 'The hosts file is saved as Unicode (UTF-16). Save it as plain text, then -Fix can mend its lines.'
        return
    }
    $copy = Join-Path $script:Place 'hosts.before'
    @{ Text = 'Take these lines out of the hosts file. They lead names of Microsoft to a fixed address:'
        More = @($lines | ForEach-Object { "$($_.No): $($_.Text)" })
        Back = "Copy-Item -LiteralPath '$copy' -Destination '$HostsFile' -Force"
        Run = "Copy-Item -LiteralPath '$HostsFile' -Destination '$copy'; `$e = [Text.Encoding]::GetEncoding(28591); `$n = 0; " +
            "`$all = [regex]::Matches(`$e.GetString([IO.File]::ReadAllBytes('$copy')), '[^\r\n]*(\r\n|\r|\n|\z)'); " +
            "`$rest = @(`$all | Where-Object { `$n++; `$n -notin $(@($lines | ForEach-Object { $_.No }) -join ', ') } | ForEach-Object { `$_.Value }); " +
            "[IO.File]::WriteAllBytes('$HostsFile', `$e.GetBytes(-join `$rest))" }
}
# Is this node part of a cluster? It is one also when its cluster service is stopped: then the service still starts by itself, or
# the database of the cluster lies on the disk.
function Test-Member {
    $service = Get-Service ClusSvc @Quiet
    if (-not $service) { return $false }
    if ("$($service.Status)" -ne 'Stopped' -or "$($service.StartType)" -ne 'Disabled') { return $true }
    return Test-Path -LiteralPath (Join-Path $env:SystemRoot 'Cluster\CLUSDB')
}
# Did the DNS servers of a port come from DHCP? Then the way back is to forget the ones that were typed, not to type the old ones.
function Test-DhcpDns([int]$Index) {
    $id = (Get-NetAdapter -InterfaceIndex $Index @Quiet).InterfaceGuid
    if (-not $id) { return $false }
    $set = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$id" @Quiet
    return -not $set.NameServer -and [bool]$set.DhcpNameServer
}
# The DNS servers that the port should have: those of -DnsServer, else the old ones without the dead ones. They are set only when every
# one of them is without a fault: it gives a right address for every name, it knows your domain, and it is no public one.
function Get-WantedServer($Main) {
    $now = @($Main | ForEach-Object { $_.Server } | Select-Object -Unique)
    $alive = @($NameRows | ForEach-Object { $_.Server }) + @(if ($script:Way) { $NameBlind })      # with a proxy, your domain is enough
    $want = @(if ($DnsServer.Count) { $DnsServer } else { $now | Where-Object { $_ -in $alive } })
    if (-not $want.Count -or ($now -join ' ') -eq ($want -join ' ')) { return }
    $sick = @($Findings | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Item })
    $bad = @($want | Where-Object { $_ -notin $alive -or $_ -in $sick -or $_ -match $OpenDns })
    if (-not $bad.Count) { return $want }
    if ($DnsServer.Count) { Write-Say "The servers of -DnsServer are not set on this node, because they have faults of their own: $($bad -join ', ')" }
    else { Write-Say "The dead server stays in the settings for now, because the others have faults of their own: $($bad -join ', ')" }
}

function Invoke-NameFix($Places) {
    if (-not $script:IsAdmin) { Write-Say '-Fix works only in PowerShell as Administrator. Nothing was changed.'; return $false }
    # The service alone counts, also when it is stopped or its commands are missing: a domain controller is no node.
    if (Get-Service DNS @Quiet) { Write-Say '-Fix repairs the settings of a node. This computer is a DNS server, so nothing was changed.'; return $false }
    $fixes = @(Get-NameFix $Places)
    if (-not $fixes.Count) { Write-Say '-Fix: there is nothing to repair on this node.'; return $false }
    $done = 0
    foreach ($f in $fixes) {
        Write-Host ''
        Write-Marked 'FIX   ' $f.Text 'Cyan'
        foreach ($m in @($f.More | Where-Object { $_ })) { Write-Marked '      ' "   $m" 'Cyan' }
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
    $file = Join-Path $script:Place 'DNS-Watch.csv'
    $end = [DateTime]::Now.AddSeconds($Seconds)
    Write-Host ''
    Write-Say "Watching these names until $($end.ToString('HH:mm')), twice a minute. Only changes are shown. Ctrl+C ends it: DNS-Watch.csv keeps them."
    $script:Unwritten = @()
    Add-WatchLine $file 'Time,Server,Name,Now,BreaksAt'
    $seen = [ordered]@{}
    $round = 0
    while ([DateTime]::Now -lt $end) {
        $round++
        $next = [DateTime]::Now.AddSeconds($WatchSeconds)
        foreach ($s in $Servers) { Watch-Server $s @(Get-AskList $s $List) $seen $file }
        while ([DateTime]::Now -lt $next -and [DateTime]::Now -lt $end) { Start-Sleep -Milliseconds 200 }
    }
    Show-Watch @($seen.Values) $round
    if ($script:Unwritten.Count) { Write-Say 'DNS-Watch.csv is open in another program, so some lines are missing in it. Screen.log has them all.' }
}
function Watch-Server([string]$Server, $List, $Seen, [string]$File) {
    $got = Get-DnsTrail $Server @($List | ForEach-Object { $_.Name }) $DnsWait[0..1]
    $state = Get-ServerState $Server $got
    $now = if (-not $state) { 'OK' } elseif ($state -eq 'blind') { 'the server finds out nothing' } else { 'the server is silent' }
    Add-Look $Seen $Server 'any name' $now 'any name' $File ([bool]$script:Way -or $Server -like '*:*')
    if ($state) { return }
    for ($i = 0; $i -lt $List.Count; $i++) {
        $t = $got[$i]
        $now = if (-not $t.Good) { $t.Code } elseif (Get-AddressReason $t $List[$i]) { "address $($t.Ips[0])" } else { 'OK' }
        Add-Look $Seen $Server $t.Name $now $t.At $File (Test-SoftItem $List[$i])
    }
}
# One look at one name. What has changed goes on the screen and into the file. Fell = how often a good name turned bad. Soft = the
# deployment does not need this name from this server: with a proxy, for example.
function Add-Look($Seen, [string]$Server, [string]$Name, [string]$Now, [string]$At, [string]$File, [bool]$Soft) {
    $key = "$Server|$Name"
    if (-not $Seen.Contains($key)) { $Seen[$key] = @{ Server = $Server; Name = $Name; Last = ''; Looks = 0; Bad = 0; Fell = 0; Soft = $Soft } }
    $w = $Seen[$key]
    $before = $w.Last
    $w.Last = $Now
    $w.Looks++
    if ($Now -ne 'OK') { $w.Bad++; if ($before -eq 'OK') { $w.Fell++ } }
    if ($Now -eq $before -or ($Now -eq 'OK' -and -not $before)) { return }
    $time = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')
    Add-WatchLine $File "$time,$Server,$Name,$Now,$At"
    $text = if ($Now -eq 'OK') { 'has a right address again' } else { "has no right address: $Now$(if ($At -ne $Name) { " at $At" })" }
    Write-Marked "$($time.Substring(11))  " "${Server}: $Name $text" $(if ($Now -eq 'OK') { 'Green' } else { 'Red' })
}
# A file that is open in Excel cannot be written. Then the lines wait for the next one, and the watch goes on.
function Add-WatchLine([string]$File, [string]$Line) {
    $script:Unwritten += $Line
    try { Add-Content -LiteralPath $File -Value $script:Unwritten -Encoding UTF8; $script:Unwritten = @() } catch { $null = $_ }
}
# The end of the watch. A name that was bad at first and good from then on was repaired. A name that turned bad is a fault: once is
# a note, more often stops a deployment, when it needs that name. A name that was bad all the time stands in the result of part 2 already.
function Show-Watch($Seen, [int]$Rounds) {
    $some = @($Seen | Where-Object { $_.Bad -and $_.Bad -lt $_.Looks })
    if (-not $some.Count) { Add-Ok "The answers stayed the same in all $Rounds rounds."; return }
    foreach ($g in @($some | Where-Object { -not $_.Fell } | Group-Object { $_.Server })) {
        $names = "$(Get-Many $g.Count 'name') ($(Get-Some @($g.Group | ForEach-Object { $_.Name })))"
        Add-Ok "$($g.Name) was repaired while it was watched: a right address again for $names. Test again: the result above is from before."
    }
    foreach ($g in @($some | Where-Object { $_.Fell } | Group-Object { "$($_.Server)|$($_.Bad)" })) {
        $one = $g.Group[0]
        $names = if ($g.Count -eq 1) { $one.Name } else { "$(Get-Many $g.Count 'name') ($(Get-Some @($g.Group | ForEach-Object { $_.Name })))" }
        $text = "While it was watched, $($one.Server) gave no right answer for $names in $($one.Bad) of $Rounds rounds."
        $hard = $one.Bad -gt 1 -and @($g.Group | Where-Object { -not $_.Soft }).Count
        if ($hard) { Add-Fail $text 'dns-flap' $one.Server } else { Add-Note $text 'dns-flap' $one.Server }
    }
}
$WatchSeconds = 30
#endregion
