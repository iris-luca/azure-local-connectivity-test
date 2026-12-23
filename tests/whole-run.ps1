# The whole script against a whole network. Run-Checks.ps1 loads this file.
$netGood = & $start '127.0.0.20' 443 'tls' $good; $null = & $start '127.0.0.20' 80 'web' $null; $null = & $start '127.0.0.20' 8084 'tls' $good
$null = & $start '127.0.0.21' 443 'tls' $fake                 # opens the encryption
$null = & $start '127.0.0.22' 443 'reset' $null               # filters by name
[FakeDns]::Default = '127.0.0.20'; foreach ($n in $names) { $null = $map.Remove($n) }
$out = Join-Path $temp 'runs'; $Folder = $out
function Invoke-Whole { Clear-Run; $script:From = '10.0.0.15'; $script:Screen = (Start-Test 6>&1 | ForEach-Object { "$_" }) -join "`n"; $script:Dir = @(Get-ChildItem $out -Directory | Sort-Object LastWriteTime)[-1].FullName }

$Chosen = 5, 6
Invoke-Whole
Check 'W-01' 'all good: every address works, the download too, and no rule is asked for' ($Screen -match 'Every|found no fault' -and $Screen -match 'complete and\s+unchanged' -and -not (Test-Path (Join-Path $Dir 'Rules-To-Ask-For.csv'))) $Screen
Check 'W-02' 'the relay names that Azure gives out are tested' (@($Tested | Where-Object { $_.Address.Name -eq 'azgn-eastus-one.servicebus.windows.net' -and $_.State -eq 'OK' }).Count -eq 1)

$map['hciarcvmscontainerregistry.azurecr.io'] = '203.0.113.9'; $map['ecpacr.azurecr.io'] = '203.0.113.9'
$map['eastus.data.mcr.microsoft.com'] = '203.0.113.9'
$map['gbl.his.arc.azure.com'] = '127.0.0.22'; $map['eus.his.arc.azure.com'] = '127.0.0.22'
$map['login.microsoftonline.com'] = '127.0.0.21'; $map['graph.microsoft.com'] = '127.0.0.21'
$map['dp.stackhci.azure.com'] = 'none'
Invoke-Whole
$titles = @([regex]::Matches($Screen, '(?m)^\s+\d+\. +(.+)$') | ForEach-Object { $_.Groups[1].Value })
Check 'W-03' 'a bad firewall: four causes, in the order in which they are solved' (($titles -join '|') -eq (@('dns-name', 'inspect', 'wall-drop', 'wall-name' | ForEach-Object { $Causes[$_].Title }) -join '|')) ($titles -join ' | ')
$rules = @(Import-Csv (Join-Path $Dir 'Rules-To-Ask-For.csv'))
Check 'W-04' 'the rules: each one once, the wide rule instead of single names, and none for a name that DNS does not give' (@($rules | Where-Object { $_.To -eq '*.his.arc.azure.com' }).Count -eq 1 -and @($rules | Where-Object { $_.To -eq '*.data.mcr.microsoft.com' }).Count -eq 1 -and $rules.Count -eq 6 -and $Screen -match 'DNS gives no right address for 1 of') (@($rules | ForEach-Object { $_.To }) -join ' ')
$text = Get-Content -LiteralPath (Join-Path $Dir 'Rules-To-Ask-For.txt') -Raw
Check 'W-05' 'the text for the network team names the node, the rules and the inspection' ($text.Contains("address $script:From.") -and $text -match 'hciarcvmscontainerregistry\.azurecr\.io' -and $text -match 'TLS inspection') $text
$html = Get-Content -LiteralPath (Join-Path $Dir 'Connectivity-Report.html') -Raw
Check 'W-06' 'the report has every address and the points to solve' ($html -match '4 points to solve' -and @([regex]::Matches($html, '<tr class="')).Count -gt 80) $html.Length
Check 'W-07' 'the number of addresses that stop the registration is right' ($Screen -match 'stops on 7 of the others') ([regex]::Match($Screen, 'The registration with[^\n]*').Value)
if ($Keep) {
    $null = New-Item -ItemType Directory -Path $Keep -Force
    Copy-Item -Path (Join-Path $Dir '*') -Destination $Keep
    Set-Content -LiteralPath (Join-Path $Keep 'Screen.txt') -Value $Screen -Encoding UTF8
}
$null = $Findings.Add([pscustomobject]@{ Part = 8; State = 'NOTE'; Text = '<script>alert(1)</script>'; Cause = ''; Item = '' })
Check 'W-08' 'nothing in the report can act as HTML' ((Get-Page @() @() @()) -notmatch '<script>alert')

# A part that breaks must never look like a good result.
$realPart = ${function:Invoke-Part5}; ${function:Invoke-Part5} = { throw 'broken on purpose' }; $Chosen = , 5
Clear-Run; $all = @(Start-Test 6>&1); ${function:Invoke-Part5} = $realPart; $said = ($all | ForEach-Object { "$_" }) -join ' '
Check 'W-15' 'a part that breaks is a fault: end number 1, and no good news' ($all[-1] -eq 1 -and $said -match 'This test did not finish' -and $said -notmatch 'found no fault|Every address that was tested') $said

