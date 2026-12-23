#region PART 2: ITS FILES =============================================================================================
# DNS-Names.txt        the whole list: every name, the domains behind them, and the way of each name
# DNS-Names.csv        one row for every name, with the answer of every DNS server
# DNS-To-Ask-For.txt   only when something fails: where it breaks, and how the DNS team sees and repairs it
#
# The domains in which all names and all their aliases lie, read on 23 December 2026. A DNS filter must let them through.
$NameDomains = ('aka.ms akadns.net akahost.net akamai.net akamaiedge.net akamaized.net a-msedge.net arc-msedge.net arm-msedge.net azcr.io azure.com ' +
    'azure.net azurecr.io azureedge.net azurefd.net azurewebsites.net cloudapp.net cloudflare.net cloudfront.net digicert.com edgekey.net edgesuite.net ' +
    'fastly.net fb-t-msedge.net globalsign.com globalsigncdn.com impervadns.net mcr-msedge.net microsoft.com microsoftmetrics.com ' +
    'microsoftonline.com msftcloudes.com msftconnecttest.com msidentity.com oneget.org p-dc-msedge.net p-msedge.net powershellgallery.com ' +
    'symantec.com symcd.com tm-azurefd.net t-msedge.net trafficmanager.net visualstudio.com waconazure.com windows.com windows.net ' +
    'windowsupdate.com') -split ' '

# The best way that is known for a name: the one of public DNS, or that of a server that answered well.
function Get-BestTrail([string]$Name) {
    if ($Outside[$Name] -and $Outside[$Name].Good) { return $Outside[$Name] }
    $rows = @($NameRows | Where-Object { $_.Name -eq $Name })
    return @(@($rows | Where-Object { $_.State -eq 'OK' }) + $rows | ForEach-Object { $_.Trail })[0]
}
# A server that gives no answer is a fault of its own. It makes a name bad only when no other server gave an address for it.
function Get-NameTable {
    $servers = @(Get-TestedServer)
    foreach ($item in $NameItems) {
        $mine = @($NameRows | Where-Object { $_.Name -eq $item.Name })
        $bad = @($mine | Where-Object { $_.State -ne 'OK' } | Sort-Object State)[0]
        $result = if ($bad) { $bad.State } elseif ($mine.Count) { 'OK' } elseif ($NameDead.Count -and -not $script:Way) { 'FAIL' } else { 'NOTE' }
        $row = [ordered]@{ Result = $result; Name = $item.Name; NeededFor = $NeedShort[$item.Need]; Port = $item.Port }
        foreach ($s in $servers) {
            $row[$s] = $(if ($s -in $NameBlind) { 'the server finds out no name' } elseif ($s -in $NameDead) { 'the server gives no answer' }
                else { 'not asked: a public server' })
        }
        foreach ($m in $mine) { $row[$m.Server] = $(if ($m.State -eq 'OK') { $m.Trail.Ips -join ' ' } else { $m.Why }) }
        $row.BreaksAt = "$(if ($bad -and -not $bad.Trail.Good) { $bad.Trail.At })"
        $row.Zone = "$($bad.Trail.Zone)"
        $row.HeldBy = "$($bad.Trail.Holder)"
        $row.WholeWay = "$((Get-BestTrail $item.Name).Way -join ' > ')"
        [pscustomobject]$row
    }
}

