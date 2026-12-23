#region PART 2: WHY A NAME HAS NO ADDRESS =============================================================================
# Who holds a zone tells whether it is the public one. These are the holders of all 115 zones behind the names of the table, read
# in public DNS on 23 December 2026. Every other holder is a server of your own, or an Azure private DNS zone. The name of a zone
# proves nothing: Microsoft has public zones with "privatelink" in their name too.
$PublicHolder = '(^|\.)(azure-dns\.(com|net|org|info)|dns-tm\.com|[a-z0-9-]*msedge\.net|akam\.net|akamai\.(net|com)|akamaiedge\.net|akamaitech\.net|' +
    'akadns\.net|awsdns-\d+\.(com|net|org|co\.uk)|cloudflare\.(net|com)|fastly\.net|impervadns\.net|digicertdns\.com|constellix\.com|nsone\.net|' +
    'broadcom\.net|dell\.com|hpecore\.net|hds\.com|gtld-servers\.net|root-servers\.net)$'
function Test-OwnZone($Trail) { return [bool]$Trail.Zone -and $Trail.Holder -notmatch $PublicHolder }

# Why this server gives no address. Cause is a key of $Causes. Why says it in one sentence that fits one name and many names.
function Get-NameReason($Trail) {
    $said = Get-NoReason $Trail
    if ($Trail.Half) { $said.Why += '. Yet it knows the alias of the name, and the rest of the way' }
    return $said
}
function Get-NoReason($Trail) {
    $hit = { param($Cause, $Why) @{ Cause = $Cause; Why = $Why } }
    switch ($Trail.Code) {
        'silent' {
            return (& $hit 'dns-fail' ('the server stays silent for it, although it answers for others. ' +
                        'One of its forwarders is dead, or a DNS filter drops the question'))
        }
        'cut' { return (& $hit 'dns-tcp' 'the answer is too long for UDP, and the server does not answer over TCP') }
        'ring' { return (& $hit 'dns-name' 'the aliases lead in a ring') }
        'REFUSED' { return (& $hit 'dns-refuse' 'the server refuses to look it up (REFUSED)') }
        'SERVFAIL' {
            if ($Trail.Signed) { return (& $hit 'dns-fail' 'the server rejects the signature of the answer (DNSSEC)') }
            return (& $hit 'dns-fail' 'the server cannot find it out (SERVFAIL)')
        }
    }
    if ($Trail.Code -notin 'NXDOMAIN', 'EMPTY') { return (& $hit 'dns-fail' "the server gives an answer that is of no use ($($Trail.Code))") }
    $no = if ($Trail.Code -eq 'EMPTY') { 'says that there is no address for it' } else { 'says that it does not exist' }
    if ($Trail.Filter) { return (& $hit 'dns-name' "a filter list of the server hides it ($($Trail.Filter))") }
    if ($Trail.Zone -eq '.' -and (Test-OwnZone $Trail)) {
        return (& $hit 'dns-zone' "$($Trail.Holder) holds the root zone '.' itself. So it believes that no other zone exists, and asks nobody")
    }
    if (Test-OwnZone $Trail) { return (& $hit 'dns-zone' "the private zone $($Trail.Zone) $no. It is held by $($Trail.Holder)") }
    if (-not $Trail.Looks) { return (& $hit 'dns-refuse' 'the server answers only for its own zones and asks nobody else (recursion is off)') }
    if ($Trail.Zone) { return (& $hit 'dns-name' "the server $no. It names the public zone $($Trail.Zone), so its answer is an old one, or a filter made it") }
    return (& $hit 'dns-name' "the server $no and names no zone. DNS filters answer in this way")
}

# An address came, but is it a right one? Known addresses of filters: Cisco Umbrella 146.112.61.x, FortiGate 208.91.112.55, an old
# one of Palo Alto 72.5.65.111. Newer ones of Palo Alto are an alias with the word sinkhole.
$FilterIp = '^(0\.|127\.|146\.112\.61\.|208\.91\.112\.55$|72\.5\.65\.111$)'
function Test-OddIp([string]$Ip) { return $Ip -match $FilterIp -or $Ip -match '^198\.1[89]\.' -or (Test-PrivateIp $Ip) }
function Get-AddressReason($Trail, $Item) {
    $odd = @($Trail.Ips | Where-Object { Test-OddIp $_ })
    $sink = @($Trail.Ips | Where-Object { $_ -match $FilterIp })
    if ($sink.Count -or "$($Trail.Way)" -match 'sinkhole') {
        return @{ Cause = 'dns-sink'; Why = "the server gives the address $(@($sink + $Trail.Ips)[0]). It belongs to a filter, or it leads nowhere" }
    }
    # A private endpoint for a key vault or a storage account of your own is supported.
    if (-not $odd.Count -or $Item.Own) { return $null }
    $arc = $Item.Name -match '\.(his\.arc|guestconfiguration|kubernetesconfiguration)\.azure\.com$'
    if ($arc) { return @{ Cause = 'dns-private'; Why = "the server gives the private address $($odd[0]). Names of Azure Arc must have public ones" } }
    return @{ Cause = 'dns-private'; Why = "the server gives the private address $($odd[0]). Part 5 shows whether that works"; Soft = $true }
}

