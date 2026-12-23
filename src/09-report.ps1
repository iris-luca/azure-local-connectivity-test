#region THE RESULT ====================================================================================================
# What is wrong, in the order in which it is solved, and what to ask for. Then the files.
function Get-Problem {
    $all = @(foreach ($key in $Causes.Keys) { Get-ProblemOf $key })
    $n = 0
    foreach ($p in @($all | Where-Object { $_.Hard }) + @($all | Where-Object { -not $_.Hard })) { $n++; $p.No = $n; $p }      # notes come last
}
function Get-ProblemOf([string]$Key) {
    $mine = @($Findings | Where-Object { $_.Cause -eq $Key })
    if (-not $mine.Count) { return }
    $c = $Causes[$Key]
    $do = $c.Do
    if ($Key -eq 'arc' -and $script:Connected) {
        $do = 'This node is connected to Azure, so the registration itself is done. When the same error comes again, open a case with Microsoft.'
    }
    [pscustomobject]@{ No = 0; Key = $Key; Hard = [bool]@($mine | Where-Object { $_.State -eq 'FAIL' }).Count
        Title = $c.Title; Means = $c.Means; Who = $c.Who; Do = $do; Lines = @($mine | ForEach-Object { $_.Text } | Select-Object -Unique) }
}

# The rules for the network team: every name that failed on the way, each rule once.
$WallCauses = 'wall-drop', 'wall-refuse', 'wall-name', 'wall-part', 'blocked-page', 'no-answer', 'inspect', 'proxy-refuse'
$NeedShort = [ordered]@{ register = 'registration'; note = 'registration (only a warning)'; deploy = 'deployment'; later = 'running cluster'
    seen = 'seen on a running cluster'; asked = 'you asked for it' }
function Get-RuleRow($Rows) {
    foreach ($g in @($Rows | Group-Object { "$($_.Address.Rule)|$($_.Address.Port)" })) {
        $first = $g.Group[0]
        $needs = @($g.Group | ForEach-Object { $_.Address.Need })
        $most = @($NeedShort.Keys | Where-Object { $_ -in $needs })[0]
        New-Rule $first.Address.Rule $first.Address.Port 'TCP' $NeedShort[$most] $(if ($first.Address.Tls) { 'yes' }) $first.Text
    }
}
function New-Rule([string]$To, [int]$Port, [string]$Protocol, [string]$NeededFor, [string]$NoTlsInspection = '', [string]$Seen = '') {
    [pscustomobject]@{ From = $script:From; To = $To; Port = $Port; Protocol = $Protocol; NeededFor = $NeededFor
        NoTlsInspection = $NoTlsInspection; Seen = $Seen }
}

# All rules that a node in East US needs, for a network team that wants the whole list and not only what fails now.
function Get-AllRule {
    Get-RuleRow @(Get-Address (Get-Maker) | ForEach-Object { [pscustomobject]@{ Address = $_; Text = '' } })
    foreach ($u in $UntestedRules) { New-Rule $u.Rule $u.Port 'TCP' $u.Why 'yes' }
    # With -KeyVault the vault stands in the table above under its own name.
    if (-not $KeyVault) { New-Rule '*.vault.azure.net' 443 'TCP' 'deployment: your own key vault' 'yes' }
    New-Rule 'time.windows.com' 123 'UDP' 'clock, when you have no time server of your own'
}