function Get-NameListText {
    $items = $NameItems
    $ways = @(@(foreach ($i in $items) { Get-BestTrail $i.Name }) | Where-Object { $_ })
    # Only ways that end well: the way to a filter must not stand among the domains that the filter lets through.
    $good = @($NameRows | Where-Object { $_.State -eq 'OK' } | ForEach-Object { $_.Trail }) + @($Outside.Values | Where-Object { $_.Good })
    $far = @($good | ForEach-Object { $_.Way } | Where-Object { $_ -like '*.*' } | ForEach-Object { $_.Split('.')[-2..-1] -join '.' })
    'WHAT AN AZURE LOCAL NODE MUST BE ABLE TO LOOK UP IN DNS, REGION EAST US'
    "Made by Test-AzLocalConnectivity.ps1 1.1.0 on $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm')) UTC."
    ''
    "1. THE NAMES ($($items.Count)). Every DNS server of every node must give an address for each of them."
    foreach ($need in $NeedShort.Keys) {
        $some = @($items | Where-Object { $_.Need -eq $need } | Sort-Object Name)
        if ($some.Count) { ''; "   $($NeedShort[$need]):"; $some | ForEach-Object { "      $($_.Name)" } }
    }
    ''
    '   Azure gives the nodes more names below these at any time:'
    @(Get-AllRule | Where-Object { $_.To -like '*[*]*' } | ForEach-Object { "      $($_.To)" } | Select-Object -Unique | Sort-Object)
    ''
    '2. THE DOMAINS BEHIND THEM. Most names are an alias for other names, and Microsoft changes those at any time. So a DNS filter'
    '   must let through these domains, each with everything below it:'
    @($NameDomains + $far | Sort-Object -Unique | ForEach-Object { "      $_" })
    ''
    '3. PRIVATE ZONES HIDE NAMES. A DNS server that holds a zone answers for it alone. What is missing in the zone does not exist for'
    '   the nodes. Azure Local does not support an Azure Arc private link scope. So the DNS servers of the nodes must not hold these'
    '   zones, and must not forward them to a private DNS zone in Azure:'
    @($ArcZones | ForEach-Object { "      $_" })
    '   Names of the list also lead into these. When your DNS holds one of them, look that nothing is missing in it:'
    @($MoreZones | ForEach-Object { "      $_" })
    ''
    '4. YOUR OWN DOMAIN. Every DNS server of the nodes must also know:'
    '      contoso.com                          the name of your domain itself (A)'
    '      _ldap._tcp.dc._msdcs.contoso.com     the domain controllers (SRV), and the address of each of them (A)'
    '   Old entries (A) for the names of the nodes and of the new cluster must be gone, or show the right address.'
    ''
    '5. THE WAY OF EVERY NAME, as it was on this day'
    if (-not $ways.Count) { '   No DNS server gave an answer, so it is not known.' }
    foreach ($w in $ways) { ''; "   $($w.Name)"; Get-WayText $w }
}
# The way of a name after its first name, one step in a line, and the addresses at its end.
function Get-WayText($Trail) {
    @($Trail.Way | Select-Object -Skip 1 | ForEach-Object { "      > $_" })
    if ($Trail.Good) { "      = $($Trail.Ips -join ', ')" } else { "      here it breaks: $($Trail.Code)" }
}

# How the DNS team sees one fault on its own server, and what repairs it. The commands are those of a Windows DNS server.
function Get-NameHelp($Rows) {
    $Row = $Rows[0]
    $at = $Row.Trail.At
    $server = $Row.Server
    $apart = 'Give the nodes DNS servers without this zone. Microsoft asks for that when a company uses private links for Azure Arc.'
    $filter = 'A DNS filter hides the name (in the firewall, or as a service). Let it through, and the domains in part 2 of DNS-Names.txt.'
    $forward = "Resolve-DnsName $at -Type A -DnsOnly -Server <address of the forwarder>"
    if ($Row.Item.Need -eq 'asked') {
        return @{ See = "Resolve-DnsName $at -DnsOnly -Server $server", 'Get-DnsServerZone'
            Do = 'Check how the name is written.', 'Add it to its zone, or forward the zone to a DNS server that knows it.' }
    }
    switch ($Row.Cause) {
        'dns-zone' { return (Get-ZoneHelp $Rows $apart) }
        'dns-private' { return @{ See = "Resolve-DnsName $($Row.Name) -DnsOnly -Server $server", 'Get-DnsServerZone'; Do = , $apart } }
        'dns-tcp' {
            return @{ See = , "Test-NetConnection $server -Port 53"
                Do = , 'Allow port 53 over TCP, from the node to this server and from this server to its forwarders.' }
        }
        'dns-refuse' {
            return @{ See = 'Get-DnsServerRecursion', 'Get-DnsServerQueryResolutionPolicy', 'Get-DnsServerForwarder'
                Do = , "Allow $script:From to ask this server for names of the internet (recursion), and set forwarders." }
        }
        { $_ -in 'dns-fail', 'dns-flap' } {
            $signed = if ($Row.Trail.Signed) { 'It rejects a signature (DNSSEC): check its clock, and whether the forwarder passes signatures on.' }
            return @{ See = 'Get-DnsServerForwarder', 'Test-DnsServer -IPAddress <address of the forwarder> -Context Forwarder', $forward
                Do = 'This server must reach every one of its forwarders on port 53, UDP and TCP. Take one out that does not answer.', $filter, $signed }
        }
    }
    return @{ See = 'Get-DnsServerForwarder', $forward; Do = $filter, 'Or the server remembers an old answer: Clear-DnsServerCache -Force' }
}
# A private zone that does not hold the names. The quick way copies the missing entries from public DNS into the zone.
function Get-ZoneHelp($Rows, [string]$Apart) {
    $zone = $Rows[0].Trail.Zone
    $azure = $Rows[0].Trail.Holder -match 'azureprivatedns\.net$'
    $look = "Get-DnsServerZone -Name '$zone' | Format-List ZoneName, ZoneType, MasterServers"
    if ($zone -eq '.') {
        return @{ See = , $look; Do = , 'Take the zone "." away from this server, and set forwarders. With this zone it never asks another server.' }
    }
    $new = @(foreach ($r in $Rows) { Get-NewEntry $r $azure }) | Select-Object -Unique
    if ($azure) {
        $help = @{ See = "$look     (a conditional forwarder to Azure?)", "In the Azure portal: Private DNS zones > $zone > Recordsets"; Run = $new
            Do = $Apart, 'Or, in the Azure portal: Private DNS zones > this zone > Virtual network links > your link > "Enable fallback to internet".',
                'Or, when nobody needs the zone: take away the conditional forwarder that leads to it.' }
        if ($new) { $help.Do += 'Or, as a quick way for today, add the missing names to this zone in the portal. Their goals can change at any time.' }
        return $help
    }
    $help = @{ See = $look, "Get-DnsServerResourceRecord -ZoneName '$zone'"; Run = $new
        Do = $Apart, 'Or, when nobody needs the zone: take it away, or the conditional forwarder that leads to it.' }
    if ($new) { $help.Do += 'Or, as a quick way for today, add the missing names on the server that holds the zone. Their goals can change at any time.' }
    return $help
}
# The entry that is missing in a private zone: for the portal of Azure, or as a command for a Windows DNS server.
function Get-NewEntry($Row, [bool]$Azure) {
    $next = Get-NextName $Row
    $leaf = $Row.Trail.At -replace "\.?$([regex]::Escape($Row.Trail.Zone))$", ''
    if (-not $next -or -not $leaf) { return }
    if ($Azure) { return "$leaf   CNAME   $next" }
    return "Add-DnsServerResourceRecordCName -ZoneName '$($Row.Trail.Zone)' -Name '$leaf' -HostNameAlias '$next'"
}
# The name that public DNS gives as the next one, after the place where the way breaks.
function Get-NextName($Row) {
    $there = $Outside[$Row.Name]
    if (-not $there -or -not $there.Good) { return '' }
    $i = [array]::IndexOf([string[]]$there.Way, [string]$Row.Trail.At)
    if ($i -lt 0 -or $i + 1 -ge $there.Way.Count) { return '' }
    return $there.Way[$i + 1]
}

