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
function Add-RoleFail([string]$Text, [string]$Cause) { Add-Finding 'FAIL' $Text $Cause 'role' }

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
    if (-not @($got | Where-Object { $_.Good -or $_.Code -notin 'silent', 'closed' }).Count) {
        Add-RoleFail "$what gives no answer to this server." 'dns-dead'
        return
    }
    foreach ($g in @($bad | Group-Object { (Get-NameReason $_).Why })) {
        $some = @($g.Group | Select-Object -First 4 | ForEach-Object { "$($_.Name)$(if ($_.At -ne $_.Name) { " at $($_.At)" })" }) -join ', '
        if ($g.Count -gt 4) { $some += ' and more' }
        Add-RoleFail "$what gives no address for $(Get-Many $g.Count 'name') ($some): $($g.Name)." (Get-NameReason $g.Group[0]).Cause
    }
}
#endregion
