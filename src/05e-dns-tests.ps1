#region PART 2: THE TESTS =============================================================================================
# One DNS server: all names, three times. When it changes its answer from one time to the next, that is a fault too.
function Test-NameServer([string]$Server, $List) {
    $names = @($List | ForEach-Object { $_.Name })
    $rounds = New-Object System.Collections.ArrayList
    foreach ($i in 1..3) {
        $got = Get-DnsTrail $Server $names $(if ($i -eq 1) { $DnsWait } else { $DnsWait[0..1] })
        $null = $rounds.Add($got)
        if (@($got | Where-Object { $_.Code -in 'silent', 'closed' }).Count -gt 20) { break }        # to ask again would only take time
    }
    $tcp = Send-DnsTcp $Server @{ Name = 'microsoft.com'; Type = 'A' }
    if (-not @($rounds[0] | Where-Object { $_.Good -or $_.Code -notin 'silent', 'closed' }).Count) {
        $text = "The DNS server $Server gives no answer."
        if ($rounds[0][0].Code -eq 'closed') { $text = "The computer $Server is there, but it is no DNS server: nothing listens on UDP port 53." }
        if ($tcp.State -eq 'answer') { $text = "The DNS server $Server answers over TCP, but not over UDP: something blocks UDP port 53." }
        if ($script:Way) { Add-Note $text 'dns-dead' $Server } else { Add-Fail $text 'dns-dead' $Server }
        $script:NameDead += $Server
        return
    }
    $rows = @(for ($n = 0; $n -lt $names.Count; $n++) {
            $tries = @(foreach ($r in $rounds) { $r[$n] })
            $bad = @($tries | Where-Object { -not $_.Good })
            [pscustomobject]@{ Server = $Server; Name = $names[$n]; Item = $List[$n]; State = 'OK'; Cause = ''; Why = ''; Bad = $bad.Count; Tries = $tries.Count
                Trail = $(if ($bad.Count) { $bad[-1] } else { $tries[0] }); Ms = [int]($tries | ForEach-Object { $_.Ms } | Measure-Object -Maximum).Maximum }
        })
    $odd = @($rows | Where-Object { $_.Bad -or @($_.Trail.Ips | Where-Object { Test-OddIp $_ }).Count -or "$($_.Trail.Way)" -match 'sinkhole' })
    Find-Outside @($odd | Where-Object { $_.Item.Need -ne 'asked' } | ForEach-Object { $_.Name })
    foreach ($r in $odd) { Set-NameResult $r }
    $script:NameRows += $rows
    Show-NameResult $Server $rows $tcp
    Test-PrivateZone $Server $rows
}

# These zones lie on the way of names of the list, and companies make private zones with the same names. In public DNS the holder is
# always Microsoft. So a server that names another holder has a private zone: names in it are missing sooner or later.
$ArcZones = 'privatelink.his.arc.azure.com', 'privatelink.guestconfiguration.azure.com', 'privatelink.dp.kubernetesconfiguration.azure.com'
$MoreZones = 'privatelink.azure.com', 'privatelink.monitor.azure.com', 'privatelink.obo.arc.azure.com'
function Test-PrivateZone([string]$Server, $Rows) {
    $got = Send-DnsAsk $Server @($ArcZones + $MoreZones | ForEach-Object { @{ Name = $_; Type = 'SOA' } })
    foreach ($g in $got) {
        $own = @($g.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 6 -and $_.Name -eq $g.Name })[0]
        if (-not $own -or $own.Value -match $PublicHolder) { continue }
        # When names are missing in it, the lines above say so already.
        if (@($Rows | Where-Object { $_.State -ne 'OK' -and $_.Trail.Zone -eq $g.Name }).Count) { continue }
        $text = "The DNS server $Server has a private zone $($g.Name), held by $($own.Value). No name is missing in it now."
        if ($g.Name -in $ArcZones) { $text += ' But Azure Local does not support a private link for Azure Arc.' }
        Add-Note $text 'dns-zone' $Server
    }
}

