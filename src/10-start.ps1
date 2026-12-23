#region START =========================================================================================================
$PartText = @{
    1 = 'This node', 'Has the node an address and a gateway that answers, and does it block anything itself?'
    2 = 'Names (DNS)', 'Does every DNS server give a right address for every name? If not: which zone or which server is the reason?'
    3 = 'Clock', 'Azure refuses a node with a wrong clock.'
    4 = 'Proxy and TLS', 'Is a proxy set, everywhere the same, and does it answer? Is TLS 1.2 on?'
    5 = 'Azure, region East US', 'Tests every address that Azure Local needs: name, port, proxy, encryption, certificate, answer.'
    6 = 'Container registries (ACR and MCR)', 'Tests the registries and really loads a small file, as the deployment does it.'
    7 = 'Local network', 'Domain controllers and other nodes. The deployment needs them, the registration does not.'
    8 = 'Azure Arc on this node', 'What the registration itself and the Arc agent say.'
}

# The parts that were asked for, one after the other. A part that breaks does not stop the others.
function Invoke-AllParts {
    foreach ($n in @($Chosen | ForEach-Object { [int]$_ })) {
        $script:PartNo = $n
        Write-Head "PART $n of 8: $($PartText[$n][0])"
        Write-Marked 'Purpose  ' $PartText[$n][1]
        try { & "Invoke-Part$n" }
        catch { Add-Fail "Part $n stopped before its end: $(Get-ErrorText $_) (line $($_.InvocationInfo.ScriptLineNumber) of the script)" 'tool' }
    }
}

