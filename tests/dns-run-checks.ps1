# The checks of part 2 (DNS): a whole run on a node or on a DNS server, and its files. Run-Checks.ps1 loads this file after dns-node.ps1.

$said = Invoke-Dns @($whole.Ip); Check 'Q-70' 'a good DNS server: no fault, and every name of the list is asked' (-not $said -and $NameRows.Count -eq @(Get-NameList).Count -and $NameRows.Count -gt 80) "$said $($NameRows.Count)"
$said = Invoke-Dns @($whole.Ip, $hides.Ip)
Check 'Q-71' 'as at a customer: one of two servers has private zones without the names. Both are named, and only for that server' (@($Findings | Where-Object { $_.State -eq 'FAIL' -and $_.Cause -eq 'dns-zone' -and $_.Item -eq $hides.Ip }).Count -eq 2 -and $said -notmatch [regex]::Escape($whole.Ip)) $said
$text = @(Get-DnsText) -join "`n"
Check 'Q-72' 'the text for the DNS team: the zone, its holder, the way here and in public DNS' ($text -match "DNS SERVER $($hides.Ip): 1 NAME" -and $text -match "the zone $zone, held by azureprivatedns.net" -and $text -match "here it breaks: NXDOMAIN[\s\S]*in public DNS:[\s\S]*gas.traffic.test\s+= 20\.1\.1\.1") $text
Check 'Q-73' 'and the commands that show and repair it' ($text -match "Get-DnsServerZone -Name '$zone'" -and $text -match 'eastus-gas   CNAME   gas.traffic.test' -and $text -match 'Enable fallback to internet' -and $text -match "-Part 2 -DnsServer $($whole.Ip),$($hides.Ip)") $text
Save-NameFiles $script:Place; $page = @(Get-Content -LiteralPath (Join-Path $script:Place 'DNS-Names.txt')) -join "`n"; $table = @(Import-Csv -LiteralPath (Join-Path $script:Place 'DNS-Names.csv'))
Check 'Q-74' 'the list holds every name, the domains behind them and the zones that must not be there' (-not @(Get-NameList | Where-Object { $page -notmatch "(?m)^\s+$([regex]::Escape($_.Name))$" }).Count -and $page -match '(?m)^\s+arc-msedge\.net$' -and $page -match "(?m)^\s+$zone2$") $page.Length
$row = @($table | Where-Object { $_.Name -eq 'eastus-gas.guestconfiguration.azure.com' })[0]
Check 'Q-75' 'the table: one row for a name, one column for a server' ($table.Count -eq $NameItems.Count -and $row.Result -eq 'FAIL' -and $row.($whole.Ip) -eq '20.1.1.1' -and $row.($hides.Ip) -match 'private zone' -and $row.HeldBy -eq 'azureprivatedns.net') "$($table.Count) $row"
Check 'Q-76' 'every domain on the way of a name is in the list of the domains' (-not @($NameItems | ForEach-Object { $_.Name.Split('.')[-2..-1] -join '.' } | Where-Object { $_ -notin $NameDomains }).Count)
$html = (Get-NamePage) -join ''; Check 'Q-77' 'the web page has the names that fail, with a column for every server' ($html -match 'DNS: 2 of \d+ names without' -and $html -match "<th>$($hides.Ip)</th>") $html.Length

# ==== part 5 takes over the reason
$none = @{ Step = 'name'; Code = 'HostNotFound'; Ips = @(); Proxy = ''; Chain = @(); Error = '' }
$ask5 = { param($Name, $Code = 'HostNotFound') $none.Code = $Code; $v = Get-Verdict (New-Target $Name 443) $none; "$($v.State) $($v.Cause) $($v.Text)" }
$said = & $ask5 'eastus-gas.guestconfiguration.azure.com'; Check 'Q-78' 'part 5 names the server and the reason that part 2 found' ($said -match "^FAIL dns-zone no address\. DNS server $($hides.Ip): the private zone $zone") $said
$said = & $ask5 'graph.microsoft.com'; Check 'Q-79' 'Windows does not find a name that the DNS servers gave to part 2' ($said -match '^FAIL dns-client ') $said
$none.Ips = @('146.112.61.106'); $none.Step = 'tls'; $said = & $ask5 'graph.microsoft.com'; $none.Ips = @(); $none.Step = 'name'
Check 'Q-80' 'the address of a filter is a fault of DNS, whoever answers there' ($said -match '^FAIL dns-sink .*146\.112\.61\.106') $said
Clear-Run; $said = & $ask5 'graph.microsoft.com'; $said += ', ' + (& $ask5 'graph.microsoft.com' 'TryAgain')
Check 'Q-81' 'without part 2, only the fact is known' ($said -match '^FAIL dns-name DNS does not know this name, FAIL dns-dead') $said
Clear-Run; $script:NameBlind = , $hides.Ip; $said = @((& $ask5 'graph.microsoft.com'), (& $ask5 'graph.microsoft.com' 'TryAgain')) -join ', '; Clear-Run
Check 'Q-146' 'a DNS server that is there, but finds out nothing: part 5 names it, and speaks of no closed port 53' ($said -eq (@("FAIL dns-fail no address. DNS server $($hides.Ip) finds out no name of Azure") * 2 -join ', ')) $said

