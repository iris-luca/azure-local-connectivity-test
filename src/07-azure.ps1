#region PART 5: AZURE =================================================================================================
# Purpose: every address that Azure Local needs in East US, step by step: name, port, proxy, encryption, certificate, answer.
$NeedText = @{ register = 'the registration stops on it'; note = 'the registration only warns'; deploy = 'the deployment needs it'
    later = 'the running cluster needs it' }

# The maker of this server decides which update addresses are tested.
function Get-Maker {
    $name = "$((Get-CimInstance Win32_ComputerSystem @Quiet).Manufacturer)"
    foreach ($m in 'Dell', 'HPE', 'Lenovo', 'DataON', 'Hitachi') { if ($name -match $m) { return $m } }
    if ($name -match 'Hewlett') { return 'HPE' }
    return ''
}

function Invoke-Part5 {
    $list = @(Get-Address (Get-Maker) | Where-Object { $_.Group -ne 'registry' })
    if (-not $ArcGateway) { $list += $RelayAsk }
    Test-AddressList $list
    if (-not $KeyVault) { Write-Say 'Your key vault was not tested. Give its name with -KeyVault <name>.' }
}

# The names of the relay change: Azure gives out the ones for East US at this moment. Some of them are tested after the
# others. The list can take half a minute, so it is asked for beside the other tests, and only once.
$RelayAsk = [pscustomobject]@{ Group = 'relay'; Need = 'register'; Name = 'guestnotificationservice.azure.com'; Port = 443; Tls = $true
    Path = "/urls/allowlist?api-version=2020-01-01&location=$Region"; Address = 'the list of the relay names'; Rule = '*.servicebus.windows.net'
    Gateway = $false; Expect = ''; Answer = 40; Once = $true }
