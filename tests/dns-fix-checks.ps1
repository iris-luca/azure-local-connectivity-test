# The checks of part 2 (DNS): -Fix, -WatchMinutes, dead servers. Run-Checks.ps1 loads this file after dns-node.ps1.

# These checks are about the repair, not about the names. So a dozen of the names is enough, and a busy computer looks them up in time.
$DnsWait = 500, 700, 900
$wholeList = ${function:Get-NameList}; $keepName = 'eastus-gas.guestconfiguration.azure.com', 'eastus.dp.kubernetesconfiguration.azure.com', 'login.microsoftonline.com', 'mcr.microsoft.com'
function Get-NameList { $all = @(& $wholeList); @($all | Where-Object { $_.Own -or $_.Name -in $keepName }) + @($all | Where-Object { -not $_.Own -and $_.Name -notin $keepName } | Select-Object -First 8) }

# ==== -Fix
$Fix = $true; $undo = Join-Path $script:Place 'DNS-Undo.ps1'
$said = Invoke-Dns @($dead.Ip, $whole.Ip) @('', 'y')
Check 'Q-84' '-Fix takes the dead server out after a yes, tests again, and only the second result counts' (-not $said -and ($made -join '|') -eq "set 7 $($whole.Ip)|clear") "$said $($made -join '|') $Screen"
Check 'Q-85' 'the way back is written down before' ((Get-Content -LiteralPath $undo -Raw) -match "Set-DnsClientServerAddress -InterfaceIndex 7 -ServerAddresses '$($dead.Ip)', '$($whole.Ip)'") (Get-Content -LiteralPath $undo -Raw)
$said = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', ''); Check 'Q-86' 'without a yes, nothing is changed' (-not $made.Count -and $said -match 'dns-dead' -and $Screen -match 'It stays as it was') "$($made -join '|') $said"
$realDhcp = ${function:Test-DhcpDns}; function Test-DhcpDns { return $true }; $null = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y'); ${function:Test-DhcpDns} = $realDhcp
$said = @(Get-Content -LiteralPath $undo)[-1]; Check 'Q-106' 'when the servers came from DHCP, the way back is DHCP' ($said -eq 'Set-DnsClientServerAddress -InterfaceIndex 7 -ResetServerAddresses') $said
$inCluster = $true; $said = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y', 'y'); $inCluster = $false
Check 'Q-87' 'on a running cluster, the DNS servers stay' (-not $made.Count -and $Screen -match 'part of a cluster') ($made -join '|')
$wasCluster = 'Automatic'; $null = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y', 'y'); $said = "$($made.Count) $($Screen -match 'part of a cluster')"
$wasCluster = 'Disabled'; $null = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y'); $said += ", $($made.Count) $($Screen -match 'part of a cluster')"; $wasCluster = ''
Check 'Q-123' 'also while its cluster service is stopped. A new node has this service too, but switched off' ($said -eq '0 True, 2 False') "$said $Screen"
$isDns = $true; $null = Invoke-Dns @($dead.Ip, $whole.Ip) @('y', 'y'); $isDns = $false
Check 'Q-124' 'a DNS server without its commands is a DNS server all the same: -Fix changes nothing' (-not $made.Count -and $Screen -match 'This computer is a DNS server, so nothing was changed') "$($made -join '|') $Screen"
$noDomain = New-Dns; $null = Invoke-Dns @($dead.Ip, $noDomain.Ip) @('n', 'y'); $said = "$($made.Count) $(($Screen -replace '\s+', ' ') -match 'The dead server stays in the settings for now')"
$DnsServer = , $noDomain.Ip; $null = Invoke-Dns @($whole.Ip) @('n', 'y'); $DnsServer = @(); $said += ", $($made.Count) $($Screen -match 'faults of their own')"
Check 'Q-125' 'a server that does not know your domain is never set, not after a dead one either' ($said -eq '0 True, 0 True') "$said $Screen"
$wasOpen = $OpenDns; $OpenDns = "^$([regex]::Escape($whole.Ip))$"; $null = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y'); $said = "$($made.Count)"
$realName = ${function:Get-DomainName}; ${function:Get-DomainName} = { return '' }          # nobody gave the domain, and this computer is in none
$null = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'y'); $said += " $($made.Count)"; $OpenDns = $wasOpen
Check 'Q-126' 'and no public one, also when your domain was not tested' ($said -eq '0 0' -and $Screen -match 'faults of their own') "$said $($made -join '|') $Screen"
$null = Invoke-Dns @($dead.Ip, $whole.Ip) @('n', 'n'); ${function:Get-DomainName} = $realName
Check 'Q-127' 'when your domain was not tested, the question says so' (($Screen -replace '\s+', ' ') -match 'Nobody has tested whether they know your domain') $Screen
$DnsServer = , $whole.Ip; $said = Invoke-Dns @($hides.Ip) @('y'); $DnsServer = @()
Check 'Q-88' 'the servers of -DnsServer are set when they have no fault' ($made -join '|' -eq "set 7 $($whole.Ip)|clear") "$($made -join '|') $Screen"
$DnsServer = , $hides.Ip; $said = Invoke-Dns @($whole.Ip) @('n', 'y'); $DnsServer = @()
Check 'Q-89' 'and they are not set when they have one' (-not $made.Count -and $Screen -match 'faults of their own') "$($made -join '|') $Screen"
Set-Content -LiteralPath $HostsFile -Value '# login.microsoftonline.com', '10.1.1.1 login.microsoftonline.com', '10.1.1.2 printer'
$null = Invoke-Dns @($hides.Ip) @('n', 'y'); $said = @(Get-Content -LiteralPath $HostsFile) -join '|'; & ([scriptblock]::Create(@(Get-Content -LiteralPath $undo)[-1])); $back = @(Get-Content -LiteralPath $HostsFile).Count
Check 'Q-90' 'the hosts file loses only the lines with names of Microsoft, and the way back brings them again' ($said -eq '# login.microsoftonline.com|10.1.1.2 printer' -and $back -eq 3) "$said $back"
$lines = '10.1.1.1 login.microsoftonline.com', '10.0.0.5 nas01.corp.test   # share for the windows PCs', '10.0.0.11 azurelocal-n1.corp.test azurelocal-n1', '10.0.0.9 windows-fs1', '10.1.1.2 mcr.microsoft.com intranet.corp.test', "# B$([char]0xFC)ro"
[System.IO.File]::WriteAllLines($HostsFile, [string[]]$lines, [System.Text.Encoding]::GetEncoding(28591)); $null = Invoke-Dns @($hides.Ip) @('n', 'y')
$said = @([System.IO.File]::ReadAllLines($HostsFile, [System.Text.Encoding]::GetEncoding(28591))) -join '|'; $text = $Screen -replace '\s+', ' '
Check 'Q-128' 'a server of your own with windows or azure in its name stays, a comment too, and every line is shown before' ($said -eq (@($lines | Select-Object -Skip 1) -join '|') -and $text -match 'fixed address: 1: 10\.1\.1\.1 login\.microsoftonline\.com' -and $text -match 'Line 5 of the hosts file has a name of Microsoft and one of your own') "$said $Screen"
Clear-Run; $script:PartNo = 1; Test-HostsFile *> $null; $said = "$($Findings.State) $($Findings.Text)"
$own = [System.Text.Encoding]::UTF8.GetBytes("# B$([char]0xFC)ro $([char]0x20AC)`r`n10.1.1.2 printer`n"); $bom = [byte[]](0xEF, 0xBB, 0xBF)
[System.IO.File]::WriteAllBytes($HostsFile, [byte[]]($bom + $own + [System.Text.Encoding]::ASCII.GetBytes("10.1.1.1 login.microsoftonline.com`r`n# end"))); $null = Invoke-Dns @($hides.Ip) @('n', 'y')
$bytes = [System.IO.File]::ReadAllBytes($HostsFile) -join ' '
Check 'Q-148' 'every other byte of the hosts file stays: its first mark, letters of every kind, and the end of every line' ($bytes -eq (($bom + $own + [byte[]](35, 32, 101, 110, 100)) -join ' ')) $bytes
Set-Content -LiteralPath $HostsFile -Value '10.1.1.1 login.microsoftonline.com', '# end' -Encoding Unicode; $was = [System.IO.File]::ReadAllBytes($HostsFile) -join ' '; $null = Invoke-Dns @($hides.Ip) @('n', 'y')
Check 'Q-149' 'a hosts file in Unicode is not touched, and the reason is said' (([System.IO.File]::ReadAllBytes($HostsFile) -join ' ') -eq $was -and ($Screen -replace '\s+', ' ') -match 'saved as Unicode') $Screen
Check 'Q-129' 'part 1 names the lines too, and only those with a name of Microsoft' ($said -match '^FAIL .*1 line with names of Microsoft: line 4: 10\.1\.1\.2 mcr') $said
Set-Content -LiteralPath $HostsFile -Value '# nothing'
Clear-Run; $script:IsAdmin = $false; $script:PartNo = 2; Add-Fail 'x' 'dns-dead' *> $null; $said = "$(Invoke-NameFix @() 6>&1)"; Check 'Q-91' 'without an administrator, -Fix changes nothing and says so' ($said -match 'only in PowerShell as Administrator') $said
$said = Invoke-Dns @($whole.Ip); Check 'Q-92' '-Fix without a fault asks nothing' ($Screen -match 'there is nothing to\s+repair') $Screen
$Fix = $false

