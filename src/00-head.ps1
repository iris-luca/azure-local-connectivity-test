#Requires -Version 5.1
<#
  Test-AzLocalConnectivity.ps1                                                   version 1.0.0, 22 December 2026

  WHAT IT IS FOR
  A node of Azure Local cannot be registered with Azure Arc, or its deployment stops, and the message says that a
  connection fails. This script tests every connection that the node needs in the region East US. It says which one fails,
  at which step it fails, what that means and who can solve it. It also writes the list of rules for the network team.

  IT CHANGES NOTHING. It installs nothing, sets nothing and sends nothing to us. It writes one folder with its report.

  HOW TO START (on the node, in PowerShell as Administrator)
      powershell -ExecutionPolicy Bypass -File C:\AzLocal\Test-AzLocalConnectivity.ps1
  It takes one to three minutes. After a repair, start it again in the same way.

  THE PARTS. Without -Part, all of them run.
      1  This node          network ports, address, gateway, the firewall of Windows, the hosts file
      2  Names              does every DNS server of this node answer, and are the answers right?
      3  Clock              a wrong clock breaks every sign-in
      4  Proxy and TLS      is a proxy set, everywhere the same, and does it answer? Is TLS 1.2 on?
      5  Azure              about 75 addresses: name, port, proxy, encryption, certificate, answer
      6  Registry           a real download from the container registry of Microsoft, as the deployment does it
      7  Local network      domain controllers and other nodes (with -Domain and -OtherNode)
      8  Azure Arc          what the registration itself wrote on this node, and the check of the Arc agent
  One part alone:     ... -Part 5            Two parts:     ... -Part 2,5

  IF YOU USE ONE OF THESE, NAME IT
      -Proxy http://proxy.contoso.com:8080         test through this proxy, also when it is not set on the node yet
      -ArcGateway https://<id>.gw.arc.azure.com    you register through an Azure Arc gateway
      -KeyVault <name>  -WitnessStorage <name>     the key vault and the storage account of your deployment
      -Domain contoso.com                          test the domain controllers too
      -OtherNode 10.0.0.11,10.0.0.12               test the way to other nodes too
#>
param(
    [string[]]$Part = @('1,2,3,4,5,6,7,8'),        # the parts to run, such as 5 or 2,5
    [string]$Proxy = '',                           # such as http://proxy.contoso.com:8080; empty = what is set on the node
    [string]$ArcGateway = '',                      # such as https://<id>.gw.arc.azure.com
    [string]$KeyVault = '',                        # the name, such as contoso-kv
    [string]$WitnessStorage = '',                  # the name, such as contosowitness
    [string]$Domain = '',                          # such as contoso.com; empty = the domain of this node, when it has one
    [string[]]$OtherNode = @(),                    # names or addresses of other nodes
    [string]$Folder = 'C:\AzLocal\Connectivity',   # every run writes a folder of its own in here
    [ValidateRange(3, 60)][int]$TimeoutSeconds = 10  # how long one step may take before it counts as failed
)

#region SETTINGS AND HELPERS ==========================================================================================
# A node that is already part of a cluster runs with Application Control: PowerShell is restricted there and cannot test.
if ("$($ExecutionContext.SessionState.LanguageMode)" -ne 'FullLanguage') {
    Write-Host '  STOP  Application Control restricts PowerShell on this node, so the script cannot test here.' -ForegroundColor Red
    Write-Host '        This is normal on a node that is already part of a cluster. Run the script on the new node,' -ForegroundColor Red
    Write-Host '        before its deployment.' -ForegroundColor Red
    if ($MyInvocation.InvocationName -ne '.') { exit 2 }
    return
}
$ErrorActionPreference = 'Stop'
$Quiet = @{ ErrorAction = 'SilentlyContinue' }     # for reads that may find nothing
# Started with "powershell -File", a list such as 2,5 arrives as one text. So every list is taken apart here.
$OtherNode = @($OtherNode -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Chosen = @($Part -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)
$KeyVault = ($KeyVault -replace '^https?://' -split '[./]')[0]              # the whole address is fine too
$WitnessStorage = ($WitnessStorage -replace '^https?://' -split '[./]')[0]
$Region = 'eastus'
$ArcAgent = "$env:ProgramFiles\AzureConnectedMachineAgent\azcmagent.exe"
$Findings = New-Object System.Collections.ArrayList   # everything that was found, for the summary and the report
$Tested = New-Object System.Collections.ArrayList     # every address of part 5 with its result
$script:Way = $Proxy                                  # the proxy that the tests use; part 4 fills it when the node has one
$script:From = ''                                     # the address of this node; part 1 fills it
$script:PartNo = 0
$script:Connected = $false                            # part 8 finds out whether the Arc agent is connected

# One text behind its mark. A long text goes on several lines and is cut between two words. A text that begins with a
# space is a command to copy: it stays on one line.
function Write-Marked([string]$Mark, [string]$Text, [string]$Color) {
    $look = @{}
    if ($Color) { $look.ForegroundColor = $Color }
    while ($Text.Length -gt 104 -and $Text -match '^\S') {
        $cut = $Text.LastIndexOf(' ', 104)
        if ($cut -lt 1) { break }
        Write-Host "  $Mark$($Text.Substring(0, $cut))" @look
        $Text = $Text.Substring($cut + 1)
        $Mark = ' ' * $Mark.Length
    }
    Write-Host "  $Mark$Text" @look
}
function Write-Head([string]$Text) { Write-Host ''; Write-Host "== $Text" -ForegroundColor Cyan }
function Write-Say([string]$Text) { Write-Marked '' $Text }

# A result: it goes to the screen now, and to the summary and the report later. State is OK, NOTE or FAIL.
# Cause is a key of the table $Causes, which holds the meaning, who can solve it, and how.
function Add-Finding([string]$State, [string]$Text, [string]$Cause = '', [string]$Item = '') {
    $null = $Findings.Add([pscustomobject]@{ Part = $script:PartNo; State = $State; Text = $Text; Cause = $Cause; Item = $Item })
    $color = @{ OK = 'Green'; NOTE = 'Yellow'; FAIL = 'Red' }[$State]
    Write-Marked ('{0,-6}' -f $State) $Text $color
}
function Add-Ok([string]$Text) { Add-Finding 'OK' $Text }
function Add-Note([string]$Text, [string]$Cause = '', [string]$Item = '') { Add-Finding 'NOTE' $Text $Cause $Item }
function Add-Fail([string]$Text, [string]$Cause, [string]$Item = '') { Add-Finding 'FAIL' $Text $Cause $Item }

# The last and innermost message of an error, on one line.
function Get-ErrorText($ErrorRecord) {
    $e = $ErrorRecord.Exception
    while ($e.InnerException) { $e = $e.InnerException }
    return ("$($e.Message)" -replace '\s+', ' ').Trim()
}

# Is one TCP port open? Open, refused (somebody answers: the port is closed) or silent (nobody answers).
function Test-Port([string]$Target, [int]$Port, [int]$Wait = 3000) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($Target, $Port)
        if (-not $task.Wait($Wait)) { return 'silent' }
        return 'open'
    }
    catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        if ($e -is [System.Net.Sockets.SocketException] -and "$($e.SocketErrorCode)" -in 'ConnectionRefused', 'ConnectionReset') { return 'refused' }
        return 'silent'
    }
    finally { $client.Dispose() }
}

# Is this an address of a private network, or one that leads nowhere?
function Test-PrivateIp([string]$Ip) {
    return $Ip -match '^(10\.|127\.|0\.|169\.254\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.|::1$|f[cd]|fe80)'
}
#endregion
