# The checks of Test-AzLocalConnectivity.ps1. They run on any Windows PC, in Windows PowerShell 5.1 and in PowerShell 7, and need no Azure.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Checks.ps1
# A fake network on 127.x.x.x plays the good and the bad cases (fake-net.ps1). Every check is one line: OK or FAILED.
param(
    [string]$Only = '',    # only the checks whose number fits, such as 'A-0'
    [string]$Keep = ''     # a folder for the report of the bad network, to look at it
)
$here = Split-Path -Parent $PSCommandPath
$tool = Join-Path (Split-Path -Parent $here) 'Test-AzLocalConnectivity.ps1'
. $tool -TimeoutSeconds 3
. (Join-Path $here 'fake-net.ps1')
$count = @{ Good = 0; Bad = 0 }
function Check([string]$Id, [string]$What, $Right, $Got = '') {
    if ($Only -and $Id -notmatch $Only) { return }
    if ($Right) { $count.Good++; Write-Host "OK      $Id $What" -ForegroundColor Green }
    else { $count.Bad++; Write-Host "FAILED  $Id $What | got: $Got" -ForegroundColor Red }
}
function Clear-Run { $Findings.Clear(); $Tested.Clear(); $script:Way = ''; $script:PartNo = 5; $script:IsAdmin = $false }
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
$names = @(Get-Address 'Dell' | ForEach-Object { $_.Name }) + @(Get-Address 'HPE' | Where-Object { $_.Group -eq 'vendor' } | ForEach-Object { $_.Name }) + 'good.test', '*.servicebus.windows.net' | Select-Object -Unique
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