# The end of the screen: the problems, one by one, or the good news.
function Show-Result($Problems, $Rules) {
    Write-Head 'RESULT'
    if ($Tested.Count) {
        $good = @($Tested | Where-Object { $_.State -ne 'FAIL' }).Count
        Write-Say "$good of $($Tested.Count) addresses work from this node."
        $stop = @($Tested | Where-Object { $_.State -eq 'FAIL' -and $_.Address.Need -eq 'register' })
        if ($stop.Count) { Write-Marked '' "The registration with Azure Arc stops on $($stop.Count) of the others." Red }
    }
    if (-not @($Problems | Where-Object { $_.Hard }).Count) {
        $text = 'The parts that ran found no fault.'
        if ($Chosen.Count -eq 8) {
            $text = 'Every address that was tested works from this node. When the registration fails all the same, read part 8, and let the network ' +
                'team compare its rules with All-Rules-East-US.csv: some rules there have no single name that can be tested.'
        }
        Write-Marked 'OK    ' $text Green
    }
    foreach ($p in $Problems) { Show-Problem $p }
    if ($Rules.Count) {
        Write-Host ''
        $many = if ($Rules.Count -eq 1) { '1 rule' } else { "$($Rules.Count) rules" }
        Write-Say "For the network team, ${many}: Rules-To-Ask-For.txt is a text for a mail, Rules-To-Ask-For.csv is a table."
    }
    $lost = @($Tested | Where-Object { $_.State -eq 'FAIL' -and $_.Cause -like 'dns-*' }).Count
    if ($lost) { Write-Say "DNS gives no right address for $lost of the addresses, so the way to them is not tested. Test again when DNS is repaired." }
    if (Test-DnsAsk) {
        Write-Host ''
        Write-Say 'For the DNS team: DNS-To-Ask-For.txt is a text for a mail. It says where each name breaks, how to see it, and how to repair it.'
    }
    if ($NameItems.Count) { Write-Say "The whole list of what must be looked up: DNS-Names.txt ($($NameItems.Count) names, and the domains behind them)." }
}
function Show-Problem($Problem) {
    Write-Host ''
    if ($Problem.Hard) { Write-Marked "$($Problem.No). " $Problem.Title Red }
    else { Write-Marked "$($Problem.No). " "$($Problem.Title) (only a note)" Yellow }
    Write-Marked '   What it means  ' $Problem.Means
    Write-Marked '   Who            ' $Problem.Who
    Write-Marked '   What to do     ' $Problem.Do
    foreach ($line in @($Problem.Lines | Select-Object -First 6)) { Write-Marked '   - ' $line }
    if ($Problem.Lines.Count -gt 6) { Write-Marked '   - ' "and $($Problem.Lines.Count - 6) more, all in the report" }
}

# The text for the network team, ready for a mail.
function Get-RuleText($Rules) {
    "Please allow these outgoing connections for the Azure Local node $env:COMPUTERNAME, address $script:From."
    "They were tested on $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm')) UTC and do not work now, or only in part."
    ''
    foreach ($r in @($Rules | Sort-Object Port, To)) { '  {0} {1,-5} {2,-62} {3}' -f $r.Protocol, $r.Port, $r.To, $r.NeededFor }
    ''
    'Allow them by name, not by single IP addresses: Azure changes the addresses all the time.'
    'Switch TLS inspection (HTTPS inspection) off for these names. Azure Local does not support it.'
    "Microsoft's list: https://learn.microsoft.com/azure/azure-local/concepts/firewall-requirements"
}