# ==== from run to run
Remove-Item -LiteralPath (Join-Path $Folder 'DNS-History.csv'); $null = Invoke-Dns @($hides.Ip); $first = $Screen
$wasOwn = $hides.Own["*.$zone"]; $null = $hides.Own.Remove("*.$zone"); $null = Invoke-Dns @($hides.Ip); $hides.Own["*.$zone"] = $wasOwn
Check 'Q-82' 'the second run says what is repaired and what still fails' ($first -notmatch 'compared with' -and ($Screen -replace '\s+', ' ') -match 'good again: 1 \(eastus-gas[^)]*\), new faults: 0, still without a right address: 1\.') $Screen
$rows = @(Import-Csv -LiteralPath (Join-Path $Folder 'DNS-History.csv')); Check 'Q-83' 'the history has one line for a run and a server' ($rows.Count -eq 2 -and [int]$rows[0].Good -eq [int]$rows[1].Good - 1 -and $rows[1].NoRightAddress -match '^eastus\.dp\.') ($rows | Out-String)

# ==== on the DNS server itself
$isDns = $true; $forward = , $hides.Ip
function Get-DnsServerZone { [CmdletBinding()] param() [pscustomobject]@{ ZoneName = $zone2; ZoneType = 'Primary'; IsReverseLookupZone = $false; MasterServers = $null }
    [pscustomobject]@{ ZoneName = 'corp.test'; ZoneType = 'Primary'; IsReverseLookupZone = $false; MasterServers = $null }
    [pscustomobject]@{ ZoneName = 'azurecr.io'; ZoneType = 'Forwarder'; IsReverseLookupZone = $false; MasterServers = @($dead.Ip) } }