$Chosen = , 1; $code = @(Start-Test 6>$null)[-1]
Check 'W-09' 'one part alone runs, and the end is a number' ($code -in 0, 1) $code
$run = "`$ExecutionContext.SessionState.LanguageMode = 'ConstrainedLanguage'; & '$tool'; exit `$LASTEXITCODE"
$said = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -Command $run 2>&1 6>&1 | Out-String
Check 'W-10' 'on a node with restricted PowerShell, the script says so and stops with 2' ($LASTEXITCODE -eq 2 -and $said -match 'Application Control' -and $said -notmatch 'Exception|CannotCreate') "$LASTEXITCODE $said"

# Started as the customer does it: with -File, where a list arrives as one text
$exe = (Get-Process -Id $PID).Path
$said = & $exe -NoProfile -ExecutionPolicy Bypass -File $tool -Part 4,1 -Folder $out 2>&1 | Out-String
Check 'W-11' 'two parts, started with -File' ($LASTEXITCODE -in 0, 1 -and @([regex]::Matches($said, '== PART')).Count -eq 2 -and $said -match 'PART 1 of 8[\s\S]*PART 4 of 8') "$LASTEXITCODE $said"
$said = & $exe -NoProfile -ExecutionPolicy Bypass -File $tool -Part 9 -Folder $out 2>&1 | Out-String
Check 'W-12' 'a part that does not exist: one clear line and the end number 2' ($LASTEXITCODE -eq 2 -and $said -match 'STOP +-Part takes numbers') "$LASTEXITCODE $said"
$said = & $exe -NoProfile -ExecutionPolicy Bypass -File $tool -Part 1 -Proxy http://me:my-secret@proxy.contoso.com:8080 -Folder $out 2>&1 | Out-String
Check 'W-13' 'a proxy in a wrong form: one clear line and the end number 2, and its password is not shown' ($LASTEXITCODE -eq 2 -and $said -match 'STOP +-Proxy must look like' -and $said -match 'not:\s+proxy\.contoso\.com:8080|not:\s+http://proxy\.contoso\.com:8080' -and $said -notmatch 'my-secret') "$LASTEXITCODE $said"
$file = Join-Path $temp 'a-file'; Set-Content -LiteralPath $file -Value 'x'
$said = & $exe -NoProfile -ExecutionPolicy Bypass -File $tool -Part 1 -Folder "$file\sub" 2>&1 | Out-String
Check 'W-14' 'a folder that cannot be made: one clear line and the end number 2' ($LASTEXITCODE -eq 2 -and $said -match 'STOP +The folder for the report') "$LASTEXITCODE $said"
$said = & $exe -NoProfile -ExecutionPolicy Bypass -File $tool -Part 1 -DnsServers 10.0.0.1 -Folder $out 2>&1 | Out-String
Check 'W-16' 'a parameter that does not exist: one clear line and the end number 2' ($LASTEXITCODE -eq 2 -and $said -match 'STOP +This script has no parameter -DnsServers') "$LASTEXITCODE $said"
$said = & $exe -NoProfile -ExecutionPolicy Bypass -File $tool -Part 2 -DnsServer '10.0.0.1,' '10.0.0.2' -Folder $out 2>&1 | Out-String; $first = $LASTEXITCODE
$more = & $exe -NoProfile -ExecutionPolicy Bypass -File $tool -Part 2 -DnsServer '10.0.0.1' '10.0.0.2' -Folder $out 2>&1 | Out-String
Check 'W-18' 'a list with a space in it: one clear line and the end number 2' ($first -eq 2 -and $LASTEXITCODE -eq 2 -and $said -match 'STOP +A list has a comma between its parts, and no space' -and ($more -replace '\s+', ' ') -match 'not: 10\.0\.0\.2\..*has a comma between its parts, and no space') "$first $said $LASTEXITCODE $more"
Push-Location $temp; $wasOut = $Folder; $Folder = 'near'; $Chosen = , 1; $null = Start-Test 6>$null; Pop-Location; $said = "$script:Place"; $Folder = $wasOut
Check 'W-19' 'a folder without its drive lies where PowerShell stands' ($said -like "$((Get-Item -LiteralPath $temp).FullName)\near\*" -and (Test-Path -LiteralPath (Join-Path $said 'Connectivity-Report.html'))) $said
foreach ($i in 0..3) { $null = New-Item -ItemType Directory -Path (Join-Path $out "$env:COMPUTERNAME-$([DateTime]::Now.AddSeconds($i).ToString('yyyyMMdd-HHmmss'))") -Force }
$Chosen = , 1; $null = Start-Test 6>$null
Check 'W-17' 'two runs in the same second write into two folders' (Test-Path -Path (Join-Path $out "*-$PID\Connectivity-Report.html")) "$(@(Get-ChildItem $out).Name)"
