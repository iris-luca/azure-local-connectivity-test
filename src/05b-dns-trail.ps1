#region THE WAY OF A NAME =============================================================================================
# Most names of Azure are an alias: they point to another name, that one to the next, and only the last one has an address.
# Every name on this way must be known, and they lie in different zones. So the script follows the way on every DNS server and
# keeps the place where it breaks.
#
# At = the name that was asked last: the end of the way, or the place where it breaks. Way = all names up to there.
# Code = why it breaks: NXDOMAIN (no such name), EMPTY (the name is there, but without an address), SERVFAIL, REFUSED, silent,
# closed, broken, cut (too long for UDP, and TCP does not work) or ring. Zone and Holder = who said no. Left = for how many
# seconds the server may remember this. Filter = the list of a DNS filter that hides the name.
function New-DnsTrail([string]$Server, [string]$Name) {
    return @{ Server = $Server; Name = $Name; At = $Name; Way = @($Name); Ips = @(); Good = $false; Done = $false; Ask = 'A'; Code = ''
        Zone = ''; Holder = ''; Own = $false; Looks = $true; Left = 0; Filter = ''; Ms = 0; Tcp = $false; Signed = $false }
}

# Follows many names on one server. The questions of one round go out together. Web = over HTTPS, for public DNS servers.
function Get-DnsTrail([string]$Server, [string[]]$Names, [int[]]$Wait = $DnsWait, [switch]$Web) {
    $trails = @(foreach ($n in $Names) { New-DnsTrail $Server $n.ToLowerInvariant().TrimEnd('.') })
    foreach ($hop in 1..20) {
        $open = @($trails | Where-Object { -not $_.Done })
        if (-not $open.Count) { break }
        $asks = @($open | ForEach-Object { @{ Name = $_.At; Type = $_.Ask } })
        $got = if ($Web) { Send-DnsWeb $Server $asks } else { Send-DnsAsk $Server $asks $Wait }
        $dead = $hop -eq 1 -and -not @($got | Where-Object { $_.State -notin 'silent', 'closed' }).Count
        for ($i = 0; $i -lt $open.Count; $i++) { Step-DnsTrail $open[$i] @($got)[$i]; if ($dead) { $open[$i].Done = $true } }
    }
    # SERVFAIL can mean that the server rejects a signature. Then the same question without the check gets an answer.
    $sick = @($trails | Where-Object { $_.Code -eq 'SERVFAIL' })
    if ($sick.Count -and -not $Web) {
        $got = Send-DnsAsk $Server @($sick | ForEach-Object { @{ Name = $_.At; Type = 'A'; Unchecked = $true } }) $Wait
        for ($i = 0; $i -lt $sick.Count; $i++) { $sick[$i].Signed = (@($got)[$i].State -eq 'answer' -and @($got)[$i].Reply.Code -eq 'NOERROR') }
    }
    return , $trails
}

# Takes one answer into the way of a name. A server may leave the way out when it says no. Then it is asked for the alias
# alone (CNAME): this finds the exact name that is missing, and not only the first one.
function Step-DnsTrail($Trail, $Got) {
    $Trail.Ms = [Math]::Max($Trail.Ms, $Got.Ms)
    if ($Got.Way -eq 'TCP') { $Trail.Tcp = $true }
    if ($Got.State -ne 'answer') {
        if (-not $Trail.Code) { $Trail.Code = $Got.State }
        if ($Got.State -eq 'silent' -and $Trail.Ask -eq 'A') { $Trail.Ask = 'CNAME' } else { $Trail.Done = $true }
        return
    }
    $from = $Trail.At
    while ($true) {
        $alias = @($Got.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 5 -and $_.Name -eq $Trail.At })[0]
        if (-not $alias) { break }
        if ($alias.Value -in $Trail.Way) { $Trail.Code = 'ring'; $Trail.Done = $true; return }
        $Trail.At = $alias.Value
        $Trail.Way += $alias.Value
    }
    $Trail.Ips = @($Got.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 1 -and $_.Name -eq $Trail.At } | ForEach-Object { $_.Value })
    if ($Trail.Ips.Count) { $Trail.Good = $true; $Trail.Done = $true; $Trail.Code = ''; return }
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
    if (-not $moved) { $Trail.Ask = 'CNAME' } elseif ($said) { $Trail.Done = $true }   # without a zone, the last name is asked alone
}
#endregion
