#region THE WAY OF A NAME =============================================================================================
# Most names of Azure are an alias: they point to another name, that one to the next, and only the last one has an address.
# Every name on this way must be known, and they lie in different zones. So the script follows the way on every DNS server and
# keeps the place where it breaks.
#
# At = the name that was asked last: the end of the way, or the place where it breaks. Way = all names up to there.
# Code = why it breaks: NXDOMAIN (no such name), EMPTY (the name is there, but without an address), SERVFAIL, REFUSED, silent,
# closed, broken, cut (too long for UDP, and TCP does not work) or ring. Zone and Holder = who said no. Left = for how many
# seconds the server may remember this. Filter = the list of a DNS filter that hides the name. First = the first no on the way.
# Half = the server says no to the question for the address, but it knows the alias, and the way behind it ends well.
function New-DnsTrail([string]$Server, [string]$Name) {
    return @{ Server = $Server; Name = $Name; At = $Name; Way = @($Name); Ips = @(); Good = $false; Done = $false; Ask = 'A'; Code = ''
        Zone = ''; Holder = ''; Own = $false; Looks = $true; Left = 0; Filter = ''; Ms = 0; Tcp = $false; Signed = $false
        First = $null; Half = $false }
}

# Follows many names on one server. The questions of one round go out together. Web = over HTTPS, for public DNS servers.
function Get-DnsTrail([string]$Server, [string[]]$Names, [int[]]$Wait = $DnsWait, [switch]$Web) {
    $trails = @(foreach ($n in $Names) { New-DnsTrail $Server $n.ToLowerInvariant().TrimEnd('.') })
    foreach ($hop in 1..20) {
        $open = @($trails | Where-Object { -not $_.Done })
        if (-not $open.Count) { break }
        $asks = @($open | ForEach-Object { @{ Name = $_.At; Type = $_.Ask } })
        $got = if ($Web) { Send-DnsWeb $Server $asks } else { Send-DnsAsk $Server $asks $Wait }
        # When not one name brings an answer of use, the server has a fault, not the names: to follow their ways would only take time.
        if ($hop -eq 1) { $lost = -not @($got | Where-Object { $_.State -notin $DnsMute -and "$($_.Reply.Code)" -ne 'SERVFAIL' }).Count }
        for ($i = 0; $i -lt $open.Count; $i++) { Step-DnsTrail $open[$i] @($got)[$i]; if ($lost) { $open[$i].Done = $true } }
    }
    foreach ($t in @($trails | Where-Object { -not $_.Done -and -not $_.Code })) { $t.Code = 'too many aliases' }
    # SERVFAIL can mean that the server rejects a signature. Then the same question without the check gets an answer.
    $sick = @($trails | Where-Object { $_.Code -eq 'SERVFAIL' })
    if ($Web -or -not $sick.Count) { return , $trails }
    if ($lost) { Test-Signed $Server $sick[0..0] $Wait }                         # one name first, when nothing works
    if (-not $lost -or $sick[0].Signed) { Test-Signed $Server $sick $Wait }
    return , $trails
}
function Test-Signed([string]$Server, $Trails, [int[]]$Wait) {
    $got = Send-DnsAsk $Server @($Trails | ForEach-Object { @{ Name = $_.At; Type = 'A'; Unchecked = $true } }) $Wait
    for ($i = 0; $i -lt $Trails.Count; $i++) { $Trails[$i].Signed = ($got[$i].State -eq 'answer' -and $got[$i].Reply.Code -eq 'NOERROR') }
}

# What the ways of all names say about the server. '' = it is of use for some of them. blind = it is there, but it finds out nothing. That
# is the picture of a server whose forwarders are all dead: SERVFAIL, or silence for longer than anybody waits. But what it holds itself,
# it says at once. silent, closed and noway = it gives no answer at all.
function Test-AnyUse($Trails) { return [bool]@($Trails | Where-Object { $_.Good -or $_.Signed -or $_.Code -notin ($DnsMute + 'SERVFAIL') }).Count }
function Get-ServerState([string]$Server, $Trails) {
    if (Test-AnyUse $Trails) { return '' }
    if (@($Trails | Where-Object { $_.Code -eq 'SERVFAIL' }).Count) { return 'blind' }
    $code = @($Trails)[0].Code
    if ($code -eq 'silent' -and (Send-DnsList $Server $KnownAsk $DnsWait[0])[0].State -eq 'answer') { return 'blind' }
    return $code
}
function Get-BlindText([string]$What) {
    return "$What is there, but it finds out no name of Azure: it says so (SERVFAIL), or no answer comes in " +
        "$([int](($DnsWait | Measure-Object -Sum).Sum / 1000)) seconds. Most often none of its forwarders answers."
}

