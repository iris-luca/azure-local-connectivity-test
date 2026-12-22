#region PART 4: PROXY AND TLS =========================================================================================
# Purpose: Windows keeps a proxy in three places, and the Arc agent has a fourth. The registration needs the same value
# everywhere. Then TLS 1.2: a hardening of Windows sometimes switches it off.
function Invoke-Part4 {
    Show-Proxy
    Test-TlsSettings
}

# Windows keeps this proxy for each user or, with the policy ProxySettingsPerUser = 0, for the whole machine. The registration sets it that way.
function Get-InternetSettings {
    $rule = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CurrentVersion\Internet Settings' @Quiet
    $hive = if ($null -ne $rule.ProxySettingsPerUser -and $rule.ProxySettingsPerUser -eq 0) { 'HKLM' } else { 'HKCU' }
    Get-ItemProperty "${hive}:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings" @Quiet
}

# A name and a password in front of the @ never go to the screen or into the report.
function Hide-Secret([string]$Text) {
    $t = $Text.Trim() -replace '(?<=^|//|=)[^/]*@', ''
    return $t.Substring($t.LastIndexOf('@') + 1)          # what is left of an unusual one goes too; without an @, the text stays
}

# The settings of all places as a list: place, proxy, bypass list. Secret = there was a name or a password in it.
function Get-ProxyPlace {
    $row = {
        param($Place, $Server, $Bypass)
        [pscustomobject]@{ Place = $Place; Server = (Hide-Secret "$Server"); Bypass = "$Bypass".Trim(); Secret = "$Server".Contains('@') }
    }
    $net = Get-InternetSettings
    $on = if ($net.ProxyEnable) { $net.ProxyServer } else { '' }
    & $row 'Windows (WinINet)' $on $(if ($on) { $net.ProxyOverride })
    $http = Get-WinHttpProxy
    & $row 'Windows, services (WinHTTP)' $http.Server $http.Bypass
    foreach ($name in 'HTTPS_PROXY', 'HTTP_PROXY') {
        & $row "Environment $name" ([Environment]::GetEnvironmentVariable($name, 'Machine')) ([Environment]::GetEnvironmentVariable('NO_PROXY', 'Machine'))
    }
    if (Test-Path $ArcAgent) {
        $ErrorActionPreference = 'Continue'    # the agent may write to the error channel
        $said = "$(& $ArcAgent config get proxy.url 2>&1)".Trim()
        & $row 'Azure Arc agent' $(if ($said -match '^\S+$' -and $said -match '[:.]') { $said }) ''
    }
}

# WinHTTP keeps its proxy as bytes: a head of 12, then length and text of the proxy, then length and text of the bypass list.
function Get-WinHttpProxy {
    $out = @{ Server = ''; Bypass = '' }
    try {
        $b = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' @Quiet).WinHttpSettings
        if (-not $b -or $b.Length -lt 20 -or -not ($b[8] -band 2)) { return $out }
        $n = [BitConverter]::ToInt32($b, 12)
        $out.Server = [System.Text.Encoding]::ASCII.GetString($b, 16, $n)
        $m = [BitConverter]::ToInt32($b, 16 + $n)
        $out.Bypass = [System.Text.Encoding]::ASCII.GetString($b, 20 + $n, $m)
    }
    catch { $null = $_ }
    return $out
}

# The bare server and port of a proxy setting, for https or for http: "http=proxy:8080;https=proxy:8080" and "http://proxy:8080/" are the same.
function Get-BareProxy([string]$Text, [string]$Kind = 'https') {
    $t = $Text.Trim()
    if ($t.Contains('=')) { $t = if ($t -match "(?i)(?:^|;)\s*$Kind=([^;]*)") { $Matches[1] } else { '' } }
    return ($t -replace '(?i)^https?://', '').TrimEnd('/').ToLowerInvariant()
}
# The way that the settings of this node give to the tests: the proxy for https, or the one for http when there is no other.
function Get-NodeWay($Set) {
    foreach ($kind in 'https', 'http') {
        foreach ($p in $Set) { $bare = Get-BareProxy $p.Server $kind; if ($bare) { return "http://$bare" } }
    }
}

function Show-Proxy {
    $places = @(Get-ProxyPlace)
    $set = @($places | Where-Object { $_.Server })
    foreach ($p in $set) { Write-Say "$($p.Place): $($p.Server)$(if ($p.Bypass) { "   without the proxy: $($p.Bypass)" })" }
    $net = Get-InternetSettings
    if ($net.AutoConfigURL) {
        Add-Note "A proxy script is set ($(Hide-Secret $net.AutoConfigURL)). The registration does not use it: give it the proxy itself." 'proxy-set'
    }
    foreach ($p in @($set | Where-Object { $_.Secret })) {
        Add-Fail "$($p.Place): the proxy is set with a name or a password. Azure Local cannot use that." 'proxy-signin'
    }
    if (-not $script:Way -and $set.Count) { $script:Way = Get-NodeWay $set }
    if (-not $script:Way) { Add-Ok 'No proxy is set anywhere. The node goes out directly, and so do the tests.'; return }
    if ($set.Count) { Test-ProxySame $places $set }
    else { Add-Note "The tests use the proxy $script:Way, but it is not set on this node yet. The registration sets it with -Proxy." }
    if ($Proxy -and $set.Count -and (Get-BareProxy $Proxy) -ne (Get-BareProxy (Get-NodeWay $set))) {
        Add-Note "You gave the proxy $Proxy, but this node is set to $(Get-NodeWay $set). The tests use yours." 'proxy-set'
    }
    if ($script:Way -match '\.local(:|/|$)') {
        Add-Note 'The name of the proxy ends with .local. Azure Local does not support that: use another name or the address.' 'proxy-set'
    }
    Test-ProxyServer
}

