#region PART 7: LOCAL NETWORK =========================================================================================
# Purpose: the registration needs only Azure. The deployment also needs the domain controllers, and the move of the VMs
# needs the nodes of the old cluster.
function Invoke-Part7 {
    $name = $Domain
    $me = Get-CimInstance Win32_ComputerSystem @Quiet
    if (-not $name -and $me.PartOfDomain) { $name = $me.Domain }
    if ($name) { Test-Domain $name } else { Write-Say 'No domain was tested: this node is in none. Give yours with -Domain contoso.com.' }
    foreach ($node in $OtherNode) { Test-OtherNode $node }
    if (-not $OtherNode.Count) { Write-Say 'No other node was tested. Give them with -OtherNode 10.0.0.11,10.0.0.12.' }
}

# Many ports of one server at the same time: a table with open, refused or silent for each.
function Test-PortSet([string]$Target, [int[]]$Ports, [int]$Wait = 3000) {
    $out = [ordered]@{}
    $tries = @(foreach ($p in $Ports) { $c = New-Object System.Net.Sockets.TcpClient; @{ Port = $p; Client = $c; Task = $c.ConnectAsync($Target, $p) } })
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    while ($time.ElapsedMilliseconds -lt $Wait -and @($tries | Where-Object { -not $_.Task.IsCompleted }).Count) { Start-Sleep -Milliseconds 20 }
    foreach ($t in $tries) {
        $out["$($t.Port)"] = 'silent'
        if ("$($t.Task.Status)" -eq 'RanToCompletion') { $out["$($t.Port)"] = 'open' }
        elseif ($t.Task.IsFaulted) {
            $e = $t.Task.Exception
            while ($e.InnerException) { $e = $e.InnerException }
            if ("$($e.SocketErrorCode)" -in 'ConnectionRefused', 'ConnectionReset') { $out["$($t.Port)"] = 'refused' }
        }
        $t.Client.Dispose()
    }
    return $out
}

# The domain controllers as DNS names them, and the ports that a member of the domain needs.
$DomainPorts = [ordered]@{ '53' = 'DNS'; '88' = 'Kerberos'; '135' = 'RPC'; '389' = 'LDAP'; '445' = 'SMB'; '464' = 'password change'
    '636' = 'LDAP over TLS'; '3268' = 'global catalog'; '9389' = 'AD web services' }
function Test-Domain([string]$Name) {
    $found = @(Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$Name" -Type SRV -DnsOnly @Quiet | ForEach-Object { $_.NameTarget } |
            Where-Object { $_ } | Select-Object -Unique)
    if (-not $found.Count) { Add-Fail "The DNS servers of this node know no domain controller of $Name." 'lan' $Name; return }
    Write-Say "Domain $Name with $($found.Count) domain controllers$(if ($found.Count -gt 8) { '; the first 8 are tested' })"
    $whole = 0
    foreach ($dc in @($found | Select-Object -First 8)) {
        $ports = Test-PortSet $dc @($DomainPorts.Keys)
        $shut = @($DomainPorts.Keys | Where-Object { $ports["$_"] -ne 'open' })
        if (-not $shut.Count) { $whole++; Add-Ok "$dc answers on all $($DomainPorts.Count) ports."; continue }
        if ($shut.Count -eq $DomainPorts.Count) {
            Add-Note "$dc answers on no port. That is fine when it stands at a place that this node does not use." 'lan' $dc
            continue
        }
        Add-Note "$dc does not answer on: $(@($shut | ForEach-Object { "$_ ($($DomainPorts[$_]))" }) -join ', ')" 'lan' $dc
    }
    if (-not $whole) { Add-Fail "No domain controller of $Name answers on all the ports that the deployment needs." 'lan' $Name }
}