try {
    # ==== the table of the addresses
    $all = @(Get-Address 'Dell')
    $double = @($all | Group-Object Address | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    Check 'T-01' 'no address is in the table twice' (-not $double.Count) ($double -join ' ')
    Check 'T-02' 'every address has a known group and a known need' (-not @($all | Where-Object { -not $Groups[$_.Group] -or -not $NeedText[$_.Need] }).Count)
    Check 'T-03' 'every wider rule covers its own name' (-not @($all | Where-Object { $_.Rule -ne $_.Name -and $_.Name -notlike $_.Rule }).Count) (@($all | Where-Object { $_.Rule -ne $_.Name -and $_.Name -notlike $_.Rule } | ForEach-Object { $_.Name }) -join ' ')
    Check 'T-04' 'a Dell server gets the address of Dell, an unknown maker gets none' (@($all | Where-Object { $_.Group -eq 'vendor' }).Count -eq 1 -and -not @(Get-Address '' | Where-Object { $_.Group -eq 'vendor' }).Count)
    $KeyVault = 'myvault'; $WitnessStorage = 'mywitness'
    $vault = { @(Get-AllRule | Where-Object { $_.To -like '*vault.azure.net' } | ForEach-Object { $_.To }) -join ' ' }
    $wasVault = $KeyVault; $KeyVault = ''; $said = & $vault; $KeyVault = 'myvault'; $said += " $(& $vault)"; $KeyVault = $wasVault
    Check 'T-07' 'the list of all rules holds the key vault, with and without its name' ($said -eq '*.vault.azure.net myvault.vault.azure.net') $said
    Check 'T-05' 'the key vault and the storage account of the customer are added' ((@(Get-Address '' | Where-Object { $_.Group -eq 'own' } | ForEach-Object { $_.Name }) -join ' ') -eq 'myvault.vault.azure.net mywitness.blob.core.windows.net')
    $KeyVault = ''; $WitnessStorage = ''
    $usedCauses = @([regex]::Matches((Get-Content -LiteralPath $tool -Raw), "'FAIL' '([a-z-]+)'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    Check 'T-06' 'every cause that a test can give is explained' (-not @($usedCauses | Where-Object { -not $Causes.Contains($_) }).Count) (@($usedCauses | Where-Object { -not $Causes.Contains($_) }) -join ' ')

    # ==== one address, every way in which it can fail
    ${function:Test-PrivateIp} = { param([string]$Ip) $Ip -like '10.*' -or $Ip -eq '127.0.0.66' }
    $a = & $start '127.0.0.2' 0 'tls' $good
    $map['good.test'] = '127.0.0.2'
    $v = Get-One (New-Target 'good.test' $a.Port)
    Check 'A-01' 'a server that answers is good, also with 404' ($v.State -eq 'OK' -and $v.Probe.Status -eq 404 -and $v.Probe.Tls -eq 'Tls12') "$($v.State) $($v.Text) $($v.Probe.Error)"
    $map['gone.test'] = 'none'; $v = Get-One (New-Target 'gone.test' 443)
    Check 'A-02' 'a name that DNS does not know' ($v.Cause -eq 'dns-name') "$($v.Cause) $($v.Text)"
    $map['dead.test'] = 'dead'; $v = Get-One (New-Target 'dead.test' 443)
    Check 'A-03' 'a DNS server that gives no answer' ($v.Cause -eq 'dns-dead') "$($v.Cause) $($v.Text)"
    $map['drop.test'] = '203.0.113.9'; $v = Get-One (New-Target 'drop.test' 443)
    Check 'A-04' 'a firewall that drops: nobody answers' ($v.Cause -eq 'wall-drop' -and $v.Text -match '203\.0\.113\.9') "$($v.Cause) $($v.Text)"
    $free = & $start '127.0.0.5' 0 'close' $null; $shutPort = $free.Port; $free.Dispose()
    $map['refuse.test'] = '127.0.0.5'; $v = Get-One (New-Target 'refuse.test' $shutPort)
    Check 'A-05' 'a firewall that refuses' ($v.Cause -eq 'wall-refuse') "$($v.Cause) $($v.Text)"
    $map['private.test'] = '10.255.255.1'; $v = Get-One (New-Target 'private.test' 443)
    Check 'A-06' 'a public name with a private address that does not answer' ($v.Cause -eq 'dns-private') "$($v.Cause) $($v.Text)"
    foreach ($mode in 'reset', 'close', 'silent') {
        $s = & $start '127.0.0.6' 0 $mode $null; $map["$mode.test"] = '127.0.0.6'
        $v = Get-One (New-Target "$mode.test" $s.Port)
        Check 'A-07' "a firewall that filters by name, way '$mode'" ($v.Cause -eq 'wall-name') "$($v.Cause) $($v.Text) $($v.Probe.Error)"
    }
    $s = & $start '127.0.0.7' 0 'tls' $fake; $map['inspect.test'] = '127.0.0.7'
    $v = Get-One (New-Target 'inspect.test' $s.Port)
    Check 'A-08' 'TLS inspection is found, and the maker of the certificate is named' ($v.Cause -eq 'inspect' -and $v.Text -match 'CN=Contoso Firewall CA, O=Contoso Ltd') "$($v.Cause) $($v.Text)"
    $s = & $start '127.0.0.8' 0 'tls' $old; $map['old.test'] = '127.0.0.8'; $map['login.windows.net'] = '127.0.0.8'
    $v = Get-One (New-Target 'login.windows.net' $s.Port)
    Check 'A-09' 'a certificate that is not valid now' ($v.Cause -eq 'cert' -and $v.Text -match 'valid from') "$($v.Cause) $($v.Text)"
    $s = & $start '127.0.0.9' 0 'tls' $other; $map['hotel.test'] = '127.0.0.9'
    $v = Get-One (New-Target 'hotel.test' $s.Port)
    Check 'A-10' 'a certificate of somebody else' ($v.Cause -eq 'cert' -and $v.Text -match 'portal\.hotel\.example') "$($v.Cause) $($v.Text)"
    $s = & $start '127.0.0.10' 0 'mute' $good; $map['good.test'] = '127.0.0.10'
    $v = Get-One (New-Target 'good.test' $s.Port)
    Check 'A-11' 'the encryption works, and then no answer comes' ($v.Cause -eq 'no-answer') "$($v.Cause) $($v.Text)"
    $map['relay-one.servicebus.windows.net'] = '127.0.0.10'
    $v = Get-One (New-Target 'relay-one.servicebus.windows.net' $s.Port)
    Check 'A-19' 'a relay that gives no answer to a web request is good, when its certificate is the genuine one' ($v.State -eq 'OK') "$($v.Cause) $($v.Text)"
    $s = & $start '127.0.0.11' 0 'mute' $fake; $map['relay-one.servicebus.windows.net'] = '127.0.0.11'
    $v = Get-One (New-Target 'relay-one.servicebus.windows.net' $s.Port)
    Check 'A-20' 'TLS inspection in front of a relay is still found' ($v.Cause -eq 'inspect') "$($v.Cause) $($v.Text)"
    $map['good.test'] = '127.0.0.2'
    $web = & $start '127.0.0.3' 0 'web' $null
    foreach ($n in 'busy.test', 'filter.test', 'odd.test', 'web.test') { $map[$n] = '127.0.0.3' }
    $v = Get-One (New-Target 'busy.test' $web.Port 'http'); $w = Get-One (New-Target 'busy.test' $web.Port 'http' '/' '' 'deploy')
    Check 'A-12' 'a server that says 503 stops the registration, and is a note for the deployment' ("$($v.State) $($v.Cause) $($w.State) $($w.Cause)" -eq 'FAIL server NOTE server') "$($v.State) $($v.Cause) $($w.State) $($w.Cause)"
    $v = Get-One (New-Target 'filter.test' $web.Port 'http'); Check 'A-13' 'the page of a web filter' ($v.Cause -eq 'blocked-page' -and $v.Text -match 'FortiGuard') "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'odd.test' $web.Port 'http' '/x' 'der'); Check 'A-14' 'a certificate list that is a web page' ($v.Cause -eq 'blocked-page') "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'web.test' $web.Port 'http' '/a.crl' 'der'); Check 'A-15' 'a genuine certificate list' ($v.State -eq 'OK') "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'good.test' $a.Port 'https' '/v2/' 'registry'); Check 'A-16' 'a genuine container registry (401) is good' ($v.State -eq 'OK' -and $v.Probe.Status -eq 401) "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'good.test' $a.Port 'https' '/other' 'registry'); Check 'A-17' 'an answer that is not from a container registry' ($v.Cause -eq 'blocked-page') "$($v.Cause) $($v.Text)"
    $map['good.test'] = '127.0.0.2 203.0.113.9'
    $v = Get-One (New-Target 'good.test' $a.Port); Check 'A-18' 'only some of the addresses of a name are allowed' ($v.State -eq 'NOTE' -and $v.Cause -eq 'wall-part' -and $v.Text -match '203\.0\.113\.9') "$($v.State) $($v.Cause) $($v.Text)"
    $map['good.test'] = '127.0.0.2'
    # The certificate is the genuine one, but the node does not know its root: then every program on the node refuses it.
    $lost = [FakeCert]::Make('CN=Public Test Root, O=DigiCert Inc', 'CN=lost', $names, $now.AddDays(-5), $now.AddDays(60))
    $s = & $start '127.0.0.12' 0 'tls' $lost; $map['good.test'] = '127.0.0.12'
    $v = Get-One (New-Target 'good.test' $s.Port); Check 'A-21' 'a root certificate that is missing on the node is a fault' ($v.State -eq 'FAIL' -and $v.Cause -eq 'root') "$($v.State) $($v.Cause) $($v.Text)"
    $kind = Get-CertificateKind @{ Chain = @(@{ Thumb = $PublicRoots[0]; Issuer = 'CN=DigiCert Global Root G2' }); ChainStatus = 'UntrustedRoot' }
    Check 'A-22' 'a public root certificate that Windows does not trust counts as missing' ($kind -eq 'missing') $kind
    $map['good.test'] = '127.0.0.2'
    # A filter on port 80. Only the genuine answer of a certificate service is good.
    $ocsp = @(Get-Address '' | Where-Object { $_.Name -eq 'ocsp.digicert.com' })[0]
    foreach ($n in 'block302.test', 'block403.test', 'block503.test', 'ocsp.test') { $map[$n] = '127.0.0.3' }
    $said = @(foreach ($n in 'block302.test', 'block403.test', 'block503.test', 'odd.test', 'ocsp.test') {
            $v = Get-One (New-Target $n $web.Port 'http' $ocsp.Path $ocsp.Expect); "$($v.State)$(if ($v.Cause) { " $($v.Cause)" })" }) -join ', '
    Check 'A-23' 'port 80: a redirect, a 403, a 503 and a page of a filter are faults, the genuine answer is good' ($said -eq "$('FAIL blocked-page, ' * 4)OK") $said
    $none = @(Get-Address '' | Where-Object { -not $_.Tls -and -not $_.Expect } | ForEach-Object { $_.Name })
    Check 'A-24' 'every address on port 80 says what a genuine answer looks like' (-not $none.Count) ($none -join ' ')
    $s = & $start '127.0.0.13' 0 'tls' $fake; $map['filter.test'] = '127.0.0.13'
    $v = Get-One (New-Target 'filter.test' $s.Port); $map['filter.test'] = '127.0.0.3'
    Check 'A-25' 'the page of a filter behind its own certificate' ($v.Cause -eq 'blocked-page' -and $v.Text -match 'FortiGuard.*Contoso Firewall CA') "$($v.Cause) $($v.Text)"
    $s = & $start '127.0.0.15' 0 'tls' $fake; $s.Answer = "HTTP/1.1 200 OK`r`nContent-Length: 40`r`n`r`nYour current request has been blocked..."; $map['page.test'] = '127.0.0.15'
    $v = Get-One (New-Target 'page.test' $s.Port)
    Check 'A-28' 'a genuine page with such words behind an opened encryption is no page of a filter' ($v.Cause -eq 'inspect') "$($v.Cause) $($v.Text)"
    $s = & $start '127.0.0.14' 0 'stay' $null; $s.Answer = "HTTP/1.1 200 OK`r`n`r`nhello"; $map['stay.test'] = '127.0.0.14'
    $v = Get-One (New-Target 'stay.test' $s.Port 'http'); Check 'A-26' 'a server that keeps the connection open after its answer is good' ($v.State -eq 'OK') "$($v.Cause) $($v.Text)"
    $ArcGateway = 'https://one.gw.arc.azure.com'; $none = "$(Invoke-Part6 6>&1)"; $ArcGateway = ''
    # One address without a way is no fault of the node when the others answer.
    $realProbe = ${function:Invoke-Probe}; $empty = @{ Ips = @('203.0.113.7'); Shut = @(); Ms = @{}; Proxy = ''; Chain = @(); Headers = @{}; Body = ''; Port = 443; Trust = ''; ChainStatus = '' }
    ${function:Invoke-Probe} = { param($List) (@{ Step = 'done'; Status = 200; Code = '' } + $empty), (@{ Step = 'port'; Status = 0; Code = 'HostUnreachable' } + $empty) }
    Clear-Run; Test-AddressList @((New-Target 'one.test' 443), (New-Target 'two.test' 443)) *> $null; ${function:Invoke-Probe} = $realProbe
    Check 'A-29' 'nothing is tested when every address goes through the Arc gateway' ($none -match 'go through your Azure Arc gateway' -and $none -notmatch 'Testing') $none
    Check 'A-27' 'one address without a way, while others answer, is a rule for the firewall' ($Tested[1].Cause -eq 'wall-refuse' -and $Tested[1].Cause -in $WallCauses) $Tested[1].Cause

    # ==== through a proxy
    $px = & $start '127.0.0.4' 0 'proxy' $good; $px.Refuse = 'azurecr'; $px.SignIn = 'secret'; $map['proxy.test'] = '127.0.0.4'
    $way = "http://proxy.test:$($px.Port)"
    $v = Get-One (New-Target 'good.test' 443) $way; Check 'P-01' 'an address through the proxy is good' ($v.State -eq 'OK' -and $px.Seen[0] -eq 'CONNECT good.test:443 HTTP/1.1') "$($v.Cause) $($v.Text) $($px.Seen -join ' / ')"
    $v = Get-One (New-Target 'a.azurecr.io' 443) $way; Check 'P-02' 'the proxy refuses an address' ($v.Cause -eq 'proxy-refuse' -and $v.Text -match '403') "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'secret.test' 443) $way; Check 'P-03' 'the proxy asks for a sign-in' ($v.Cause -eq 'proxy-signin') "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'good.test' 443) "http://proxy.test:$shutPort"; Check 'P-04' 'the proxy does not answer' ($v.Cause -eq 'proxy-down') "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'good.test' 443) 'http://gone.test:8080'; Check 'P-05' 'the name of the proxy is not known' ($v.Cause -eq 'proxy-down') "$($v.Cause) $($v.Text)"
    $v = Get-One (New-Target 'web.test' 80 'http' '/a.crl' 'der') $way; Check 'P-06' 'port 80 through the proxy' ($v.State -eq 'OK') "$($v.Cause) $($v.Text)"
    Check 'P-07' 'one proxy in three spellings is the same' ((@('http=proxy:8080;https=proxy:8080', 'http://Proxy:8080/', 'proxy:8080' | ForEach-Object { Get-BareProxy $_ } | Select-Object -Unique) -join '|') -eq 'proxy:8080')
    Clear-Run
    $place = { param($Name, $Server, $Bypass) [pscustomobject]@{ Place = $Name; Server = $Server; Bypass = $Bypass } }
    $three = @((& $place 'WinINet' 'http://p:8080' 'localhost,,x'), (& $place 'WinHTTP' '' ''), (& $place 'Environment HTTPS_PROXY' 'http://p:8080' '*.contoso.com,<local>'))
    Test-ProxySame $three @($three | Where-Object { $_.Server }) *> $null
    $said = @($Findings | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | '
    Check 'P-08' 'a proxy that is missing in one place, an empty entry, a star and <local> are named' ($said -match 'Not set in: WinHTTP' -and $said -match ',,' -and $said -match 'star' -and $said -match '<local>') $said

    # What the registration itself sets: for the whole machine, and with an Arc gateway https to the agent and http to the proxy.
    function Get-ItemProperty {
        param($Path, $ErrorAction)
        if ($Path -like '*Policies*') { return [pscustomobject]@{ ProxySettingsPerUser = $perUser } }
        if ($Path -like 'HKLM:*') { return [pscustomobject]@{ ProxyEnable = 1; ProxyServer = 'http://p:8080' } }
        return [pscustomobject]@{ ProxyEnable = 1; ProxyServer = 'http://mine:1' }
    }
    $perUser = 0; $said = (Get-InternetSettings).ProxyServer; $perUser = 1; $said += ' ' + (Get-InternetSettings).ProxyServer; Remove-Item function:Get-ItemProperty
    Check 'P-09' 'a proxy for the whole machine is read there, a proxy of the user is read there' ($said -eq 'http://p:8080 http://mine:1') $said
    $both = 'http=http://p:8080;https=http://localhost:40343'
    $sets = @(@($both, $both, 'http://localhost:40343', 'http://p:8080'), @('http=;https=http://localhost:40343', 'http=;https=http://localhost:40343', '', ''), @($both, 'http://p:8080', 'http://localhost:40343', 'http://p:8080'))
    $said = @(foreach ($set in $sets) {
            Clear-Run
            $four = @((& $place 'WinINet' $set[0] ''), (& $place 'WinHTTP' $set[1] ''), (& $place 'Environment HTTPS_PROXY' $set[2] ''), (& $place 'Environment HTTP_PROXY' $set[3] ''))
            Test-ProxySame $four @($four | Where-Object { $_.Server }) *> $null; $Findings[0].State }) -join ' '
    Check 'P-10' 'with an Arc gateway, https and http have their own proxy: right with one, right without one, and a wrong place is found' ($said -eq 'OK OK FAIL') $said
    $said = @('http://user:pw1@p:8080', 'http=u:pw2@p:80;https=u:pw3@p:80', 'http://u:pw4/x@p:8080', 'http://u:pw5@y@p:8080', 'http://p:8080' | ForEach-Object { Hide-Secret $_ }) -join ' '
    Check 'P-11' 'a name and a password in a proxy setting are never shown' ($said -notmatch 'pw\d|u:|user|@' -and $said -match 'http://p:8080$') $said
    $realPlace = ${function:Get-ProxyPlace}; $realServer = ${function:Test-ProxyServer}; ${function:Test-ProxyServer} = { }
    ${function:Get-ProxyPlace} = { foreach ($n in 'WinINet', 'WinHTTP', 'Environment HTTPS_PROXY', 'Environment HTTP_PROXY') { [pscustomobject]@{ Place = $n; Server = 'http://proxy.corp.local:8080'; Bypass = 'localhost;*.azurecr.io'; Secret = $true } } }
    Clear-Run; $Proxy = 'http://other.contoso.com:8080'; $script:Way = $Proxy; Show-Proxy *> $null; $Proxy = ''
    $said = @($Findings | ForEach-Object { "$($_.State) $($_.Text)" }) -join ' | '
    Check 'P-12' 'a proxy with a password is a fault, and a different -Proxy is a note' ($said -match 'FAIL WinINet: the proxy is set with a name or a password' -and $said -match 'NOTE You gave the proxy http://other.* set to http://proxy\.corp\.local:8080') $said
    Check 'P-13' 'names of Azure that the bypass list takes past the proxy are named' ($said -match 'takes \d+ names of Azure past the proxy.*azurecr\.io') $said
    Clear-Run; Show-Proxy *> $null; $said = @($Findings | ForEach-Object { $_.Text }) -join ' | '
    Check 'P-14' 'a proxy whose name ends with .local is a note' ($said -match 'ends with \.local') $said
    # With a proxy on the node, its DNS servers need not know the names of Azure. That holds for part 2 as well, which runs before part 4.
    # Like the real one, it stops only a caller that asked for it (-ErrorAction Stop).
    function Resolve-DnsName {
        [CmdletBinding()] param($Name, $Type, $Server, [switch]$DnsOnly, [switch]$NoHostsFile, [switch]$QuickTimeout)
        $gone = New-Object System.ComponentModel.Win32Exception 9003
        $PSCmdlet.WriteError((New-Object System.Management.Automation.ErrorRecord $gone, 'DNS_ERROR_RCODE_NAME_ERROR', 'ObjectNotFound', $Name))
    }
    $Chosen = , '2'; $Folder = Join-Path ([System.IO.Path]::GetTempPath()) "azlc-$PID\dns"
    Clear-Run; $null = Start-Test 6>$null; $said = @($Findings | ForEach-Object { "$($_.State) $($_.Cause)" }) -join ' | '
    Check 'P-15' 'a DNS server that does not know Azure is only a note when the node has a proxy' ($Findings.Count -and $said -notmatch 'FAIL|dns-name') $said
    ${function:Get-ProxyPlace} = $realPlace; ${function:Test-ProxyServer} = $realServer
    Clear-Run; $null = Test-ArcNames 6>&1; Check 'P-16' 'names of Azure Arc without an address are not called public' (-not @($Findings | Where-Object { $_.State -eq 'OK' }).Count) $Findings.Count
    Remove-Item function:Resolve-DnsName
    $realAgent = $ArcAgent; $ArcAgent = Join-Path ([System.IO.Path]::GetTempPath()) "azlc-$PID.cmd"; Set-Content -LiteralPath $ArcAgent -Value '@echo a word on the error channel 1>&2'
    $said = try { "$(@(Get-ProxyPlace).Count) places" } catch { "died: $_" }; Remove-Item -LiteralPath $ArcAgent; $ArcAgent = $realAgent
    Check 'P-17' 'an Arc agent that writes to the error channel stops nothing' ($said -eq '5 places') $said

    # ==== the DNS servers of the node
    function Get-NetAdapter { [pscustomobject]@{ Status = 'Up'; ifIndex = 7 }; [pscustomobject]@{ Status = 'Disconnected'; ifIndex = 8 } }
    function Get-DnsClientServerAddress { [pscustomobject]@{ InterfaceIndex = 7; ServerAddresses = @('10.0.0.1') }; [pscustomobject]@{ InterfaceIndex = 8; ServerAddresses = @('198.51.100.1') } }
    $realDns = ${function:Test-DnsServer}; $realArc = ${function:Test-ArcNames}; $asked = New-Object System.Collections.ArrayList
    ${function:Test-DnsServer} = { param($Server) $null = $asked.Add($Server) }; ${function:Test-ArcNames} = { }
    Clear-Run; Invoke-Part2 *> $null; Remove-Item function:Get-NetAdapter, function:Get-DnsClientServerAddress; ${function:Test-DnsServer} = $realDns; ${function:Test-ArcNames} = $realArc
    Check 'D-01' 'the DNS server of a port without a link is not asked' (($asked -join ' ') -eq '10.0.0.1') ($asked -join ' ')

    # ==== clock, registration, log
    Clear-Run; Write-Clock 0.4 'x' *> $null; Write-Clock -75 'x' *> $null; Write-Clock 400 'x' *> $null
    Check 'C-01' 'a clock that is right, a little off, and wrong' ((@($Findings | ForEach-Object { $_.State }) -join ' ') -eq 'OK NOTE FAIL') (@($Findings | ForEach-Object { $_.State }) -join ' ')
    $temp = Join-Path ([System.IO.Path]::GetTempPath()) "azlc-$PID"
    $null = New-Item -ItemType Directory -Path (Join-Path $temp 'ConnectivityValidation') -Force
    $ArcFolder = $temp; $result = Join-Path $temp 'ConnectivityValidation\AzStackHciEnvironmentReport.json'
    $one = { param($Name, $Url, $State, $Hard, $Why) @{ Name = $Name; Status = $(if ($State) { 0 } else { 1 }); Severity = $Hard; AdditionalData = @{ Status = $(if ($State) { 'SUCCESS' } else { 'FAILURE' }); Resource = $Url; ExceptionMessage = $Why } } }
    $json = @{ Connectivity = @((& $one 'A' 'https://good' $true 2 ''), (& $one 'B' 'https://ecpacr.azurecr.io' $false 2 'The operation has timed out.'), (& $one 'C' 'https://aka.ms' $false 1 'No such host')) }
    Set-Content -LiteralPath $result -Value (ConvertTo-Json $json -Depth 6) -Encoding UTF8
    Clear-Run; Show-RegistrationResult *> $null
    Check 'R-01' 'the result of the registration is read: one fault that stops, one that warns' ((@($Findings | ForEach-Object { $_.State }) -join ' ') -eq 'FAIL NOTE' -and $Findings[0].Text -match 'ecpacr.*timed out') (@($Findings | ForEach-Object { "$($_.State) $($_.Text)" }) -join ' | ')
    $json.Connectivity = @((& $one 'A' 'https://good' $true 2 ''), (& $one 'P' 'https://pipelineagent.azurecr.io' $false 1 'No such host'))
    Set-Content -LiteralPath $result -Value (ConvertTo-Json $json -Depth 6) -Encoding UTF8
    Clear-Run; $said = (Show-RegistrationResult 6>&1 | ForEach-Object { "$_" }) -join ' '
    Check 'R-04' 'a name of the registration that does not exist at all is explained and is no finding' (-not $Findings.Count -and $said -match 'pipelineagent.*does not') $said
    Set-Content -LiteralPath $result -Value '{ broken'
    Clear-Run; Show-RegistrationResult *> $null
    Check 'R-02' 'a broken result file is a note and stops nothing' ($Findings.Count -eq 1 -and $Findings[0].State -eq 'NOTE') $Findings.Count
    $log = Join-Path $temp 'AzureConnectedMachineAgent\Log'; $null = New-Item -ItemType Directory -Path $log -Force
    $stamp = [DateTime]::Now.ToString('yyyy-MM-ddTHH:mm:sszzz')
    Set-Content -LiteralPath (Join-Path $log 'azcmagent.log') -Value @("time=`"2020-01-01T00:00:00-08:00`" level=error msg=`"an old one`"", "time=`"$stamp`" level=error msg=`"AZCM0026: Network Error, cannot reach`"", "time=`"$stamp`" level=error msg=`"AZCM0026: Network Error, cannot reach`"", "time=`"$stamp`" level=error msg=`"telemetry upload failed`"", "time=`"$stamp`" level=info msg=`"fine`"")
    $place = $env:ProgramData; $env:ProgramData = $temp; Clear-Run; Show-AgentLog *> $null; $env:ProgramData = $place
    Check 'R-03' 'the log of the agent: only new errors, each once with its count, and the number in words' ($Findings.Count -eq 1 -and $Findings[0].Text -match '2 times.*AZCM0026: addresses cannot be reached') (@($Findings | ForEach-Object { $_.Text }) -join ' | ')
    $script:Connected = $true; $said = @(Get-Problem | Where-Object { $_.Key -eq 'arc' })[0].Do; $script:Connected = $false
    Check 'R-05' 'on a node that is connected, nobody is told to start the registration again' ($said -and $said -notmatch 'start the registration again') $said

    # ==== other nodes. Nothing listens on the ports for the cluster before the deployment, so a silence there is no fault.
    $realPorts = ${function:Test-PortSet}; $realPing = ${function:Send-Ping}
    $play = { param([string[]]$Open, [bool]$Ping) Clear-Run; ${function:Send-Ping} = { param($Target, $Size) $Ping }.GetNewClosure()
        ${function:Test-PortSet} = { param($Target, $Ports, $Wait) $o = [ordered]@{}; foreach ($p in $Ports) { $o["$p"] = $(if ("$p" -in $Open) { 'open' } else { 'silent' }) }; $o }.GetNewClosure()
        Test-OtherNode '10.0.0.12' *> $null; "$(@($Findings | ForEach-Object { $_.State }) -join ' ') $(@($Findings | ForEach-Object { $_.Text }) -join ' ')" }
    $said = & $play @('135', '445', '5985') $true; Check 'N-01' 'a node before its deployment is good' ($said -match '^OK ') $said
    $said = & $play @('5985') $true; Check 'N-02' 'a node that keeps two ports shut is a note with their names' ($said -match '^NOTE .*135 \(RPC\), 445 \(SMB\)') $said
    $said = & $play @() $false; Check 'N-03' 'a node that is not there is a fault' ($said -match '^FAIL .*does not answer at all') $said
    ${function:Test-PortSet} = $realPorts; ${function:Send-Ping} = $realPing

    # ==== the whole script against a whole network: first all good, then a typical bad firewall
    if (-not $Only -or 'W-01' -match $Only) { . (Join-Path $here 'whole-run.ps1') }
}
finally {
    foreach ($s in $servers) { $s.Dispose() }
    if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
Write-Host "`n$($count.Good) of $($count.Good + $count.Bad) checks passed, PowerShell $($PSVersionTable.PSVersion)"
if ($count.Bad) { exit 1 }