# What one server got right, and every fault once: names with the same reason stand together.
function Show-NameResult([string]$Server, $Rows, $Tcp) {
    $slow = [int]($Rows | ForEach-Object { $_.Ms } | Measure-Object -Maximum).Maximum
    $bad = @($Rows | Where-Object { $_.State -ne 'OK' })
    if (-not $bad.Count) { Add-Ok "The DNS server $Server gives a right address for all $($Rows.Count) names. The slowest one took $slow ms." }
    else {
        $hard = [bool]@($bad | Where-Object { $_.State -eq 'FAIL' }).Count
        $text = "The DNS server $Server gives a right address for $($Rows.Count - $bad.Count) of $($Rows.Count) names."
        Write-Marked $(if ($hard) { 'FAIL  ' } else { 'NOTE  ' }) $text $(if ($hard) { 'Red' } else { 'Yellow' })
        foreach ($g in @($bad | Group-Object State, Cause, Why | Sort-Object { $_.Group[0].State }, { -$_.Count })) {
            $one = $g.Group[0]
            $text = "${Server}: $(Get-NameText $g.Group): $($one.Why)."
            $null = $Findings.Add([pscustomobject]@{ Part = $script:PartNo; State = $one.State; Text = $text; Cause = $one.Cause; Item = $Server })
            Write-Marked '        ' $text $(if ($one.State -eq 'FAIL') { 'Red' } else { 'Yellow' })
        }
    }
    if ($Tcp.State -ne 'answer') { Add-Note "The DNS server $Server answers over UDP, but not over TCP port 53. Long answers need TCP." 'dns-tcp' $Server }
    if ($slow -gt 5000) { Add-Note "The DNS server $Server needed up to $slow ms for one name. Windows waits only a few seconds." 'dns-fail' $Server }
}
# One name with the place where it breaks, or the first names of many.
function Get-NameText($Rows) {
    $t = $Rows[0].Trail
    if ($Rows.Count -eq 1) { return "$($Rows[0].Name)$(if (-not $t.Good -and $t.At -ne $Rows[0].Name) { " breaks at $($t.At)" })" }
    $some = @($Rows | Select-Object -First 4 | ForEach-Object { $_.Name }) -join ', '
    return "$(Get-Many $Rows.Count 'name') ($some$(if ($Rows.Count -gt 4) { ' and more' }))"
}

# Asks an address where nobody can be: 192.0.2.53 is reserved for examples in books. When an answer comes all the same, a device
# on the way answers DNS questions itself. Then a repair on the DNS server may never reach this node.
$NobodyIp = '192.0.2.53'
function Test-NameCaught {
    $said = Send-DnsList $NobodyIp @(@{ Name = 'microsoft.com'; Type = 'A' }) $DnsWait[0]
    $script:Caught = $said[0].State -eq 'answer'
    if (-not $script:Caught) { return }
    Add-Note 'A device between this node and the DNS servers answers DNS questions itself, whatever address is asked.' 'dns-caught'
}

# How Windows itself looks up the names, as the check of Microsoft does it. Its own memory, its rules (NRPT) and the hosts file come
# before every DNS server.
function Get-WindowsAnswer([string[]]$Names) {
    $null = [System.Threading.ThreadPool]::SetMinThreads(64, 64)     # every lookup waits in a thread of its own
    $tasks = @(foreach ($n in $Names) { [System.Net.Dns]::GetHostAddressesAsync($n) })
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    while ($time.ElapsedMilliseconds -lt 30000 -and @($tasks | Where-Object { -not $_.IsCompleted }).Count) { Start-Sleep -Milliseconds 50 }
    $out = @{}
    for ($i = 0; $i -lt $Names.Count; $i++) {
        $out[$Names[$i]] = @(if ("$($tasks[$i].Status)" -eq 'RanToCompletion') { $tasks[$i].Result | ForEach-Object { "$_" } })
    }
    return $out
}
function Test-WindowsLookup($List) {
    $right = @{}
    foreach ($r in $NameRows) { if (-not $right.ContainsKey($r.Name)) { $right[$r.Name] = $r.Trail.Ips } }
    foreach ($r in @($NameRows | Where-Object { $_.State -ne 'OK' })) { $right.Remove($r.Name) }
    $names = @($List | ForEach-Object { $_.Name } | Where-Object { $right.ContainsKey($_) })
    if (-not $names.Count) { return }                                  # no server knows a name: Windows cannot be better
    $said = Get-WindowsAnswer $names
    $gone = @($names | Where-Object { -not $said[$_].Count })
    $odd = { param($Ips) [bool]@($Ips | Where-Object { Test-OddIp $_ }).Count }
    $else = @($names | Where-Object { (& $odd $said[$_]) -and -not (& $odd $right[$_]) })
    if (-not $gone.Count -and -not $else.Count) { Add-Ok "Windows itself finds these names too ($($names.Count))."; return }
    $add = if ($script:Way) { ${function:Add-Note} } else { ${function:Add-Fail} }
    if ($gone.Count) {
        $old = @(Get-DnsClientCache @Quiet | Where-Object { $_.Entry -in $gone -and [int]$_.Status -ne 0 } |
                ForEach-Object { $_.Entry } | Select-Object -Unique)
        $text = "Windows on this node does not find $(Get-Many $gone.Count 'name') that the DNS servers know: "
        $text += "$(@($gone | Select-Object -First 4) -join ', ')$(if ($gone.Count -gt 4) { ' and more' })."
        if ($old.Count) { $text += " For $($old.Count) of them Windows remembers an old answer." }
        & $add $text 'dns-client'
    }
    if ($else.Count) {
        $text = "Windows on this node leads $(Get-Many $else.Count 'name') to another place than the DNS servers: "
        $text += "$($else[0]) = $($said[$else[0]] -join ', ')."
        & $add $text 'dns-client'
    }
    $rules = @(Get-DnsClientNrptPolicy -Effective @Quiet | ForEach-Object { $_.Namespace } | Where-Object { $_ } | Select-Object -Unique)
    if ($rules.Count) { Write-Say "Rules on this node send some names to certain DNS servers (NRPT): $(@($rules | Select-Object -First 6) -join ', ')" }
}