# What the rest of the world gets for a name. Asked over HTTPS first: many networks let only their own DNS servers use port 53.
# Names of your domain and names from -ExtraName are never asked outside.
$PublicDns = '1.1.1.1', '8.8.8.8'
# Can this be an answer of public DNS? Over port 53 a device on the way can answer in its place: then a no names no zone, or a zone
# that nobody outside holds, and an address belongs to a filter or to a private network.
function Test-OutsideAnswer($Trail, [bool]$Web) {
    if ($Trail.Good) { return -not @($Trail.Ips | Where-Object { Test-OddIp $_ }).Count }
    if ($Trail.Code -notin 'NXDOMAIN', 'EMPTY') { return $false }
    return $Web -or ([bool]$Trail.Zone -and -not (Test-OwnZone $Trail))
}
function Find-Outside([string[]]$Names) {
    $todo = @($Names | Where-Object { $_ -and -not $Outside.ContainsKey($_) } | Select-Object -Unique | Select-Object -First 40)
    if ($NoPublicDns -or -not $todo.Count) { return }
    foreach ($web in $true, $false) {
        # Over port 53 a device on the way can answer in place of the public server. Then its answer proves nothing.
        if (-not $web -and $script:Caught) { return }
        foreach ($ip in $PublicDns) {
            if ($OutShut["$web $ip"]) { continue }
            # One question first: when this way is shut, forty of them would only wait.
            $first = @(@{ Name = 'microsoft.com'; Type = 'A' })
            $said = if ($web) { Send-DnsWeb $ip $first 4 } else { Send-DnsAsk $ip $first $DnsWait[0] }
            if (@($said)[0].State -ne 'answer') { $OutShut["$web $ip"] = $true; continue }
            $got = Get-DnsTrail $ip $todo $DnsWait[0..1] -Web:$web
            foreach ($t in @($got | Where-Object { Test-OutsideAnswer $_ $web })) { $Outside[$t.Name] = $t }
            $todo = @($todo | Where-Object { -not $Outside.ContainsKey($_) })
            if (-not $todo.Count) { return }
        }
    }
}

# Is a fault of this name only a note? With a proxy or an Arc gateway the node does not look the name up itself.
function Test-SoftItem($Item) { return [bool]$script:Way -or ([bool]$ArcGateway -and $Item.Gateway) -or $Item.Need -eq 'seen' }

# The verdict for one name on one server. It stays OK, or it gets a state, a cause and a reason.
function Set-NameResult($Row) {
    $t = $Row.Trail
    $there = $Outside[$Row.Name]
    if ($t.Good) {
        $said = Get-AddressReason $t $Row.Item
        if ($said -and $Row.Bad -lt $Row.Tries) { $said.Why = "in $($Row.Bad) of $($Row.Tries) tries, $($said.Why)" }
    }
    elseif ($there -and -not $there.Good) {
        $said = @{ Cause = 'dns-gone'; Why = 'public DNS does not know this name either'; Soft = $true }
        if ($Row.Item.Own) { $said.Why += '. It is not made yet, or it is written wrong' }
    }
    else {
        $said = Get-NameReason $t
        if ($Row.Bad -lt $Row.Tries) {
            $said = @{ Cause = 'dns-flap'; Why = "$($Row.Bad) of $($Row.Tries) tries gave no right address: $($said.Why)"; Soft = ($Row.Bad -eq 1) }
        }
    }
    if (-not $said) { return }
    $Row.State = if ($said.Soft -or (Test-SoftItem $Row.Item)) { 'NOTE' } else { 'FAIL' }
    $Row.Cause = $said.Cause
    $Row.Why = $said.Why
}
#endregion