# Takes one answer into the way of a name. A server may leave the way out when it says no. Then it is asked for the alias
# alone (CNAME): this finds the exact name that is missing, and not only the first one. It only finds the place: when the way
# ends with an address all the same, the first no still holds. A program asks for the address, and it gets that no.
function Step-DnsTrail($Trail, $Got) {
    $Trail.Ms = [Math]::Max($Trail.Ms, $Got.Ms)
    if ($Got.Way -eq 'TCP') { $Trail.Tcp = $true }
    if ($Got.State -ne 'answer') {
        if (-not $Trail.Code) { $Trail.Code = $Got.State }
        if ($Got.State -eq 'silent' -and $Trail.Ask -eq 'A') { Save-FirstNo $Trail; $Trail.Ask = 'CNAME' } else { $Trail.Done = $true }
        return
    }
    $from = $Trail.At
    while ($true) {
        $alias = @($Got.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 5 -and $_.Name -eq $Trail.At })[0]
        if (-not $alias) { break }
        if ($alias.Value -in $Trail.Way) { $Trail.Code = 'ring'; $Trail.Done = $true; return }
        if ($Trail.Way.Count -ge 20) { $Trail.Code = 'too many aliases'; $Trail.Done = $true; return }
        $Trail.At = $alias.Value
        $Trail.Way += $alias.Value
    }
    $Trail.Ips = @($Got.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 1 -and $_.Name -eq $Trail.At } | ForEach-Object { $_.Value })
    if ($Trail.Ips.Count) {
        $Trail.Done = $true
        if ($Trail.First) { foreach ($k in $Trail.First.Keys) { $Trail[$k] = $Trail.First[$k] }; $Trail.Half = $true; $Trail.Ips = @(); return }
        $Trail.Good = $true; $Trail.Code = ''
        return
    }
    $moved = $Trail.At -ne $from
    if ($moved) { $Trail.Code = ''; $Trail.Ask = 'A' }
    if ($moved -and $Got.Reply.Code -eq 'NOERROR') { return }                     # the way goes on: ask for the next name
    if ($Trail.Ask -eq 'CNAME') { $Trail.Done = $true; return }                   # no alias there: the first answer holds
    $Trail.Code = if ($Got.Reply.Code -eq 'NOERROR') { 'EMPTY' } else { $Got.Reply.Code }
    $Trail.Own = $Got.Reply.Own
    $Trail.Looks = $Got.Reply.Looks
    $said = @($Got.Reply.Rows | Where-Object { $_.Part -eq 2 -and $_.Type -eq 6 })[0]
    $Trail.Zone = ''; $Trail.Holder = ''; $Trail.Left = 0
    if ($said) { $Trail.Zone = $(if ($said.Name) { $said.Name } else { '.' }); $Trail.Holder = $said.Value; $Trail.Left = $said.Ttl }
    $list = @($Got.Reply.Rows | Where-Object { $_.Part -eq 3 -and $_.Type -eq 6 })[0]
    $Trail.Filter = if ($list) { $list.Name } else { '' }
    Save-FirstNo $Trail
    if (-not $moved) { $Trail.Ask = 'CNAME' } elseif ($said) { $Trail.Done = $true }            # without a zone, the last name is asked alone
}
function Save-FirstNo($Trail) {
    if ($Trail.First) { return }
    $Trail.First = @{}
    foreach ($k in 'At', 'Way', 'Code', 'Zone', 'Holder', 'Own', 'Looks', 'Left', 'Filter') { $Trail.First[$k] = $Trail[$k] }
}
#endregion