# ==== -WatchMinutes
$turns = New-Dns @{ 'k8s.edge.test' = 'TURN A 20.1.1.2 | NX | NX | A 20.1.1.2' }; $WatchSeconds = 0.1
Clear-Run; $script:PartNo = 2; $said = (Watch-Name @($turns.Ip, $dead.Ip) $list 2 6>&1 | ForEach-Object { "$_" }) -join "`n"
$rows = @(Import-Csv -LiteralPath (Join-Path $script:Place 'DNS-Watch.csv'))
Check 'Q-93' 'a name that comes and goes is seen, with the time, and a server that stays dead is one line' ($said -match 'k8s\.test has no right address: NXDOMAIN at k8s\.edge\.test' -and $said -match 'k8s\.test has a right address again' -and @($rows | Where-Object { $_.Server -eq $dead.Ip }).Count -eq 1 -and @($Findings | Where-Object { $_.Cause -eq 'dns-flap' }).Count -eq 1) "$said $($rows.Count) $($Findings.Count)"
Clear-Run; $null = Watch-Name @($whole.Ip) $list 0.3 6>&1; Check 'Q-94' 'answers that stay the same are good' ("$($Findings.State)" -eq 'OK') "$($Findings.Text)"

$mended = New-Dns @{ 'k8s.edge.test' = "TURN NX | NX$(' | A 20.1.1.2' * 400)" }; Clear-Run; $script:PartNo = 2; $null = Watch-Name @($mended.Ip) $list 1.5 6>&1
Check 'Q-130' 'a repair during the watch is good news' ("$($Findings.State)" -eq 'OK' -and $Findings[0].Text -match "$([regex]::Escape($mended.Ip)) was repaired.*1 name \(k8s\.test\)") "$($Findings.State) $($Findings.Text)"
$turned = New-Dns @{ 'k8s.edge.test' = "TURN A 20.1.1.2$(' | A 146.112.61.106' * 400)" }; Clear-Run; $script:PartNo = 2; $said = (Watch-Name @($turned.Ip) $list 1.5 6>&1 | ForEach-Object { "$_" }) -join "`n"
Check 'Q-131' 'the address of a filter counts as no right address there too' ("$($Findings.State) $($Findings.Cause)" -eq 'FAIL dns-flap' -and $said -match 'k8s\.test has no right address: address 146\.112\.61\.106') "$($Findings.Text) $said"
$file = Join-Path $script:Place 'open.csv'; $script:Unwritten = @(); Add-WatchLine $file 'one'; $hold = [System.IO.File]::Open($file, 'Open', 'Read', 'Read'); Add-WatchLine $file 'two'; $said = "$($script:Unwritten.Count)"; $hold.Dispose(); Add-WatchLine $file 'three'
Check 'Q-132' 'a file of the watch that is open in another program stops nothing, and no line is lost' ("$said $($script:Unwritten.Count) $(@(Get-Content -LiteralPath $file) -join ',')" -eq '1 0 one,two,three') "$said $(@(Get-Content -LiteralPath $file) -join ',')"
$turns2 = New-Dns @{ 'k8s.edge.test' = 'TURN A 20.1.1.2 | NX' }; Clear-Run; $script:PartNo = 2; $script:Way = 'http://proxy.corp.test:8080'; $null = Watch-Name @($turns2.Ip) $list 1.5 6>&1; $script:Way = ''
Check 'Q-150' 'with a proxy, a name that comes and goes is a note, as in the test before' ("$($Findings.State) $($Findings.Cause)" -eq 'NOTE dns-flap') "$($Findings.State) $($Findings.Text)"