function Get-DnsText {
    $bad = @($NameRows | Where-Object { $_.State -eq 'FAIL' })
    'To the DNS team: what Azure Local needs from your DNS servers, and what they do not give now'
    "Tested on $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm')) UTC from $env:COMPUTERNAME, address $script:From. Every name was asked three times."
    'The deployment of Azure Local stops until every DNS server of the node gives a right address for every name.'
    $known = @($bad | ForEach-Object { $_.Name } | Select-Object -Unique | Where-Object { $Outside[$_].Good })
    if ($known.Count) { "In public DNS, $($known.Count) of the names that fail here do have an address today." }
    $n = 0
    foreach ($g in @($bad | Group-Object Server, Cause, Why)) { $n++; Get-DnsCase $n $g.Group }
    $other = @(Get-DnsOther)
    if ($other.Count) { ''; ''; $(if ($n) { 'ALSO SEEN' } else { 'WHAT IS WRONG' }); @($other | ForEach-Object { "   - $($_.Text)" }) }
    if ($NameBlind.Count) {
        ''
        "   A server that finds out nothing ($($NameBlind -join ', ')). To see why, in PowerShell on this server:"
        '      Get-DnsServerForwarder'
        '      Test-DnsServer -IPAddress <address of the forwarder> -Context Forwarder'
        '   To repair it: the server must reach every one of its forwarders on port 53, UDP and TCP. Take one out that does not answer.'
    }
    ''
    ''
    'AFTER THE REPAIR'
    '   On the DNS server:   Clear-DnsServerCache -Force       it forgets its old answers'
    '   On the node:         Clear-DnsClientCache'
    '   Then test again:     powershell -ExecutionPolicy Bypass -File Test-AzLocalConnectivity.ps1 -Part 2'
    ''
    'YOU CAN RUN THIS TEST YOURSELF, on any Windows PC or on the DNS server. There it also reads its zones and tests its forwarders:'
    "   powershell -ExecutionPolicy Bypass -File Test-AzLocalConnectivity.ps1 -Part 2 -DnsServer $(@(Get-TestedServer) -join ',')"
    '   It is at https://github.com/iris-luca/azure-local-connectivity-test. The whole list of names and domains is in DNS-Names.txt.'
}
function Get-TestedServer { @($NameRows | ForEach-Object { $_.Server }) + $NameDead | Select-Object -Unique }
function Get-DnsOther {
    $keys = 'dns-dead', 'dns-domain', 'dns-own', 'dns-tcp', 'dns-caught'
    $whole = { param($f) $f.State -eq 'NOTE' -and $f.Cause -eq 'dns-zone' }                # a private zone in which nothing is missing yet
    @($Findings | Where-Object { $_.Part -eq 2 -and $_.State -ne 'OK' -and
            ($_.Cause -in $keys -or $_.Item -eq 'role' -or ($_.Cause -eq 'dns-fail' -and $_.Item -in $NameBlind) -or (& $whole $_)) })
}
function Get-DnsCase([int]$No, $Rows) {
    $one = $Rows[0]
    $t = $one.Trail
    $there = $Outside[$one.Name]
    $help = Get-NameHelp $Rows
    ''
    ''
    "$No. DNS SERVER $($one.Server): $($Rows.Count) $(if ($Rows.Count -eq 1) { 'NAME' } else { 'NAMES' })"
    @($Rows | ForEach-Object { "      $($_.Name)" })
    "   What is wrong: $($one.Why)."
    if ($t.Zone) { "   Who said so: the zone $($t.Zone), held by $($t.Holder). The server may remember this for $($t.Left) seconds." }
    "   The way of $($one.Name) on this server:"
    Get-WayText $t
    if ($there -and $there.Good) { '   The same way in public DNS:'; Get-WayText $there }
    '   To see it, in PowerShell on the DNS server:'
    @($help.See | ForEach-Object { "      $_" })
    '   To repair it:'
    @($help.Do | Where-Object { $_ } | ForEach-Object { "      - $_" })
    @($help.Run | Where-Object { $_ } | ForEach-Object { "        $_" })
}

