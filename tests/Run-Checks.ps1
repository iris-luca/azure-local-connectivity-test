# The checks of Test-AzLocalConnectivity.ps1. They run on any Windows PC, in Windows PowerShell 5.1 and in PowerShell 7, and need no Azure.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Checks.ps1
# A fake network on 127.x.x.x plays the good and the bad cases (fake-net.ps1). Every check is one line: OK or FAILED.
param(
    [string]$Only = '',    # shows only the checks whose number fits, such as 'A-0'
    # dns = the names, run = a whole run of part 2, fix = -Fix and -WatchMinutes, net = everything else. Four windows can run them at the same time.
    [ValidateSet('all', 'net', 'dns', 'run', 'fix')][string]$Which = 'all',
    [string]$Keep = ''     # a folder for the report of the bad network, to look at it
)
$here = Split-Path -Parent $PSCommandPath
$tool = Join-Path (Split-Path -Parent $here) 'Test-AzLocalConnectivity.ps1'
. $tool -TimeoutSeconds 3
. (Join-Path $here 'fake-net.ps1')
$count = @{ Good = 0; Bad = 0 }
$clock = [System.Diagnostics.Stopwatch]::StartNew()
function Check([string]$Id, [string]$What, $Right, $Got = '') {
    $took = if ($clock.ElapsedMilliseconds -gt 3000) { " ($([int]$clock.Elapsed.TotalSeconds) s)" }
    $clock.Restart()
    if ($Only -and $Id -notmatch $Only) { return }
    if ($Right) { $count.Good++; Write-Host "OK      $Id $What$took" -ForegroundColor Green }
    else { $count.Bad++; Write-Host "FAILED  $Id $What | got: $Got" -ForegroundColor Red }
}
function Clear-Run {
    $Findings.Clear(); $Tested.Clear(); $script:Way = ''; $script:PartNo = 5; $script:IsAdmin = $false
    $script:NameRows = @(); $script:NameItems = @(); $script:NameDead = @(); $script:NameBlind = @(); $script:Caught = $false; $Outside.Clear(); $OutShut.Clear()
}
function New-Target([string]$Name, [int]$Port, [string]$Scheme = 'https', [string]$Path = '/', [string]$Expect = '', [string]$Need = 'register', [string]$Rule = '') {
    [pscustomobject]@{ Group = 'arc'; Need = $Need; Name = $Name; Port = $Port; Tls = ($Scheme -eq 'https'); Path = $Path; Address = "${Scheme}://$Name$Path"
        Rule = $(if ($Rule) { $Rule } else { $Name }); Gateway = $false; Expect = $Expect }
}
function Get-One($Target, [string]$Way = '') { $r = @(Invoke-Probe @($Target) $Way)[0]; $v = Get-Verdict $Target $r; $v.Probe = $r; return $v }

# ---- the fake network. The names of the real servers lead to addresses 127.x.x.x here.
$plain = $ProbeCode.ToString()
$fakes = @{ '[System.Net.Dns]::GetHostAddressesAsync($goal)' = '[FakeDns]::Ask($goal)'
    'ConnectAsync($ip, $goalPort)' = 'ConnectAsync($ip, [FakeDns]::Port("$ip", $goalPort))' }
