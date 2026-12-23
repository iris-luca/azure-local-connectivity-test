#region PART 2: THE TESTS =============================================================================================
# One DNS server: all names, three times. When it changes its answer from one time to the next, that is a fault too.
function Test-NameServer([string]$Server, $List) {
    $all = $List.Count
    $List = @(Get-AskList $Server $List)
    if ($List.Count -lt $all) { Write-Say "$Server is a public DNS server, so it is not asked for names of your own." }
    $names = @($List | ForEach-Object { $_.Name })
    $rounds = New-Object System.Collections.ArrayList
    foreach ($i in 1..3) {
        $got = Get-DnsTrail $Server $names $(if ($i -eq 1) { $DnsWait } else { $DnsWait[0..1] })
        $null = $rounds.Add($got)
        if (-not (Test-AnyUse $got) -or @($got | Where-Object { $_.Code -in $DnsMute }).Count -gt 20) { break }      # to ask again would only take time
    }
    $tcp = Send-DnsTcp $Server $KnownAsk
    $state = Get-ServerState $Server @($rounds | ForEach-Object { $_ })
    if ($state) { Add-DeadServer $Server $state $tcp; return }
    $rows = @(for ($n = 0; $n -lt $names.Count; $n++) { New-NameRow $Server $List[$n] @(foreach ($r in $rounds) { $r[$n] }) })
    $odd = @($rows | Where-Object { $_.Bad })
    Find-Outside @($odd | Where-Object { $_.Item.Need -ne 'asked' } | ForEach-Object { $_.Name })
    foreach ($r in $odd) { Set-NameResult $r }
    $script:NameRows += $rows
    Show-NameResult $Server $rows $tcp
    Test-PrivateZone $Server $rows
}

# One name on one server, out of all tries. A wrong address counts as bad, also when it comes only once. Of the tries without an
# address, the one with an answer says more than silence: a slow server gives its reason only when it has the time.
function New-NameRow([string]$Server, $Item, $Tries) {
    $no = @($Tries | Where-Object { -not $_.Good })
    $wrong = @($Tries | Where-Object { $_.Good -and (Get-AddressReason $_ $Item) })
    $best = @(@($no | Where-Object { $_.Code -notin $DnsMute }) + $no + $wrong + $Tries)[0]
    $slow = [int]($Tries | ForEach-Object { $_.Ms } | Measure-Object -Maximum).Maximum
    return [pscustomobject]@{ Server = $Server; Name = $Item.Name; Item = $Item; State = 'OK'; Cause = ''; Why = ''; Trail = $best
        Bad = $no.Count + $wrong.Count; Tries = $Tries.Count; Ms = $slow }
}

# A server without any answer of use is one fault of its own, not a fault of every name.
function Add-DeadServer([string]$Server, [string]$State, $Tcp) {
    $script:NameDead += $Server
    $text = "The DNS server $Server gives no answer."
    $cause = 'dns-dead'
    if ($State -eq 'blind') { $script:NameBlind += $Server; $text = Get-BlindText "The DNS server $Server"; $cause = 'dns-fail' }
    elseif ($Tcp.State -eq 'answer') { $text = "The DNS server $Server answers over TCP, but not over UDP: something blocks UDP port 53." }
    elseif ($State -eq 'closed') { $text = "The computer $Server is there, but it is no DNS server: nothing listens on UDP port 53." }
    elseif ($State -eq 'noway') { $text = "This computer has no way to the DNS server ${Server}: no gateway or route leads there." }
    $v6 = $Server -like '*:*'
    if ($v6) { $text += ' The check of Microsoft asks only the IPv4 servers. But Windows asks this one too, and waits for it.' }
    Add-Finding $(if ($v6 -or $script:Way) { 'NOTE' } else { 'FAIL' }) $text $cause $Server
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
    return "$(Get-Many $Rows.Count 'name') ($(Get-Some @($Rows | ForEach-Object { $_.Name })))"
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
function Test-WindowsLookup($List, [bool]$Public) {
    if ($Public) { $List = @($List | Where-Object { $_.Need -ne 'asked' }) }          # Windows could ask the public server for them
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
        $text += "$(Get-Some $gone)."
        if ($old.Count) { $text += " For $($old.Count) of them Windows remembers an old answer." }
        & $add $text 'dns-client'
    }
    if ($else.Count) {
        $text = "Windows on this node leads $(Get-Many $else.Count 'name') to another place than the DNS servers: "
        $text += "$($else[0]) = $($said[$else[0]] -join ', ')."
        $lines = @(Get-HostsLine | Where-Object { @($_.Names | Where-Object { $_ -in $else }).Count } | ForEach-Object { $_.No })
        if ($lines.Count) { $text += " Its hosts file says so in line $($lines -join ', ')." }
        & $add $text 'dns-client'
    }
    $rules = @(Get-DnsClientNrptPolicy -Effective @Quiet | ForEach-Object { $_.Namespace } | Where-Object { $_ } | Select-Object -Unique)
    if ($rules.Count) { Write-Say "Rules on this node send some names to certain DNS servers (NRPT): $(@($rules | Select-Object -First 6) -join ', ')" }
}

# Your own domain. The check before the deployment asks every DNS server for the name of the domain itself. The join asks for the
# domain controllers. Old entries for the node or the cluster stand in the way: the cluster cannot write its own over them.
function Get-DomainName {
    if ($Domain) { return $Domain }
    $me = Get-CimInstance Win32_ComputerSystem @Quiet
    if ($me.PartOfDomain) { return $me.Domain }
}
function Test-NameDomain([string[]]$Servers, [bool]$Same) {
    $name = Get-DomainName
    if (-not $name) { Write-Say 'Your domain was not tested. The deployment needs it on every DNS server. Give its name with -Domain contoso.com.'; return }
    $mine = @(if ($Same) { Get-NetIPAddress -AddressFamily IPv4 @Quiet | ForEach-Object { $_.IPAddress } })
    foreach ($s in @($Servers | Where-Object { $_ -notin $NameDead -or $_ -in $NameBlind })) {
        if ($s -notmatch $OpenDns) { Test-DomainOn $s $name $mine; continue }
        Add-Fail "The DNS server $s is a public one. It cannot know your domain $name, so it was not asked for it." 'dns-domain' $s
    }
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
    # A big domain has a long list of domain controllers. It does not fit into UDP.
    if (@($got[0], $got[1] | Where-Object { $_.State -eq 'cut' }).Count) {
        Add-Fail "The DNS server $Server knows the domain $Name, but its answer is too long for UDP, and it does not answer over TCP port 53." 'dns-tcp' $Server
        return
    }
    $dc = @(& $row 1 33)
    $code = {
        param($No)
        if ($got[$No].State -ne 'answer') { return $got[$No].State }
        if ($got[$No].Reply.Code -eq 'NOERROR') { 'no entry' } else { $got[$No].Reply.Code }
    }
    $miss = @(if (-not @(& $row 0 1).Count) { "the name $Name itself ($(& $code 0))" }
        if (-not $dc.Count) { "its domain controllers (_ldap._tcp.dc._msdcs.$Name, $(& $code 1))" })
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