function Get-RelayAddress($Said) {
    $names = @([regex]::Matches("$($Said.Body)", '"([a-z0-9-]+\.servicebus\.windows\.net)"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $some = @($names | Where-Object { $_ -like 'azgn*' } | Select-Object -First 3) + @($names | Where-Object { $_ -notlike 'azgn*' } | Select-Object -First 2)
    foreach ($n in $some) {
        [pscustomobject]@{ Group = 'arc'; Need = 'register'; Name = $n; Port = 443; Tls = $true; Path = '/$hc'; Address = "https://$n/"
            Rule = '*.servicebus.windows.net'; Gateway = $true; Expect = '' }
    }
}

# Tests a list of addresses and shows the result, group by group. Only what does not work is shown address by address.
function Test-AddressList($List) {
    if ($ArcGateway) {
        $through = @($List | Where-Object { $_.Gateway })
        $List = @($List | Where-Object { -not $_.Gateway })
        Write-Say "$($through.Count) addresses go through your Azure Arc gateway and are not tested here."
        if (-not $List.Count) { return }
    }
    $say = "Testing $(@($List | Where-Object { $_.Group -ne 'relay' }).Count) addresses$(if ($script:Way) { " through the proxy $script:Way" })."
    if ($List.Count -gt 30) { $say += ' This takes up to two minutes when many of them are blocked.' }
    Write-Say $say
    $probes = @(Invoke-Probe $List)
    $last = $List.Count - 1
    if ($List[$last].Group -eq 'relay') {
        $relay = @(Get-RelayAddress $probes[$last])
        $List = @($List | Select-Object -First $last) + $relay
        $probes = @($probes | Select-Object -First $last)
        if ($relay.Count) { $probes += @(Invoke-Probe $relay) }
    }
    $rows = @(for ($i = 0; $i -lt $List.Count; $i++) {
            $v = Get-Verdict $List[$i] $probes[$i]
            [pscustomobject]@{ Address = $List[$i]; Probe = $probes[$i]; State = $v.State; Cause = $v.Cause; Text = $v.Text }
        })
    # No way to one address, while others answer: that is no fault of this node. Something rejects this one.
    if (@($rows | Where-Object { $_.State -eq 'OK' }).Count) {
        foreach ($r in @($rows | Where-Object { $_.Cause -eq 'node-net' })) { $r.Cause = 'wall-refuse' }
    }
    foreach ($r in $rows) { $null = $Tested.Add($r) }
    foreach ($key in $Groups.Keys) {
        $mine = @($rows | Where-Object { $_.Address.Group -eq $key })
        if ($mine.Count) { Show-Group $Groups[$key] $mine }
    }
}
function Show-Group([string]$Title, $Rows) {
    $good = @($Rows | Where-Object { $_.State -eq 'OK' })
    $bad = @($Rows | Where-Object { $_.State -ne 'OK' } | Sort-Object { @('FAIL', 'NOTE').IndexOf($_.State) }, Cause)
    if (-not $bad.Count) { Add-Ok "${Title}: $(if ($Rows.Count -eq 1) { 'the address answers' } else { "all $($Rows.Count) answer" })."; return }
    $state = if (@($bad | Where-Object { $_.State -eq 'FAIL' }).Count) { 'FAIL' } else { 'NOTE' }
    Write-Marked ('{0,-6}' -f $state) "${Title}: $($good.Count) of $($Rows.Count) answer." $(if ($state -eq 'FAIL') { 'Red' } else { 'Yellow' })
    foreach ($b in $bad) {
        $where = "$($b.Address.Name):$($b.Address.Port)"
        $null = $Findings.Add([pscustomobject]@{ Part = $script:PartNo; State = $b.State; Text = "$where $($b.Text)"; Cause = $b.Cause; Item = $where })
        $why = if ($b.State -eq 'FAIL') { "   ($($NeedText[$b.Address.Need]))" }
        Write-Marked '        ' "$where   $($b.Text)$why" $(if ($b.State -eq 'FAIL') { 'Red' } else { 'Yellow' })
    }
}
#endregion

#region PART 6: CONTAINER REGISTRY ====================================================================================
# Purpose: the deployment loads its programs as container images from Azure Container Registry (ACR) and from the registry
# of Microsoft (MCR). An open port is not enough: the files themselves come from other names than the registry. So a small
# file of a public test image (977 bytes) is really loaded, and its fingerprint is compared.
$TestFile = '1b930d010525941c1d56ec53b97bd057a67ae1865eebf042686d2a2d18271ced'
function Invoke-Part6 {
    Test-AddressList @(Get-Address '' | Where-Object { $_.Group -eq 'registry' })
    if ($ArcGateway) { return }
    $make = {
        param([uri]$Uri)
        [pscustomobject]@{ Group = 'registry'; Need = 'deploy'; Name = $Uri.Host; Port = $Uri.Port; Tls = $true; Path = $Uri.PathAndQuery
            Address = "https://$($Uri.Host)/"; Rule = '*.data.mcr.microsoft.com'; Gateway = $true; Expect = '' }
    }
    $first = & $make "https://mcr.microsoft.com/v2/mcr/hello-world/blobs/sha256:$TestFile"
    $r = @(Invoke-Probe @($first))[0]
    $v = Get-Verdict $first $r
    if ($v.State -eq 'FAIL') { Add-Fail "Test download: mcr.microsoft.com: $($v.Text)" $v.Cause 'mcr.microsoft.com:443'; return }
    if (-not $r.Headers['location']) {
        Add-Note "Test download: mcr.microsoft.com gave no place for the test file ($($r.Status)). The registry itself answers."
        return
    }
    $next = & $make $r.Headers['location']
    $r = @(Invoke-Probe @($next))[0]
    $v = Get-Verdict $next $r
    if ($v.State -eq 'FAIL') {
        # The name can be a new one that is not in the table: then it belongs into the list for the network team too.
        if ($next.Name -notin @($Tested | ForEach-Object { $_.Address.Name })) {
            $null = $Tested.Add([pscustomobject]@{ Address = $next; Probe = $r; State = $v.State; Cause = $v.Cause; Text = $v.Text })
        }
        Add-Fail "Test download: the registry sends this node to $($next.Name) for its files, and that fails: $($v.Text)" $v.Cause "$($next.Name):443"
        return
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $print = [BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::GetEncoding(28591).GetBytes($r.Body))).Replace('-', '').ToLowerInvariant()
    if ($print -eq $TestFile) { Add-Ok "Test download: a file came from the registry through $($next.Name), complete and unchanged." }
    else {
        $text = "Test download: the file from $($next.Name) came back changed or cut ($($r.Status), $($r.Body.Length) bytes)."
        Add-Fail $text 'blocked-page' "$($next.Name):443"
    }
}
#endregion