foreach ($real in $fakes.Keys) {
    if (([regex]::Matches($plain, [regex]::Escape($real))).Count -ne 1) { throw "the probe has changed: mend this check ($real)" }
    $plain = $plain.Replace($real, $fakes[$real])
}
$ProbeCode = [scriptblock]::Create($plain)
$realPrivate = ${function:Test-PrivateIp}
$realFilter = $FilterIp; $FilterIp = $FilterIp.Replace('127\.|', '')          # everything here lies on 127.x.x.x
$names = @(Get-Address 'Dell' | ForEach-Object { $_.Name }) + @(Get-Address 'HPE' | Where-Object { $_.Group -eq 'vendor' } | ForEach-Object { $_.Name }) + 'good.test', 'some.test', 'mute.test', '*.servicebus.windows.net' | Select-Object -Unique
$now = [DateTimeOffset]::UtcNow
$good = [FakeCert]::Make('CN=Public Test Root, O=DigiCert Inc', 'CN=azure.test', $names, $now.AddDays(-5), $now.AddDays(60))
$fake = [FakeCert]::Make('CN=Contoso Firewall CA, O=Contoso Ltd', 'CN=inspected', $names, $now.AddDays(-5), $now.AddDays(60))
$old = [FakeCert]::Make('CN=Public Test Root, O=DigiCert Inc', 'CN=old', $names, $now.AddDays(-90), $now.AddDays(-3))
$other = [FakeCert]::Make('CN=Public Test Root, O=DigiCert Inc', 'CN=portal.hotel.example', @('portal.hotel.example'), $now.AddDays(-5), $now.AddDays(60))
$PublicRoots += $good.Thumbprint, $old.Thumbprint, $other.Thumbprint
$file = 'a small file from the registry, for the check'
$sha = [System.Security.Cryptography.SHA256]::Create()
$TestFile = [BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($file))).Replace('-', '').ToLowerInvariant()
$page = { param([string]$Status, [string]$Head, [string]$Body) "HTTP/1.1 $Status`r`n$(if ($Head) { "$Head`r`n" })Date: $([DateTime]::UtcNow.ToString('r'))`r`nContent-Length: $($Body.Length)`r`nConnection: close`r`n`r`n$Body" }
$pages = [FakeServer]::Pages
$pages['connecttest'] = & $page '200 OK' '' 'Microsoft Connect Test'
$pages['\.crl$'] = & $page '200 OK' '' "0$([char]0x82)$([char]3)abc"
$pages['\.cab$'] = & $page '200 OK' '' 'MSCF....'
$pages['^block302'] = & $page '302 Found' 'Location: http://filter.contoso.com/blocked' ''
$pages['^block403'] = & $page '403 Forbidden' '' ''
$pages['^block503'] = & $page '503 Service Unavailable' '' '<html>Seite gesperrt</html>'
$pages['^(?!block|odd).*/MFEwTzBN'] = & $page '200 OK' '' "0$([char]0x82)$([char]3)abc"
$pages['^mcr.*/blobs/'] = & $page '307 Temporary Redirect' 'Location: https://eastus.data.mcr.microsoft.com/files/one' ''
$pages['data\.mcr.*/files/'] = & $page '200 OK' '' $file
$pages['/v2/$'] = & $page '401 Unauthorized' 'Docker-Distribution-Api-Version: registry/2.0' ''
$pages['allowlist'] = & $page '200 OK' '' '["azgn-eastus-one.servicebus.windows.net","g0-prod-one.servicebus.windows.net"]'
$pages['^busy'] = & $page '503 Service Unavailable' '' 'try later'
$pages['^filter'] = & $page '403 Forbidden' '' '<html>FortiGuard Intrusion Prevention - Access Blocked</html>'
$pages['^odd'] = & $page '200 OK' '' '<html>Welcome to the hotel</html>'
$servers = New-Object System.Collections.ArrayList
$start = { param([string]$Ip, [int]$Port, [string]$Mode, $Cert)
    $s = New-Object FakeServer $Ip, 0, $Mode, $Cert; $null = $servers.Add($s)
    if ($Port) { [FakeDns]::Ports["${Ip}:$Port"] = $s.Port }
    $s }
$map = [FakeDns]::Map
# The checks play commands of Windows, some of which change a computer. A stand-in holds only when its module is loaded before: a module
# that is loaded later puts the real command in its place. So the modules come first, and every check that could change something asks here.
Import-Module DnsClient, NetAdapter, NetTCPIP, CimCmdlets
function Assert-StandIn([string[]]$Names) {
    foreach ($n in $Names) { if ((Get-Command $n).ModuleName) { throw "STOP: $n is the real command of Windows, not the stand-in of this check" } }
}
# A port where nobody listens, and a folder for the files of the checks
$free = & $start '127.0.0.5' 0 'close' $null; $shutPort = $free.Port; $free.Dispose()
$temp = Join-Path ([System.IO.Path]::GetTempPath()) "azlc-$PID"

try {
    # Sets that need nothing of each other. DNS comes last, because it plays many commands of Windows.
    if ($Which -in 'all', 'net') { . (Join-Path $here 'net-checks.ps1') }
    if ($Which -ne 'net') { . (Join-Path $here 'dns-world.ps1') }
    if ($Which -in 'all', 'dns') { . (Join-Path $here 'dns-checks.ps1') }
    if ($Which -in 'all', 'run', 'fix') { . (Join-Path $here 'dns-node.ps1') }
    if ($Which -in 'all', 'run') { . (Join-Path $here 'dns-run-checks.ps1') }
    if ($Which -in 'all', 'fix') { . (Join-Path $here 'dns-fix-checks.ps1') }
}
finally {
    foreach ($s in $servers) { $s.Dispose() }
    if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
Write-Host "`n$($count.Good) of $($count.Good + $count.Bad) checks passed, PowerShell $($PSVersionTable.PSVersion)"
if ($count.Bad) { exit 1 }