# Another node. The first three ports answer on every node when nothing stands in between. On the others something listens
# only when it was set up or when the cluster runs, so a silence there says nothing. "Refused" is an answer as well.
$NodePorts = [ordered]@{ '135' = 'RPC'; '445' = 'SMB'; '5985' = 'WinRM' }
$NodePortsLater = [ordered]@{ '5986' = 'WinRM over TLS'; '3343' = 'cluster'; '6600' = 'live migration' }
function Test-OtherNode([string]$Node) {
    $ping = Send-Ping $Node 32
    $ports = Test-PortSet $Node (@($NodePorts.Keys) + @($NodePortsLater.Keys))
    $pick = {
        param($Set, [bool]$Answers)
        @($Set.Keys | Where-Object { ($ports["$_"] -ne 'silent') -eq $Answers } | ForEach-Object { "$_ ($($Set[$_]))" }) -join ', '
    }
    if (-not $ping -and -not (& $pick $NodePorts $true) -and -not (& $pick $NodePortsLater $true)) {
        Add-Fail "$Node does not answer at all, not even to a ping." 'lan' $Node
        return
    }
    $silent = & $pick $NodePorts $false
    if ($silent) { Add-Note "$Node is there, but silent on: $silent. A firewall does that, in between or on that node." 'lan' $Node }
    else { Add-Ok "$Node answers on $(& $pick $NodePorts $true)." }
    $later = & $pick $NodePortsLater $false
    if ($later) { Write-Say "$Node is silent on $later. That is normal until something runs there." }
}
#endregion

#region PART 8: AZURE ARC ON THIS NODE ================================================================================
# Purpose: what do Microsoft's own programs say? The registration writes its own test of the connections into a file, and the
# Arc agent has a check of its own. They are shown here in short, so that nobody has to search for them.
$ArcFolder = "$env:SystemRoot\System32\Bootstrap\DiagnosticsHistory"
function Invoke-Part8 {
    $script:Connected = $false                 # Show-Agent finds it out
    Show-RegistrationResult
    Show-Agent
    Show-AgentLog
}

# The file that Invoke-AzStackHciArcInitialization and the Configurator app write when they test the connections.
function Show-RegistrationResult {
    $files = @("$ArcFolder\ConnectivityValidation\AzStackHciEnvironmentReport.json", "$env:USERPROFILE\.AzStackHci\AzStackHciEnvironmentReport.json" |
            Where-Object { Test-Path $_ } | ForEach-Object { Get-Item $_ } | Sort-Object LastWriteTimeUtc -Descending)
    if (-not $files.Count) { Write-Say 'The registration has not tested its connections on this node yet: there is no result of it.'; return }
    $when = $files[0].LastWriteTimeUtc.ToString('yyyy-MM-dd HH:mm') + ' UTC'
    try { $all = @((Get-Content -LiteralPath $files[0].FullName -Raw | ConvertFrom-Json).Connectivity | Where-Object { $_ }) }
    catch { Add-Note "The result of the registration cannot be read: $(Get-ErrorText $_)"; return }
    if (-not $all.Count) { Write-Say "The result of the registration of $when holds no connection."; return }
    $bad = @($all | Where-Object { "$($_.AdditionalData.Status)" -eq 'FAILURE' -or "$($_.Status)" -in '1', 'FAILURE' })
    if (-not $bad.Count) { Add-Ok "The registration tested $($all.Count) connections on $when, and all of them passed."; return }
    $names = @{}
    foreach ($b in $bad) {
        $what = "$(@($b.AdditionalData.Resource)[0])"
        if (-not $what) { $what = "$($b.Name)" }
        $hard = "$($b.Severity)" -in '2', 'CRITICAL', 'Critical'
        if ($names[$what]) { continue }
        $names[$what] = $true
        if ($what -match 'pipelineagent\.azurecr\.io') {
            Write-Say ("The registration of $when also complains about pipelineagent.azurecr.io. Microsoft's test asks for this name, but it does not " +
                'exist: no firewall rule can help, and it does no harm.')
            continue
        }
        $why = ("$(@($b.AdditionalData.ExceptionMessage)[0])" -replace '\s+', ' ').Trim()
        $text = "Registration of ${when}: $what failed$(if ($why) { ": $why" })"
        if ($hard) { Add-Fail $text 'arc' $what } else { Add-Note $text 'arc' $what }
    }
}