function Save-Report([string]$Place, $Problems, $Rules) {
    $rows = @(foreach ($t in $Tested) {
            $p = $t.Probe
            $issuer = ''; $root = ''
            if ($p.Chain.Count) { $issuer = Get-ShortName $p.Chain[0].Issuer; $root = Get-ShortName $p.Chain[-1].Subject }
            [pscustomobject]@{ Result = $t.State; Group = $Groups[$t.Address.Group]; Name = $t.Address.Name; Port = $t.Address.Port
                NeededFor = $NeedShort[$t.Address.Need]; What = $t.Text; Step = $p.Step; Status = $p.Status; Addresses = ($p.Ips -join ' ')
                Tls = $p.Tls; Certificate = $issuer; Root = $root; NameMs = $p.Ms.name; PortMs = $p.Ms.port; TlsMs = $p.Ms.tls
                AnswerMs = $p.Ms.answer; Error = $p.Error; Rule = $t.Address.Rule }
        })
    if ($rows.Count) { Save-Table $rows (Join-Path $Place 'Connectivity-Results.csv') }
    if ($Rules.Count) {
        Save-Table $Rules (Join-Path $Place 'Rules-To-Ask-For.csv')
        Set-Content -LiteralPath (Join-Path $Place 'Rules-To-Ask-For.txt') -Value @(Get-RuleText $Rules) -Encoding UTF8
    }
    Save-Table @(Get-AllRule | Select-Object From, To, Port, Protocol, NeededFor, NoTlsInspection) (Join-Path $Place 'All-Rules-East-US.csv')
    try { Save-NameFiles $Place } catch { Write-Say "The files of part 2 (DNS) could not be written: $(Get-ErrorText $_)" }
    Set-Content -LiteralPath (Join-Path $Place 'Connectivity-Report.html') -Value (Get-Page $Problems $Rules $rows) -Encoding UTF8
}
function Save-Table($Rows, [string]$File) { Set-Content -LiteralPath $File -Value @($Rows | ConvertTo-Csv @NoType) -Encoding UTF8 }
$NoType = @{}
if ($PSVersionTable.PSVersion.Major -lt 6) { $NoType.NoTypeInformation = $true }    # PowerShell 7 leaves the type line away by itself

# The report as one web page. Every text goes through Get-Safe, so that nothing in it can act as HTML.
function Get-Safe([string]$Text) { return [System.Net.WebUtility]::HtmlEncode($Text) }
$ColumnText = @{ NeededFor = 'Needed for'; Seen = 'What was seen'; What = 'What was seen'; To = 'Allow'; Tls = 'TLS'; Certificate = 'Certificate made by'
    BreaksAt = 'Breaks at'; HeldBy = 'Held by' }