# ==== dead servers, and the files
$said = Invoke-Dns @($dead.Ip, $whole.Ip); $table = @(Get-NameTable); $html = @(Get-NamePage) -join ''
Check 'Q-133' 'one dead server and one good one: the dead one is one fault of its own, and no name is bad' (@($table | Where-Object { $_.Result -ne 'OK' }).Count -eq 0 -and $table[0].($dead.Ip) -eq 'the server gives no answer' -and $html -match "Not one name has an address on: $([regex]::Escape($dead.Ip))\." -and $html -match "All \d+ names have a right address on: $([regex]::Escape($whole.Ip))\.") "$($table[0]) $html"
$said = foreach ($s in @(, $dead.Ip), @($dead.Ip, $whole.Ip)) { Clear-Run; $script:PartNo = 2; $script:Way = 'http://proxy.corp.test:8080'; Test-AllNames @() $s $list $false *> $null; "$($Findings.State)" }
Check 'Q-139' 'with a proxy, a dead server is only a note, but no DNS server at all is a fault: nothing was tested' (($said -join ', ') -eq 'NOTE FAIL, NOTE OK OK') ($said -join ', ')
$blind = New-Dns ($corp + @{ '*.com' = 'SERVFAIL'; '*.net' = 'SERVFAIL'; '*.org' = 'SERVFAIL'; '*.ms' = 'SERVFAIL'; '*.io' = 'SERVFAIL' })
$said = Invoke-Dns @($blind.Ip, $whole.Ip); $text = @(Get-DnsText) -join "`n"; $table = @(Get-NameTable)
Check 'Q-143' 'a server that finds out nothing stands in the text for the DNS team, with the commands that show why' ((Test-DnsAsk) -and $text -match "WHAT IS WRONG\s+- The DNS server $([regex]::Escape($blind.Ip)) is there, but" -and $text -match 'Test-DnsServer -IPAddress' -and $table[0].($blind.Ip) -eq 'the server finds out no name' -and $table[0].Result -eq 'OK') "$said $text"
$spots = @((& $spot $blind.Ip), (& $spot $whole.Ip)); $said = @(foreach ($through in '', 'http://proxy.corp.test:8080') { Clear-Run; $script:PartNo = 2; $script:Way = $through; Test-AllNames $spots @($blind.Ip, $whole.Ip) @(Get-NameList) $false *> $null
        "$(@($Findings | Where-Object { $_.State -ne 'OK' } | ForEach-Object { $_.State }) -join ' ') $(@(Get-WantedServer $spots) -join ' ')".Trim() }) -join ', '