# Is the Arc agent there, is it connected, and what does its own check say?
function Show-Agent {
    if (-not (Test-Path $ArcAgent)) { Write-Say 'The Arc agent is not installed on this node yet. The registration installs it.'; return }
    if (-not $script:IsAdmin) { Write-Say 'The Arc agent is asked only when the script runs as Administrator.'; return }
    $ErrorActionPreference = 'Continue'        # the agent writes its progress to the error channel
    try {
        $show = "$(& $ArcAgent show --json 2>$null)" | ConvertFrom-Json
        $script:Connected = "$($show.status)" -eq 'Connected'
        if ($script:Connected) { Add-Ok "The Arc agent $($show.agentVersion) is connected to Azure ($($show.location))." }
        else {
            $why = "$($show.status) $($show.agentErrorCode) $($show.agentErrorDetails)".Trim()
            Add-Note "The Arc agent $($show.agentVersion) is not connected: $why" 'arc'
        }
        $check = "$(& $ArcAgent check --location $Region --json 2>$null)" | ConvertFrom-Json
        $rows = @($check.PSObject.Properties | ForEach-Object { $_.Value })
        $bad = @($rows | Where-Object { "$($_.reachable)" -ne 'True' })
        foreach ($b in $bad) { Add-Fail "The check of the Arc agent: $($b.hostname) is not reachable. $($b.error)".Trim() 'arc' "$($b.hostname)" }
        foreach ($p in @($rows | Where-Object { "$($_.private)" -eq 'true' })) {
            Add-Fail "The check of the Arc agent: $($p.hostname) has a private address." 'dns-private' "$($p.hostname)"
        }
        if ($rows.Count -and -not $bad.Count) { Add-Ok "The check of the Arc agent reaches all $($rows.Count) addresses that it needs." }
    }
    catch { Add-Note "The Arc agent gave no answer that can be read: $(Get-ErrorText $_)" }
}

# The newest errors in the logs of the agent. The same error is shown once, with its last time. The words for the numbers come from Microsoft's page
# "Troubleshoot Azure Connected Machine agent connection issues".
$AgentCodes = @{
    AZCM0026 = 'addresses cannot be reached'; AZCM0041 = 'the sign-in is not valid'; AZCM0042 = 'Azure refused to create the resource: rights or name'
    AZCM0044 = 'a resource with this name exists already'; AZCM0062 = 'an error while connecting'; AZCM0067 = 'this machine is connected already'
    AZCM0075 = 'the settings of the cloud could not be loaded'; AZCM0081 = 'the certificate of the identity could not be loaded'
    AZCM0105 = 'no signed message from the Arc service'; AZCM0148 = 'the installer of the agent could not be loaded'
}
# The errors of one log as time, text and kind. Errors about the agent's own telemetry do no harm: they are left out.
function Read-AgentError([string]$Path, [DateTime]$Since) {
    $hits = @(Select-String -LiteralPath $Path -Pattern 'level=(error|fatal)' @Quiet | Where-Object { $_.Line -notmatch 'telemetry' })
    foreach ($hit in @($hits | Select-Object -Last 300)) {
        $at = [DateTime]::MinValue
        if ($hit.Line -notmatch 'time="([^"]+)"' -or -not [DateTime]::TryParse($Matches[1], [ref]$at)) { continue }
        if ($at.ToUniversalTime() -lt $Since) { continue }
        $said = if ($hit.Line -match 'msg="((?:[^"\\]|\\.)*)"') { $Matches[1] -replace '\\(["\\])', '$1' } else { $hit.Line }
        [pscustomobject]@{ At = $at.ToUniversalTime(); Text = $said; Kind = ($said -replace '[0-9a-f]{8}-[0-9a-f-]{27}|\d+', '#') }
    }
}
function Show-AgentLog {
    # When the agent is connected now, only the errors of the last hour say something. The older ones are solved.
    $since = [DateTime]::UtcNow.AddHours($(if ($script:Connected) { -1 } else { -72 }))
    $all = @(foreach ($file in 'azcmagent.log', 'himds.log') { Read-AgentError "$env:ProgramData\AzureConnectedMachineAgent\Log\$file" $since })
    $kinds = @(foreach ($g in @($all | Group-Object Kind)) {
            $last = @($g.Group | Sort-Object At)[-1]
            [pscustomobject]@{ At = $last.At; Text = $last.Text; Times = $g.Count }
        })
    foreach ($k in @($kinds | Sort-Object At | Select-Object -Last 4)) {
        $code = if ($k.Text -match 'AZCM\d{4}' -and $AgentCodes[$Matches[0]]) { " [$($Matches[0]): $($AgentCodes[$Matches[0]])]" }
        $when = "$($k.At.ToString('yyyy-MM-dd HH:mm')) UTC$(if ($k.Times -gt 1) { " ($($k.Times) times)" })"
        Add-Note "Log of the Arc agent, ${when}: $($k.Text.Substring(0, [Math]::Min(220, $k.Text.Length)))$code" 'arc'
    }
}
#endregion