function Get-DnsServerForwarder { [CmdletBinding()] param() [pscustomobject]@{ IPAddress = $forward; UseRootHint = $true } }
function Get-DnsServerRecursion { [CmdletBinding()] param() [pscustomobject]@{ Enable = $true } }
$DnsServer = , $hides.Ip; $said = Invoke-Dns @($hides.Ip); $DnsServer = @(); $isDns = $false
Check 'Q-95' 'on the DNS server itself: its own zone that hides a name is named' ($said -match "FAIL dns-zone This DNS server holds the zone $zone2 itself \(Primary\).*Missing there: eastus\.dp\.kubernetesconfiguration\.azure\.com" -and $said -notmatch 'holds the zone corp\.test') $said
Check 'Q-96' 'and every forwarder is tested: one hides names, one is dead' ($said -match "The forwarder $($hides.Ip) gives no address for 1 name \(eastus-gas" -and $said -match "The forwarder $($dead.Ip) for the zone azurecr.io gives no answer") $said
Check 'Q-97' 'both stand in the text for the DNS team' ((@(Get-DnsText) -join "`n") -match "ALSO SEEN[\s\S]*The forwarder $($dead.Ip) for the zone azurecr\.io") (@(Get-DnsText) -join "`n")
$isDns = $true; $gone = New-Dns ($corp + @{ 'cdn.oneget.org' = 'NX oneget.org ns1.azure-dns.com'; 'graph.microsoft.com' = 'NX' }); $forward = , $gone.Ip
function Get-DnsServerZone { [CmdletBinding()] param() }
$DnsServer = , $gone.Ip; $null = Invoke-Dns @($gone.Ip); $said = @($Findings | Where-Object { $_.Item -eq 'role' -and $_.State -ne 'OK' } | Sort-Object State | ForEach-Object { $_.State + ' ' + ($_.Text -replace '^.*for 1 name .(\S+)\).*$', '$1') }) -join ', '
Check 'Q-137' 'a name that was only seen is a note for a forwarder too, and any other one is a fault' ($said -eq 'FAIL graph.microsoft.com, NOTE cdn.oneget.org') $said
$world['graph.microsoft.com'] = 'NX microsoft.com ns1.azure-dns.com'; $null = Invoke-Dns @($gone.Ip); $said = @($Findings | Where-Object { $_.Item -eq 'role' -and $_.State -eq 'FAIL' }).Count; $null = $world.Remove('graph.microsoft.com')
Check 'Q-138' 'and a name that is gone in public DNS as well is no fault of the forwarder' (-not $said) (@($Findings | ForEach-Object { "$($_.State) $($_.Text)" }) -join ' / '); $DnsServer = @(); $isDns = $false
$blind = New-Dns ($corp + @{ '*.com' = 'SERVFAIL'; '*.net' = 'SERVFAIL'; '*.org' = 'SERVFAIL'; '*.ms' = 'SERVFAIL'; '*.io' = 'SERVFAIL' }); $forward = , $blind.Ip; $isDns = $true
$DnsServer = , $whole.Ip; $said = Invoke-Dns @($whole.Ip); $DnsServer = @(); $isDns = $false
Check 'Q-142' 'a forwarder that is there, but finds out nothing itself, is one fault' ($said -match "^FAIL dns-fail The forwarder $([regex]::Escape($blind.Ip)) is there, but it finds out no name of Azure[^/]*$") $said
function Get-DnsServerZone { [CmdletBinding()] param() [pscustomobject]@{ ZoneName = '.'; ZoneType = 'Primary'; IsReverseLookupZone = $false; MasterServers = $null } }
$roots = New-Dns @{ '*.com' = 'NX . dc1.corp.test'; '*.net' = 'NX . dc1.corp.test'; '*.ms' = 'NX . dc1.corp.test'; '*.org' = 'NX . dc1.corp.test' }
$isDns = $true; $DnsServer = , $roots.Ip; $said = Invoke-Dns @($roots.Ip); $DnsServer = @()
$Fix = $true; $script:Screen = "$(Invoke-NameFix @() 6>&1)"; $Fix = $false; $isDns = $false
Check 'Q-107' '-Fix changes nothing on a DNS server' (-not $made.Count -and $Screen -match 'This computer is a DNS server, so nothing was changed') $Screen
Check 'Q-105' 'on a DNS server with the root zone: one sentence, not a list of all names' ($said -match "FAIL dns-zone This DNS server holds the root zone '\.' itself \(Primary\)\. So it asks nobody else" -and $said -notmatch 'Missing there') $said
Remove-Item function:Get-DnsServerZone, function:Get-DnsServerForwarder, function:Get-DnsServerRecursion
$more = 'eastus2-gas.guestconfiguration.azure.com', 'agentserviceapi.guestconfiguration.azure.com'
foreach ($n in $more) { $a = $n.Replace('.guest', '.privatelink.guest'); $world[$n] = "CNAME $a"; $world[$a] = "CNAME $($n.Split('.')[0]).traffic.test"; $world["$($n.Split('.')[0]).traffic.test"] = 'A 20.1.1.9' }
$own = New-Dns ($corp + @{ "*.$zone" = "NX $zone dc1.corp.test" }); $null = Invoke-Dns @($own.Ip); $text = @(Get-DnsText) -join "`n"
$said = @([regex]::Matches($text, "Add-DnsServerResourceRecordCName -ZoneName '$zone' -Name '([^']+)' -HostNameAlias '([^']+)'") | ForEach-Object { "$($_.Groups[1].Value)=$($_.Groups[2].Value)" }) -join ' '
Check 'Q-103' 'a zone on your own server: one command for every missing name' ($said -eq 'eastus-gas=gas.traffic.test eastus2-gas=eastus2-gas.traffic.test agentserviceapi=agentserviceapi.traffic.test' -and $text -notmatch 'Azure portal') "$said $text"
foreach ($n in $more) { $null = $world.Remove($n) }

# ==== what was given at the start
$wrong = { param([string[]]$Dns = @(), [string[]]$Extra = @(), [string]$Dom = '', [string]$Clu = '') $DnsServer = $Dns; $ExtraName = $Extra; $Domain = $Dom; $ClusterName = $Clu; Get-WrongName }
$Chosen = , '2'; $said = @((& $wrong @('dc1')), (& $wrong @() @('10.0.0.1')), (& $wrong @() @('server1')), (& $wrong @() @() 'contoso..com'), (& $wrong @() @() '' 'a name'), (& $wrong @('10.0.0.1', 'fd00::1') @('a.contoso.com') 'contoso.com' 'clu-1'))
Check 'Q-98' 'a wrong address or name is refused before anything is asked' (($said[0..4] -match '^-(DnsServer|ExtraName|Domain|ClusterName) takes').Count -eq 5 -and -not $said[5]) ($said -join ' | ')
$said = @('010.0.0.1', '001.001.001.001', '1.1', '10.0.53' | ForEach-Object { & $wrong @($_) }) -match 'takes addresses such as'
$plain = @('::ffff:8.8.8.8', '2001:4860:4860:0:0:0:0:8888', '10.0.0.1' | ForEach-Object { Get-PlainIp $_ })
Check 'Q-147' 'an address that Windows reads in its own way is refused, and a public server is known in every form' ($said.Count -eq 4 -and ($plain -join ' ') -eq '8.8.8.8 2001:4860:4860::8888 10.0.0.1' -and @($plain -match $OpenDns).Count -eq 2) "$($said.Count) $($plain -join ' ')"
$Chosen = , '5'; $said = & $wrong @('10.0.0.1'); Check 'Q-99' '-DnsServer without part 2 is refused' ($said -match 'belong to part 2') $said