# The same proxy in all places, and a bypass list that the registration takes. With an Azure Arc gateway, https goes to the
# Arc agent on this node (localhost:40343) and http to your own proxy. So https is compared with https, and http with http.
$ArcWay = 'localhost:40343'
function Test-ProxySame($Places, $Set) {
    $windows = @($Places | Where-Object { $_.Place -ne 'Azure Arc agent' })
    $same = $true
    $empty = @()
    foreach ($kind in 'https', 'http') {
        $mine = @($windows | Where-Object { $_.Place -notlike 'Environment*' -or $_.Place -eq "Environment ${kind}_PROXY" } |
                ForEach-Object { [pscustomobject]@{ Place = $_.Place; Server = (Get-BareProxy $_.Server $kind) } })
        # With the gateway and without a proxy of your own, the environment stays empty. That is right.
        if (@($mine | Where-Object { $_.Server -eq $ArcWay }).Count) { $mine = @($mine | Where-Object { $_.Server -or $_.Place -notlike 'Environment*' }) }
        if (@($mine | ForEach-Object { $_.Server } | Select-Object -Unique).Count -le 1) { continue }
        $same = $false
        $empty += @($mine | Where-Object { -not $_.Server } | ForEach-Object { $_.Place })
    }
    $empty = @($empty | Select-Object -Unique)
    if ($same) { Add-Ok 'The proxy is the same in all places of Windows.' }
    else { Add-Fail "The proxy is not the same in all places.$(if ($empty.Count) { " Not set in: $($empty -join ', ')." })" 'proxy-set' }
    foreach ($p in $Set) {
        if ($p.Bypass -match ',,') { Add-Fail "$($p.Place): the bypass list has an empty entry (,,)." 'proxy-set' }
        if ($p.Bypass -match '<local>') { Add-Fail "$($p.Place): the bypass list has <local>. The registration refuses that." 'proxy-set' }
        if ($p.Place -like 'Environment*' -and $p.Bypass.Contains('*')) {
            Add-Fail "$($p.Place): NO_PROXY has a star (*). The registration refuses that: write .contoso.com and 10.0.0.0/8." 'proxy-set'
        }
    }
    $past = @(Get-PastProxy $Set)
    if ($past.Count) {
        Add-Note ("The bypass list takes $($past.Count) names of Azure past the proxy, such as $(@($past | Select-Object -First 3) -join ', '). " +
            'This node goes to them directly, but the tests go through the proxy. Take these names out of the list.') 'proxy-set'
    }
}

# The names of the table that a bypass list covers. "*.contoso.com", ".contoso.com" and "contoso.com" are all in use.
function Get-PastProxy($Set) {
    $ends = @($Set | ForEach-Object { $_.Bypass -split '[;,]' } | ForEach-Object { $_.Trim().TrimStart('*').TrimStart('.').ToLowerInvariant() } |
            Where-Object { $_ -match '^[a-z0-9.-]*[a-z][a-z0-9.-]*$' } | Select-Object -Unique)
    foreach ($name in @(Get-Address '' | ForEach-Object { $_.Name } | Select-Object -Unique)) {
        if (@($ends | Where-Object { $name -eq $_ -or $name.EndsWith(".$_") }).Count) { $name }
    }
}

# Does the proxy itself answer, and does it open the way to the sign-in of Azure without a password?
function Test-ProxyServer {
    $one = [pscustomobject]@{ Name = 'login.microsoftonline.com'; Port = 443; Tls = $true; Path = '/common/oauth2'; Expect = '' }
    $r = @(Invoke-Probe @($one))[0]
    $v = Get-Verdict $one $r
    if ($v.State -eq 'FAIL') { Add-Fail "Through the proxy ${script:Way}: $($v.Text)" $v.Cause }
    else { Add-Ok "The proxy $script:Way opens the way to login.microsoftonline.com." }
}

# TLS 1.2 and the ciphers that Azure and the Arc agent (1.56 and newer) need.
function Test-TlsSettings {
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Client'
    $set = Get-ItemProperty $key @Quiet
    $off = $set -and (($null -ne $set.Enabled -and $set.Enabled -eq 0) -or $set.DisabledByDefault -eq 1)
    if ($off) { Add-Fail 'TLS 1.2 is switched off on this node (SCHANNEL, client).' 'node-tls' }
    $need = 'TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384', 'TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256', 'TLS_AES_256_GCM_SHA384', 'TLS_AES_128_GCM_SHA256'
    $have = @(Get-TlsCipherSuite @Quiet | ForEach-Object { $_.Name })
    $fit = @($need | Where-Object { $_ -in $have })
    if ($have.Count -and -not $fit.Count) { Add-Fail 'None of the ciphers that the Arc agent needs is switched on.' 'node-tls' }
    elseif (-not $off) { Add-Ok 'TLS 1.2 is on, and the ciphers for Azure are there.' }
    $net = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319' @Quiet
    if ($null -ne $net.SchUseStrongCrypto -and $net.SchUseStrongCrypto -eq 0) {
        Add-Note 'SchUseStrongCrypto is 0: PowerShell can fall back to old encryption that Azure refuses.' 'node-tls'
    }
}
#endregion