function Test-DnsAsk { return [bool](@($NameRows | Where-Object { $_.State -eq 'FAIL' }).Count -or @(Get-DnsOther).Count) }
function Save-NameFiles([string]$Place) {
    if (-not $NameItems.Count) { return }
    Save-Table @(Get-NameTable) (Join-Path $Place 'DNS-Names.csv')
    Set-Content -LiteralPath (Join-Path $Place 'DNS-Names.txt') -Value @(Get-NameListText) -Encoding UTF8
    if (Test-DnsAsk) { Set-Content -LiteralPath (Join-Path $Place 'DNS-To-Ask-For.txt') -Value @(Get-DnsText) -Encoding UTF8 }
}

# One line for every run and every server, in a file beside the folders of the runs. So a repair can be followed: which names are
# good again, and which ones are new.
# When it is open in Excel, it cannot be written: this must not end the test.
function Save-NameHistory([string[]]$Servers) {
    $file = Join-Path $Folder 'DNS-History.csv'
    try { Add-NameHistory $file $Servers }
    catch { Write-Say "This run does not stand in DNS-History.csv, because the file cannot be read or written: $(Get-ErrorText $_)" }
}
function Add-NameHistory([string]$File, [string[]]$Servers) {
    $there = [bool](Get-Item -LiteralPath $File @Quiet).Length
    $old = @(if ($there) { Import-Csv -LiteralPath $File })
    $names = @($NameItems | ForEach-Object { $_.Name })
    $rows = @(foreach ($s in $Servers) {
            $bad = @($NameRows | Where-Object { $_.Server -eq $s -and $_.State -ne 'OK' } | ForEach-Object { $_.Name })
            if ($s -in $NameDead) { $bad = $names }
            $last = @($old | Where-Object { $_.Server -eq $s })[-1]
            if ($last) { Show-NameHistory $s $last $bad $names }
            [pscustomobject]@{ Time = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'); Node = $env:COMPUTERNAME; Server = $s; Names = $names.Count
                Good = $names.Count - $bad.Count; NoRightAddress = $bad -join ' ' }
        })
    $lines = @($rows | ConvertTo-Csv @NoType | Select-Object -Skip ([int]$there))            # the names of the columns stand there already
    Add-Content -LiteralPath $File -Value $lines -Encoding UTF8
}
function Show-NameHistory([string]$Server, $Last, [string[]]$Bad, [string[]]$Names) {
    $was = @($Last.NoRightAddress -split ' ' | Where-Object { $_ -and $_ -in $Names })
    $mended = @($was | Where-Object { $_ -notin $Bad })
    $new = @($Bad | Where-Object { $_ -notin $was })
    if (-not $was.Count -and -not $Bad.Count) { return }
    $some = { param($List) if ($List.Count) { " ($(Get-Some $List 3))" } }
    Write-Say ("${Server}, compared with $($Last.Time): good again: $($mended.Count)$(& $some $mended), " +
        "new faults: $($new.Count)$(& $some $new), still without a right address: $($Bad.Count - $new.Count).")
}
#endregion