Check 'Q-144' '-Fix takes it out, but not when the node has a proxy: then it is enough that it knows your domain' ($said -eq "FAIL $($whole.Ip), NOTE") $said
$six = New-Object FakeNames '::1', $true, $true; foreach ($k in $blind.Own.Keys) { $six.Own[$k] = $blind.Own[$k] }; $DnsPort['::1'] = $six.Port; $null = $servers.Add($six)
$said = @(foreach ($through in '', 'http://proxy.corp.test:8080') { Clear-Run; $script:PartNo = 2; $script:Way = $through; Test-AllNames @() @('::1') @(Get-NameList) $false *> $null; "$(@($Findings | ForEach-Object { "$($_.State) $($_.Cause)".Trim() }) -join ' ')" }) -join ', '
Check 'Q-151' 'the only DNS server is an IPv6 one that finds out nothing: a fault, and with a proxy it is enough' ($said -eq 'NOTE dns-fail FAIL dns-fail OK, NOTE dns-fail OK') $said
Clear-Run; Test-NameSettings @([pscustomobject]@{ Server = 'fd00::53'; Port = 'Mgmt'; Index = 7; Family = 'IPv6'; Gate = $true }) *> $null; $said = "$(@($Findings | ForEach-Object { "$($_.State) $($_.Text)" }) -join ' / ')"
Check 'Q-152' 'a node with IPv6 DNS servers alone is not in order' ($said -match '^NOTE Only IPv6 DNS servers are set') $said
$history = Join-Path $Folder 'DNS-History.csv'; $before = @(Get-Content -LiteralPath $history).Count; $hold = [System.IO.File]::Open($history, 'Open', 'Read', 'Read'); $said = Invoke-Dns @($whole.Ip); $hold.Dispose()
$said2 = Invoke-Dns @($whole.Ip); Check 'Q-134' 'a history that is open in Excel ends nothing: it is said, and the next run is written on' (-not $said -and -not $said2 -and @(Get-Content -LiteralPath $history).Count -eq $before + 1 -and @(Import-Csv -LiteralPath $history)[-1].Server -eq $whole.Ip) "$said $said2 $before $(@(Get-Content -LiteralPath $history).Count)"
$mute = New-Dns; $mute.Mute = $true; $Chosen = , '2'; $DnsServer = , $mute.Ip; $all = @(Start-Test 6>&1); $DnsServer = @(); $dir = @(Get-ChildItem -LiteralPath $Folder -Directory | Sort-Object LastWriteTime)[-1].FullName
$there = @('Connectivity-Report.html', 'DNS-Names.txt', 'DNS-Names.csv', 'DNS-To-Ask-For.txt' | Where-Object { Test-Path -LiteralPath (Join-Path $dir $_) }).Count
Check 'Q-135' 'when every DNS server is dead, the report and all files are written all the same' ($all[-1] -eq 1 -and $there -eq 4 -and (Get-Content -LiteralPath (Join-Path $dir 'Connectivity-Report.html') -Raw) -match 'Not one name has an address on' -and (Get-Content -LiteralPath (Join-Path $dir 'DNS-Names.txt') -Raw) -match 'No DNS server gave an answer, so it is not known') "$($all[-1]) $there $($all -join ' ')"
$realFiles = ${function:Save-NameFiles}; $realPage = ${function:Get-NamePage}; ${function:Save-NameFiles} = { throw 'broken on purpose' }; ${function:Get-NamePage} = { throw 'broken on purpose' }
$Chosen = , '2'; $DnsServer = , $mute.Ip; $all = @(Start-Test 6>&1); $DnsServer = @(); ${function:Save-NameFiles} = $realFiles; ${function:Get-NamePage} = $realPage
$dir = @(Get-ChildItem -LiteralPath $Folder -Directory | Sort-Object LastWriteTime)[-1].FullName
Check 'Q-136' 'and a fault in the DNS files never takes the report away' (($all -join ' ') -match 'files of part 2 \(DNS\) could not be written' -and (Get-Content -LiteralPath (Join-Path $dir 'Connectivity-Report.html') -Raw) -match 'This part of the report could not be made') ($all -join ' ')
$script:Place = $Folder