function Start-Test {
    $me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    $script:IsAdmin = $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($Loose) {
        Write-Marked 'STOP  ' 'A list has a comma between its parts, and no space: -DnsServer 10.0.0.1,10.0.0.2 or -Part 2,5.' Red
        return 2
    }
    if ($script:Way -and $script:Way -notmatch '^http://[^/:]+:\d+/?$') {
        Write-Marked 'STOP  ' ("-Proxy must look like http://proxy.contoso.com:8080, not: $(Hide-Secret $script:Way). Azure Local takes no proxy with " +
            'https:// and none with a password. When you gave no proxy: a list such as -DnsServer 10.0.0.1,10.0.0.2 has a comma between ' +
            'its parts, and no space.') Red
        return 2
    }
    if (-not $Chosen.Count -or @($Chosen | Where-Object { "$_" -notmatch '^[1-8]$' }).Count) {
        Write-Marked 'STOP  ' '-Part takes numbers from 1 to 8, such as -Part 5 or -Part 2,5.' Red
        return 2
    }
    $wrong = Get-WrongName
    if ($wrong) { Write-Marked 'STOP  ' $wrong Red; return 2 }
    $script:DnsServer = @($DnsServer | ForEach-Object { Get-PlainIp $_ } | Select-Object -Unique)
    # A folder without its drive: some commands would look for it in another place than PowerShell does.
    try { $script:Folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Folder) } catch { $null = $_ }
    if ($ArcGateway -and $ArcGateway -notmatch '^https://') { $script:ArcGateway = "https://$ArcGateway" }
    $place = Join-Path $Folder "$env:COMPUTERNAME-$([DateTime]::Now.ToString('yyyyMMdd-HHmmss'))"
    # Two runs can start in the same second, such as one for every DNS server. Each gets a folder of its own.
    foreach ($p in $place, "$place-$PID") { try { $null = New-Item -ItemType Directory -Path $p; $place = $p; break } catch { $null = $_ } }
    if (-not (Test-Path -LiteralPath $place -PathType Container)) {
        Write-Marked 'STOP  ' "The folder for the report cannot be made: $place. Give another one with -Folder." Red
        return 2
    }
    $script:Place = $place
    $script:NameRows = @(); $script:NameItems = @(); $script:NameDead = @(); $script:NameBlind = @(); $script:Caught = $false
    $Outside.Clear(); $OutShut.Clear()
    try { $null = Start-Transcript -Path (Join-Path $place 'Screen.log') } catch { $null = $_ }
    try {
        Write-Head "Test-AzLocalConnectivity 1.1.0: $env:COMPUTERNAME, region East US"
        if ($Fix) { Write-Say 'With -Fix, part 2 can change the DNS settings of this node. It asks before each change.' }
        else { Write-Say 'This test changes nothing on the node.' }
        # The address of the node and its proxy are needed by every part, also when parts 1 and 4 do not run.
        if ($Chosen -notcontains '1') { Set-FromAddress }
        if (-not $script:Way) { Set-WayFromNode }
        Invoke-AllParts
        $problems = @(Get-Problem)
        $rules = @(Get-RuleRow @($Tested | Where-Object { $_.State -ne 'OK' -and $_.Cause -in $WallCauses }))
        Show-Result $problems $rules
        Save-Report $place $problems $rules
        Write-Host ''
        Write-Say "The report: $(Join-Path $place 'Connectivity-Report.html')"
        Write-Say "Everything of this run: $place"
    }
    finally { try { $null = Stop-Transcript } catch { $null = $_ } }
    if (@($problems | Where-Object { $_.Hard }).Count) { return 1 }
    return 0
}
# What was given for part 2, before anything is asked. A wrong name or address would look like a fault of the DNS server.
function Get-WrongName {
    $ip = $null
    if ($Unknown) { return "This script has no parameter $Unknown. All of them: Get-Help .\Test-AzLocalConnectivity.ps1 -Detailed" }
    $name = '^(?=.{1,253}$)[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?)*$'
    # Windows reads 010.0.0.1 as 8.0.0.1, and 10.1 as 10.0.0.1. Nobody means that.
    $four = '^(\d|[1-9]\d{1,2})(\.(\d|[1-9]\d{1,2})){3}$'
    foreach ($s in $DnsServer) {
        if (-not [System.Net.IPAddress]::TryParse($s, [ref]$ip) -or ($s -notmatch ':' -and $s -notmatch $four)) {
            return "-DnsServer takes addresses such as 10.0.0.1, not: $s"
        }
    }
    foreach ($n in $ExtraName) {
        if ($n -notmatch $name -or $n -notmatch '\.' -or [System.Net.IPAddress]::TryParse($n, [ref]$ip)) {
            return "-ExtraName takes whole names such as updates.contoso.com, not: $n"
        }
    }
    if ($Domain -and $Domain -notmatch $name) { return "-Domain takes the name of your domain, such as contoso.com, not: $Domain" }
    if ($ClusterName -and $ClusterName -notmatch '^[a-z0-9][a-z0-9-]{0,14}$') {
        return "-ClusterName takes a name of up to 15 letters and digits, not: $ClusterName"
    }
    if ($Chosen -notcontains '2' -and ($DnsServer.Count -or $ExtraName.Count -or $ClusterName -or $WatchMinutes -or $Fix)) {
        return '-DnsServer, -ExtraName, -ClusterName, -WatchMinutes and -Fix belong to part 2. Add it, such as -Part 2.'
    }
    return ''
}
# An address in its usual form. A public DNS server is known as one, however its address was typed.
function Get-PlainIp([string]$Text) {
    $ip = [System.Net.IPAddress]::Parse($Text)
    if ($ip.IsIPv4MappedToIPv6) { $ip = $ip.MapToIPv4() }
    return "$ip"
}
function Set-FromAddress {
    $way = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 @Quiet | Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric })[0]
    if ($way) { $script:From = @(Get-NetIPAddress -InterfaceIndex $way.ifIndex -AddressFamily IPv4 @Quiet | ForEach-Object { $_.IPAddress })[0] }
}
function Set-WayFromNode {
    $set = @(Get-ProxyPlace | Where-Object { $_.Server })
    if ($set.Count) { $script:Way = Get-NodeWay $set; Write-Say "The tests go through the proxy of this node: $script:Way" }
}

# Loaded with a dot in front (. .\Test-AzLocalConnectivity.ps1), the script only offers its functions. The checks use that.
if ($MyInvocation.InvocationName -ne '.') { exit [int]@(Start-Test)[-1] }
#endregion
