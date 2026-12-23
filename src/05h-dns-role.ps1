#region PART 2: ON THE DNS SERVER ITSELF ==============================================================================
# Started on a Windows DNS server, the script reads its settings as well. So it can say which of its own zones hides a name, and
# which of its forwarders does not know one. It only reads.
function Test-DnsRole {
    return "$((Get-Service DNS @Quiet).Status)" -eq 'Running' -and [bool](Get-Command Get-DnsServerZone @Quiet)
}
function Show-DnsRole($List) {
    $names = @($List | Where-Object { $_.Need -ne 'asked' } | ForEach-Object { $_.Name })
    try {
        $zones = @(Get-DnsServerZone | Where-Object { -not $_.IsReverseLookupZone -and $_.ZoneName -notin 'TrustAnchors', '..RootHints' })
        $ahead = Get-DnsServerForwarder
        $looks = [bool](Get-DnsServerRecursion).Enable
    }
    catch { Add-Note "The settings of this DNS server cannot be read: $(Get-ErrorText $_)"; return }
    $script:NameUsers = Get-NameUser
    if (-not $looks) { Add-RoleFail 'On this DNS server, recursion is switched off: it asks nobody for names of the internet.' 'dns-refuse' }
    foreach ($z in $zones) { Test-RoleZone $z $names }
    foreach ($ip in @($ahead.IPAddress | Where-Object { $_ })) { Test-RoleForwarder "$ip" $names '' }
    if (-not @($ahead.IPAddress).Count -or $ahead.UseRootHint) {
        Write-Say 'This DNS server also asks the servers of the internet itself (root hints). For that it needs port 53 to every address, UDP and TCP.'
    }
    if (-not (Get-Command Get-DnsServerQueryResolutionPolicy @Quiet)) { return }            # Windows Server 2012 R2 has none
    $rules = @(Get-DnsServerQueryResolutionPolicy @Quiet)
    if ($rules.Count) { Write-Say "This DNS server has $(Get-Many $rules.Count 'rule') of its own for questions: Get-DnsServerQueryResolutionPolicy" }
}
# With a proxy, the nodes do not need this server for names of Azure. Then a fault is only a note.
function Add-RoleFail([string]$Text, [string]$Cause) { Add-Finding $(if ($script:Way) { 'NOTE' } else { 'FAIL' }) $Text $Cause 'role' }

# Which names of the list lead over which other names? So a fault of an alias can be judged like the names that need it.
function Get-NameUser {
    $out = @{}
    $byName = @{}
    foreach ($i in $NameItems) { $byName[$i.Name] = $i }
    foreach ($t in @($NameRows | ForEach-Object { $_.Trail }) + @($Outside.Values) + @($NameItems | ForEach-Object { @{ Name = $_.Name; Way = @($_.Name) } })) {
        $item = $byName[$t.Name]
        if (-not $item) { continue }
        foreach ($n in $t.Way) { if (-not $out[$n]) { $out[$n] = @{} }; $out[$n][$item.Name] = $item }
    }
    return $out
}
# A name that public DNS does not know either is only a note too: Microsoft has taken it away.
function Test-SoftName([string]$Name) {
    $users = @($script:NameUsers[$Name].Values | Where-Object { $_ })
    $hard = @($users | Where-Object { -not (Test-SoftItem $_) -and -not ($Outside[$_.Name] -and -not $Outside[$_.Name].Good) })
    return [bool]$script:Way -or ($users.Count -and -not $hard.Count)
}

# A zone of this server that lies on the way of a name. The server answers for it alone, and never asks anybody else.
function Test-RoleZone($Zone, [string[]]$Names) {
    $name = $Zone.ZoneName
    $below = { param($List) @($List | Where-Object { $name -eq '.' -or $_ -eq $name -or $_ -like "*.$name" } | Select-Object -Unique) }
    $ways = @($Names) + @($NameRows | ForEach-Object { $_.Trail.Way }) + @($Outside.Values | ForEach-Object { $_.Way })
    $hit = & $below $ways
    if (-not $hit.Count) { return }
    $kind = "$($Zone.ZoneType)"
    if ($kind -eq 'Forwarder') {
        foreach ($ip in @($Zone.MasterServers)) { Test-RoleForwarder "$ip" $hit $name }
        return
    }
    if ($name -eq '.') {
        Add-RoleFail "This DNS server holds the root zone '.' itself ($kind). So it asks nobody else, whatever forwarders it has." 'dns-zone'
        return
    }
    $bad = @($NameRows | Where-Object { $_.State -eq 'FAIL' -and $_.Trail.Zone -eq $name } | ForEach-Object { $_.Name } | Select-Object -Unique)
    $some = "$(@($bad | Select-Object -First 6) -join ', ')$(if ($bad.Count -gt 6) { " and $($bad.Count - 6) more" })"
    $text = "This DNS server holds the zone $name itself ($kind). $(Get-Many $hit.Count 'name') of the list lead into it."
    if ($bad.Count) { Add-RoleFail "$text Missing there: $some." 'dns-zone' }
    else { Add-Finding 'NOTE' "$text Nothing is missing there now. When Microsoft changes a name, it will be." 'dns-zone' 'role' }
}

# A server that this one asks. Every one of them must know every name: Windows uses the next one only when the first is silent.
function Test-RoleForwarder([string]$Server, [string[]]$Names, [string]$Zone) {
    $what = if ($Zone) { "The forwarder $Server for the zone $Zone" } else { "The forwarder $Server" }
    $got = Get-DnsTrail $Server $Names
    $bad = @($got | Where-Object { -not $_.Good })
    if (-not $bad.Count) { Add-Finding 'OK' "$what knows every name of the list that belongs to it ($($Names.Count))." '' 'role'; return }
    $state = Get-ServerState $Server $got
    if ($state -eq 'blind') { Add-RoleFail (Get-BlindText $what) 'dns-fail'; return }
    if ($state) { Add-RoleFail "$what gives no answer to this server." 'dns-dead'; return }
    # Does the rest of the world know these names? Asked only for names of Azure, never for one of your own.
    Find-Outside @($bad | ForEach-Object { $_.Name } | Where-Object { 'asked' -notin @($script:NameUsers[$_].Values | ForEach-Object { $_.Need }) })
    foreach ($g in @($bad | Group-Object { [bool](Test-SoftName $_.Name) }, { (Get-NameReason $_).Why })) {
        $one = $g.Group[0]
        $said = Get-NameReason $one
        $some = Get-Some @($g.Group | ForEach-Object { "$($_.Name)$(if ($_.At -ne $_.Name) { " at $($_.At)" })" })
        $state = if (Test-SoftName $one.Name) { 'NOTE' } else { 'FAIL' }
        Add-Finding $state "$what gives no address for $(Get-Many $g.Count 'name') ($some): $($said.Why)." $said.Cause 'role'
    }
}
#endregion