function Get-Table($Rows, [string[]]$Columns) {
    $head = @($Columns | ForEach-Object { "<th>$(Get-Safe $(if ($ColumnText[$_]) { $ColumnText[$_] } else { $_ }))</th>" }) -join ''
    $body = @(foreach ($r in $Rows) {
            $cells = @($Columns | ForEach-Object { "<td>$(Get-Safe "$($r.$_)")</td>" }) -join ''
            "<tr class=""$("$($r.Result)".ToLowerInvariant())"">$cells</tr>"
        }) -join "`n"
    return "<div class=""wide""><table><tr>$head</tr>`n$body</table></div>"
}
function Get-Card($Problem) {
    $lines = @($Problem.Lines | ForEach-Object { "<li>$(Get-Safe $_)</li>" }) -join ''
    "<section class=""card $(if ($Problem.Hard) { 'fail' } else { 'note' })""><h3>$($Problem.No). $(Get-Safe $Problem.Title)</h3>"
    "<p>$(Get-Safe $Problem.Means)</p><p><b>Who:</b> $(Get-Safe $Problem.Who)</p>"
    "<p><b>What to do:</b> $(Get-Safe $Problem.Do)</p><ul>$lines</ul></section>"
}
function Get-Page($Problems, $Rules, $Rows) {
    $hard = @($Problems | Where-Object { $_.Hard }).Count
    $node = Get-Safe $env:COMPUTERNAME
    $from = Get-Safe $script:From
    $when = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm')
    $way = if ($script:Way) { " through the proxy $(Get-Safe $script:Way)" }
    $page = @("<!DOCTYPE html><html lang=""en""><head><meta charset=""utf-8""><title>Connectivity of $node</title><style>$PageStyle</style></head><body>"
        "<h1>Azure Local: connectivity of $node</h1>"
        "<p>Region East US. Tested on $when UTC from $from$way. Parts: $($Chosen -join ', ').</p>"
        $(if ($hard) { "<p class=""big bad"">$hard point$(if ($hard -gt 1) { 's' }) to solve</p>" } else { '<p class="big good">No fault found</p>' })
        @($Problems | ForEach-Object { Get-Card $_ }))
    if ($Rules.Count) {
        $page += "<h2>Rules to ask for</h2><p>From $from. Allow them by name, without TLS inspection.</p>"
        $page += Get-Table $Rules @('To', 'Port', 'Protocol', 'NeededFor', 'Seen')
    }
    try { $page += Get-NamePage } catch { $page += "<h2>DNS</h2><p>This part of the report could not be made: $(Get-Safe (Get-ErrorText $_))</p>" }
    $found = @($Findings | Where-Object { $_.Part -notin 5, 6 -or -not $_.Item } | Select-Object @{ n = 'Result'; e = { $_.State } }, Part, Text)
    $page += '<h2>What the parts found</h2>', (Get-Table $found @('Result', 'Part', 'Text'))
    if ($Rows.Count) {
        $bad = @($Rows | Where-Object { $_.Result -eq 'FAIL' }).Count
        $sorted = @($Rows | Sort-Object { @('FAIL', 'NOTE', 'OK').IndexOf($_.Result) }, Group, Name)
        $page += "<h2>All $($Rows.Count) addresses, $bad blocked</h2>"
        $page += Get-Table $sorted @('Result', 'Name', 'Port', 'What', 'NeededFor', 'Addresses', 'Tls', 'Certificate')
    }
    $page += '<p class="small">Made by Test-AzLocalConnectivity.ps1 1.1.0. This page holds names and addresses of your network, and lines from the log ' +
        'of the Arc agent. Screen.log also holds the name of your account. Read them before you send them to somebody.</p></body></html>'
    return ($page -join "`n")
}
# The names that fail, with one column for every DNS server.
function Get-NamePage {
    if (-not $NameItems.Count) { return }
    $servers = @(Get-TestedServer)
    $bad = @(Get-NameTable | Where-Object { $_.Result -ne 'OK' } | Sort-Object { @('FAIL', 'NOTE').IndexOf($_.Result) })
    $safe = Get-Safe (@($servers | Where-Object { $_ -notin $NameDead }) -join ', ')
    $dead = if ($NameDead.Count) { "<p class=""bad"">Not one name has an address on: $(Get-Safe ($NameDead -join ', ')).</p>" }
    if (-not $bad.Count) { return "<h2>DNS</h2>$dead<p>All $($NameItems.Count) names have a right address on: $safe.</p>" }
    "<h2>DNS: $($bad.Count) of $($NameItems.Count) names without a right address</h2>$dead<p>One column for every DNS server. The text for the DNS team is " +
    'in DNS-To-Ask-For.txt, the whole list of names in DNS-Names.txt.</p>'
    Get-Table $bad (@('Result', 'Name') + $servers + @('BreaksAt', 'Zone', 'HeldBy'))
}
$PageStyle = @'
body{font:15px/1.5 "Segoe UI",system-ui,sans-serif;margin:32px auto;max-width:1180px;padding:0 20px;color:#1d2733;background:#fff}
h1{font-size:26px;margin:0 0 4px}h2{font-size:19px;margin:34px 0 10px}h3{font-size:16px;margin:0 0 6px}
.big{font-size:21px;font-weight:600}.bad{color:#a4161a}.good{color:#1b6e3c}.small{color:#5b6775;font-size:13px;margin-top:30px}
.card{border:1px solid #d9dfe6;border-left:5px solid #a4161a;border-radius:6px;padding:14px 18px;margin:12px 0}.card.note{border-left-color:#b7791f}
.card p{margin:4px 0}.card ul{margin:8px 0 0;padding-left:20px;font-family:Consolas,monospace;font-size:13px;overflow-wrap:anywhere}
.wide{overflow-x:auto}table{border-collapse:collapse;width:100%;font-size:13px}
th,td{text-align:left;padding:5px 10px;border-bottom:1px solid #e4e8ed;vertical-align:top}th{background:#f3f5f8}
tr.fail td:first-child{color:#a4161a;font-weight:600}tr.note td:first-child{color:#8a5a00;font-weight:600}tr.ok td:first-child{color:#1b6e3c}
'@
#endregion
