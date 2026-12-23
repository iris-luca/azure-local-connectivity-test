# A node with the whole list of names, for dns-run-checks.ps1 and dns-fix-checks.ps1. Every name of Microsoft is known in the fake world.
$Domain = 'corp.test'
$DnsWait = 1000, 1500, 2000                                                     # 86 names at once: a busy computer needs a moment longer
foreach ($end in 'com', 'net', 'org', 'ms', 'io') { $world["*.$end"] = 'A 20.1.2.3' }
$world['eastus-gas.guestconfiguration.azure.com'] = 'CNAME eastus-gas.privatelink.guestconfiguration.azure.com'
$world['eastus-gas.privatelink.guestconfiguration.azure.com'] = 'CNAME gas.traffic.test'
$world['eastus.dp.kubernetesconfiguration.azure.com'] = 'CNAME eastus.privatelink.dp.kubernetesconfiguration.azure.com'
$world['eastus.privatelink.dp.kubernetesconfiguration.azure.com'] = 'CNAME k8s.edge.test'
${function:Get-WindowsAnswer} = { param([string[]]$Names) $o = @{}; foreach ($n in $Names) { $o[$n] = @('20.1.2.3') }; $o }
$realSelf = $SelfDns; $SelfDns = '^nobody$'                                     # the DNS servers of the checks lie on 127.0.1.x
$zone2 = 'privatelink.dp.kubernetesconfiguration.azure.com'
$whole = New-Dns $corp; $hides = New-Dns ($corp + @{ "*.$zone" = "NX $zone azureprivatedns.net"; "*.$zone2" = "NX $zone2 azureprivatedns.net" })
function Invoke-Dns([string[]]$Now, [string[]]$Say = @()) {
    Clear-Run; $script:PartNo = 2; $script:IsAdmin = $true; $script:dnsNow = $Now; $made.Clear(); $answers.Clear(); foreach ($x in $Say) { $answers.Enqueue($x) }
    $script:Screen = (Invoke-Part2 6>&1 | ForEach-Object { "$_" }) -join "`n"
    return @($Findings | Where-Object { $_.State -ne 'OK' } | ForEach-Object { "$($_.State) $($_.Cause) $($_.Text)" }) -join ' / '
}
$dead = New-Dns @{} $false $false