# Your own domain. The check before the deployment asks every DNS server for the name of the domain itself. The join asks for the
# domain controllers. Old entries for the node or the cluster stand in the way: the cluster cannot write its own over them.
function Test-NameDomain([string[]]$Servers, [bool]$Same) {
    $name = $Domain
    $me = Get-CimInstance Win32_ComputerSystem @Quiet
    if (-not $name -and $me.PartOfDomain) { $name = $me.Domain }
    if (-not $name) { Write-Say 'Your domain was not tested. The deployment needs it on every DNS server. Give its name with -Domain contoso.com.'; return }
    $mine = @(if ($Same) { Get-NetIPAddress -AddressFamily IPv4 @Quiet | ForEach-Object { $_.IPAddress } })
    $alive = @($NameRows | ForEach-Object { $_.Server } | Select-Object -Unique)
    foreach ($s in @($Servers | Where-Object { $_ -in $alive })) { Test-DomainOn $s $name $mine }
}
function Test-DomainOn([string]$Server, [string]$Name, [string[]]$Mine) {
    $asks = @(@{ Name = $Name; Type = 'A' }, @{ Name = "_ldap._tcp.dc._msdcs.$Name"; Type = 'SRV' }, @{ Name = "$env:COMPUTERNAME.$Name"; Type = 'A' },
        @{ Name = "no-such-name-$(Get-Random -Maximum 99999).$Name"; Type = 'A' })
    if ($ClusterName) { $asks += @{ Name = "$ClusterName.$Name"; Type = 'A' } }
    $got = Send-DnsAsk $Server $asks
    $row = {
        param($No, $Type)
        @($got[$No].Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq $Type } | ForEach-Object { $_.Value } | Select-Object -Unique)
    }
    $dc = @(& $row 1 33)
    $miss = @(if (-not @(& $row 0 1).Count) { "the name $Name itself" }; if (-not $dc.Count) { "its domain controllers (_ldap._tcp.dc._msdcs.$Name)" })
    if ($miss.Count) { Add-Fail "The DNS server $Server does not know $($miss -join ' and ')." 'dns-domain' $Server; return }
    $trails = Get-DnsTrail $Server @($dc | Select-Object -First 16)
    $lost = @($trails | Where-Object { -not $_.Good } | ForEach-Object { $_.Name })
    if ($lost.Count) { Add-Note "The DNS server $Server knows the domain $Name, but gives no address for: $($lost -join ', ')." 'dns-domain' $Server }
    else { Add-Ok "The DNS server $Server knows the domain $Name and its $($dc.Count) domain controllers." }
    $any = @(& $row 3 1)
    if ($any.Count) {
        Add-Note "The DNS server $Server gives the address $($any[0]) for every name in $Name, also for one that nobody made (entry *)." 'dns-own' $Server
        return
    }
    $node = @(& $row 2 1)
    if ($Mine.Count -and $node.Count -and -not @($node | Where-Object { $_ -in $Mine }).Count) {
        $text = "The DNS server $Server has an old entry for this node: $env:COMPUTERNAME = $($node -join ', ')."
        Add-Note "$text The node does not have this address." 'dns-own' $Server
    }
    if (-not $ClusterName) { return }
    $cluster = @(& $row 4 1)
    if ($cluster.Count) {
        $text = "The DNS server $Server has an entry for the cluster already: $ClusterName = $($cluster -join ', ')."
        Add-Note "$text It must be the address that the new cluster gets." 'dns-own' $Server
    }
    else { Add-Ok "The DNS server $Server has no old entry for the cluster $ClusterName. Only a deployment without a domain needs one before it starts." }
}
#endregion
