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

#region THE ADDRESSES ==================================================================================================
# Every address that Azure Local needs in the region East US. Sources:
#   - Microsoft's list "Azure Local required deployment Endpoints for East US Region" (Azure/AzureStack-Tools on GitHub)
#   - the addresses that Microsoft's own registration check tests (module AzStackHci.EnvironmentChecker)
#   - three names that are on neither list, but that Azure gave to nodes in East US when we registered them:
#     northamerica-ats.his.arc.azure.com, eastus2-gas.guestconfiguration.azure.com and eastus.data.mcr.microsoft.com
#
# Need      register = the registration tests it and stops when it fails     note  = the registration tests it and only warns
#           deploy   = the deployment of the cluster needs it                later = the running cluster needs it
# Rule      what to allow in the firewall, when that is wider than this one name
# Gateway   yes = with an Azure Arc gateway this address needs no firewall rule of its own
# Expect    what a genuine answer looks like: registry = a container registry, der = a certificate list, cab = a Windows
#           cabinet file, or a text. Empty = every answer of the server is good, "404 not found" as well.

$Groups = [ordered]@{
    signin   = 'Sign-in (Microsoft Entra ID)'
    arc      = 'Azure Arc: registration and agent'
    local    = 'Azure Local: service, extensions, deployment'
    registry = 'Container registries (ACR and MCR)'
    vm       = 'Resource bridge, VMs and Kubernetes'
    monitor  = 'Monitoring and diagnostics'
    crl      = 'Certificate checks (port 80)'
    vendor   = 'Maker of the server: driver and firmware updates'
    own      = 'Your own Azure resources'
}

$AddressTable = @'
Group;Need;Address;Rule;Gateway;Expect
signin;register;https://login.microsoftonline.com/common/oauth2;;no;
signin;register;https://login.windows.net/common/oauth2;;yes;
signin;register;https://login.microsoft.com/common/oauth2;;yes;
signin;register;https://eastus.login.microsoft.com/common/oauth2;*.login.microsoft.com;no;
signin;register;https://sts.windows.net/common/oauth2;;yes;
signin;register;https://pas.windows.net/;;yes;
signin;register;https://graph.microsoft.com/v1.0/;;yes;
signin;register;https://graph.windows.net/;;yes;
arc;register;https://management.azure.com/metadata/endpoints?api-version=2022-08-01;;no;
arc;register;https://gbl.his.arc.azure.com/;*.his.arc.azure.com;no;
arc;register;https://eus.his.arc.azure.com/;*.his.arc.azure.com;no;
arc;register;https://northamerica-ats.his.arc.azure.com/;*.his.arc.azure.com;no;
arc;register;https://eastus-gas.guestconfiguration.azure.com/;*.guestconfiguration.azure.com;yes;
arc;register;https://eastus2-gas.guestconfiguration.azure.com/;*.guestconfiguration.azure.com;yes;
arc;register;https://agentserviceapi.guestconfiguration.azure.com/;*.guestconfiguration.azure.com;yes;
arc;register;https://guestnotificationservice.azure.com/;;yes;
arc;register;https://azgnrelay-eastus-l1.servicebus.windows.net/$hc;*.servicebus.windows.net;yes;
arc;register;https://www.powershellgallery.com/;;yes;
arc;register;https://portal.azure.com/;;yes;
arc;note;https://download.microsoft.com/;;yes;
arc;note;https://aka.ms/hciconnectivitytargets;;no;
arc;note;https://go.microsoft.com/;;yes;
arc;note;https://www.microsoft.com/;;yes;
local;register;https://dp.stackhci.azure.com/_ping;;yes;
local;register;https://licensing.platform.edge.azure.com/_health;;yes;
local;register;https://billing.platform.edge.azure.com/_health;;yes;
local;register;https://azurestackreleases.download.prss.microsoft.com/;;no;
local;register;https://hciarcvmsstorage.z13.web.core.windows.net/;;yes;
local;register;https://settings-win.data.microsoft.com/;;yes;
local;note;https://azurestackhci.azurefd.net/;;yes;
local;note;https://edgesupprd.trafficmanager.net/;;yes;
local;note;https://azurewatsonanalysis-prod.core.windows.net/ping;;yes;
local;deploy;http://www.msftconnecttest.com/connecttest.txt;;no;Microsoft Connect Test
registry;register;https://hciarcvmscontainerregistry.azurecr.io/v2/;;yes;registry
registry;register;https://mcr.microsoft.com/v2/;;yes;registry
registry;register;https://ecpacr.azurecr.io/v2/;;yes;registry
registry;register;https://kvamanagementoperator.azurecr.io/v2/;;yes;registry
registry;register;https://linuxgeneva-microsoft.azurecr.io/v2/;;yes;registry
registry;register;https://azurearcfork8s.azurecr.io/v2/;;yes;registry
registry;register;https://azurearcfork8sdev.azurecr.io/v2/;;yes;registry
registry;register;https://westus.data.mcr.microsoft.com/;*.data.mcr.microsoft.com;yes;
registry;deploy;https://eastus.data.mcr.microsoft.com/;*.data.mcr.microsoft.com;yes;
registry;deploy;https://northeurope.data.mcr.microsoft.com/;*.data.mcr.microsoft.com;yes;
registry;deploy;https://westeurope.data.mcr.microsoft.com/;*.data.mcr.microsoft.com;yes;
registry;deploy;https://hybridaks.azurecr.io/v2/;;yes;registry
registry;deploy;https://aszk8snetworking.azurecr.io/v2/;;yes;registry
vm;register;https://eastus.dp.kubernetesconfiguration.azure.com/;;yes;
vm;register;https://eastus.dp.prod.appliances.azure.com/;;yes;
vm;register;https://arcplatformcliextprod.blob.core.windows.net/;*.blob.core.windows.net;yes;
vm;register;https://arcplatformcliextprod.z13.web.core.windows.net/;;yes;
vm;register;https://msk8s.api.cdp.microsoft.com/;;yes;
vm;register;https://msk8s.sb.tlu.dl.delivery.mp.microsoft.com/;;yes;
vm;register;https://packages.microsoft.com/;;yes;
vm;note;https://hybridaksstorage.z13.web.core.windows.net/;;yes;
vm;note;https://fe3cr.delivery.mp.microsoft.com/;;yes;
vm;note;https://geo.prod.do.dsp.mp.microsoft.com/;*.do.dsp.mp.microsoft.com;yes;
vm;deploy;https://k8connecthelm.azureedge.net/;;yes;
vm;deploy;https://k8sconnectcsp.azureedge.net/;;yes;
vm;later;https://eastus.obo.arc.azure.com:8084/;;no;
vm;later;https://eastus.service.waconazure.com/;*.waconazure.com;yes;
monitor;register;https://gcs.prod.monitoring.core.windows.net/healthcheck;;yes;
monitor;register;https://global.prod.microsoftmetrics.com/;;yes;
monitor;register;https://prod5.prod.microsoftmetrics.com/;;yes;
monitor;register;https://prod5.prod.hot.ingestion.msftcloudes.com/;;yes;
monitor;register;https://adhs.events.data.microsoft.com/;;yes;
monitor;register;https://v20.events.data.microsoft.com/;;yes;
monitor;deploy;https://qos.prod.warm.ingest.monitor.core.windows.net/;;yes;
monitor;deploy;https://eastus-shared.prod.warm.ingest.monitor.core.windows.net/;;yes;
monitor;deploy;https://westus-shared.prod.warm.ingest.monitor.core.windows.net/;;yes;
monitor;deploy;https://dc.services.visualstudio.com/;;no;
crl;register;http://crl.microsoft.com/pki/crl/products/MicRooCerAut2011_2011_03_22.crl;;no;der
crl;register;http://oneocsp.microsoft.com/ocsp/{ocsp};;no;der
crl;register;http://ocsp.digicert.com/{ocsp};;no;der
crl;register;http://ocsp2.globalsign.com/gsorganizationvalsha2g2/{ocsp};;no;der
crl;register;http://ts-crl.ws.symantec.com/{ocsp};;no;der
crl;register;http://ts-ocsp.ws.symantec.com/{ocsp};;no;der
crl;register;http://s.symcd.com/{ocsp};;no;der
crl;deploy;http://ocsp.globalsign.com/rootr3/{ocsp};;no;der
crl;deploy;http://crl3.digicert.com/DigiCertGlobalRootG2.crl;;no;der
crl;deploy;http://crl4.digicert.com/DigiCertGlobalRootG2.crl;;no;der
crl;deploy;http://www.microsoft.com/pkiops/crl/Microsoft%20Azure%20RSA%20TLS%20Issuing%20CA%2003.crl;;no;der
crl;deploy;http://ctldl.windowsupdate.com/msdownload/update/v3/static/trustedr/en/authrootstl.cab;;no;cab
'@

# The makers with their update lists (Microsoft's lists "OEMEndpoints"). The maker of this server is read from the server.
$VendorTable = @'
Vendor;Address
Dell;https://downloads.dell.com/folderdatastore/apex-cp-azure/prod01/SBE_Discovery_Dell.xml
HPE;https://h41380.www4.hpe.com/hpe/microsoft/SBE_Discovery_HPE.xml
HPE;https://h30302.www3.hpe.com/pub/
Lenovo;https://thinkagile.lenovo.com/MX/SBE/SBE_Discovery_Lenovo.xml
DataON;https://dataonsbe.blob.core.windows.net/sbe-manifest/SBE_Discovery_DataON.xml
DataON;https://dataonsbe.azurewebsites.net/download
Hitachi;https://download.hitachivantara.com/ucpasbe/xml/SBE_Discovery_HitachiVantara.xml
'@

# Rules on Microsoft's list that hold no single name to test. They go into the list for the network team as they are.
$UntestedRules = @(
    @{ Rule = '*.guestnotificationservice.azure.com'; Port = 443; Why = 'registration' }
    @{ Rule = '*.prod.hot.ingest.monitor.core.windows.net'; Port = 443; Why = 'diagnostic data' }
    @{ Rule = '*.blob.storage.azure.net'; Port = 443; Why = 'downloads from Azure storage' }
    @{ Rule = '*.prod.do.dsp.mp.microsoft.com'; Port = 443; Why = 'download of the images for the VMs' }
    @{ Rule = '*.endpoint.security.microsoft.com'; Port = 443; Why = 'only with the Defender extension' }
)

# A question about one certificate of Microsoft, as Windows asks it (OCSP). The answer is a small file that begins with the byte 0x30.
$OcspAsk = 'MFEwTzBNMEswSTAJBgUrDgMCGgUABBQ50otx%2Fh0Ztl%2Bz8SiPI7wEWVxDlQQUTiJUIBiV5uNu5g%2F6%2BrkS7QYXjzkCEAUZZSZEml49Gjh0j13P68w%3D'

# The table as objects. Every address is taken apart into name, port and path here.
function Get-Address([string]$Maker) {
    $rows = @($AddressTable | ConvertFrom-Csv -Delimiter ';')
    $row = {
        param($Group, $Need, $Address, $Gateway)
        [pscustomobject]@{ Group = $Group; Need = $Need; Address = $Address; Rule = ''; Gateway = $Gateway; Expect = '' }
    }
    foreach ($v in @($VendorTable | ConvertFrom-Csv -Delimiter ';' | Where-Object { $_.Vendor -eq $Maker })) {
        $rows += & $row 'vendor' 'deploy' $v.Address 'no'
    }
    if ($KeyVault) { $rows += & $row 'own' 'deploy' "https://$KeyVault.vault.azure.net/" 'no' }
    if ($WitnessStorage) { $rows += & $row 'own' 'deploy' "https://$WitnessStorage.blob.core.windows.net/" 'yes' }
    if ($ArcGateway) { $rows = @(& $row 'own' 'register' "https://$(([uri]$ArcGateway).Host)/" 'no') + $rows }
    foreach ($row in $rows) {
        $row.Address = $row.Address.Replace('{ocsp}', $OcspAsk)
        $u = [uri]$row.Address
        [pscustomobject]@{ Group = $row.Group; Need = $row.Need; Name = $u.Host; Port = $u.Port; Tls = ($u.Scheme -eq 'https'); Path = $u.PathAndQuery
            Address = $row.Address; Rule = $(if ($row.Rule) { $row.Rule } else { $u.Host }); Gateway = ($row.Gateway -eq 'yes'); Expect = $row.Expect }
    }
}
#endregion

#region ONE ADDRESS, STEP BY STEP =====================================================================================
# The heart of the script. One address is tried as a program tries it, and the first step that fails is the answer:
#   name    the DNS servers turn the name into addresses
#   port    the firewall lets the connection through
#   proxy   the proxy opens the way (only with a proxy)
#   tls     both sides agree on the encryption, and the certificate is the genuine one
#   answer  the server answers the request
# This text runs in many threads at the same time. It takes nothing from outside and changes nothing.
$ProbeCode = {
    param([string]$Name, [int]$Port, [bool]$Tls, [string]$Path, [string]$Proxy, [int]$Seconds, [int]$AnswerSeconds)
    $r = @{ Name = $Name; Port = $Port; Step = 'name'; Code = ''; Error = ''; Ips = @(); Shut = @(); Ms = @{}; Proxy = $Proxy
        ProxyStatus = 0; Tls = ''; Trust = ''; ChainStatus = ''; Chain = @(); Status = 0; Headers = @{}; Body = ''; Clock = $null }
    $wait = $Seconds * 1000
    $latin = [System.Text.Encoding]::GetEncoding(28591)          # one character for every byte
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $open = New-Object System.Collections.ArrayList

    # Reads from the line until the head of the answer and a first piece of its body are here.
    function Read-Answer($Stream, [bool]$HeadOnly) {
        $data = New-Object System.IO.MemoryStream
        $piece = New-Object byte[] 8192
        while ($data.Length -lt 65536) {
            try { $n = $Stream.Read($piece, 0, $piece.Length) }
            catch { if ($latin.GetString($data.ToArray()).Contains("`r`n`r`n")) { break }; throw }     # the answer is here, only its end is not
            if ($n -le 0) { break }
            $data.Write($piece, 0, $n)
            $text = $latin.GetString($data.ToArray())
            $end = $text.IndexOf("`r`n`r`n")
            if ($end -ge 0 -and ($HeadOnly -or $text.Length -gt $end + 2048)) { break }
            if ($end -ge 0 -and $text -match '(?im)^Content-Length:\s*(\d+)' -and $text.Length -ge $end + 4 + [int]$Matches[1]) { break }
        }
        return $latin.GetString($data.ToArray())
    }
    function Send-Text($Stream, [string]$Text) {
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($Text)
        $Stream.Write($bytes, 0, $bytes.Length)
        $Stream.Flush()
    }

    try {
        # ---- the name. With a proxy, only the name of the proxy is looked up here: the proxy looks up the others itself.
        $goal = $Name; $goalPort = $Port
        if ($Proxy) { $goal = ([uri]$Proxy).Host; $goalPort = ([uri]$Proxy).Port }
        $ask = [System.Net.Dns]::GetHostAddressesAsync($goal)
        if (-not $ask.Wait($wait + 5000)) { throw (New-Object System.TimeoutException 'the DNS servers gave no answer in time') }
        $all = @($ask.Result)
        $use = @($all | Where-Object { "$($_.AddressFamily)" -eq 'InterNetwork' })
        if (-not $use.Count) { $use = $all }
        $r.Ips = @($all | ForEach-Object { "$_" })
        $r.Ms.name = $time.ElapsedMilliseconds

        # ---- the port. Up to four addresses of the name are tried at once, because a firewall may let only some of them through.
        $r.Step = 'port'; $time.Restart()
        $tries = @(foreach ($ip in @($use | Select-Object -First 4)) {
                $client = New-Object System.Net.Sockets.TcpClient($ip.AddressFamily)
                $null = $open.Add($client)
                @{ Ip = "$ip"; Client = $client; Task = $client.ConnectAsync($ip, $goalPort) }
            })
        while ($time.ElapsedMilliseconds -lt $wait) {
            $busy = @($tries | Where-Object { -not $_.Task.IsCompleted })
            $good = @($tries | Where-Object { "$($_.Task.Status)" -eq 'RanToCompletion' })
            if (-not $busy.Count) { break }
            if ($good.Count -and $time.ElapsedMilliseconds -gt 3000) { break }
            Start-Sleep -Milliseconds 20
        }
        $good = @($tries | Where-Object { "$($_.Task.Status)" -eq 'RanToCompletion' })
        $r.Shut = @($tries | Where-Object { "$($_.Task.Status)" -ne 'RanToCompletion' } | ForEach-Object { $_.Ip })
        if (-not $good.Count) {
            $bad = @($tries | Where-Object { $_.Task.IsFaulted })
            if ($bad.Count) { throw $bad[0].Task.Exception }
            throw (New-Object System.TimeoutException "no answer within $Seconds seconds")
        }
        $tcp = $good[0].Client
        $tcp.ReceiveTimeout = $wait; $tcp.SendTimeout = $wait
        $stream = $tcp.GetStream()
        $r.Ms.port = $time.ElapsedMilliseconds

        # ---- the proxy. For port 443 it is asked to open a way to the address (CONNECT).
        if ($Proxy -and $Tls) {
            $r.Step = 'proxy'; $time.Restart()
            Send-Text $stream "CONNECT ${Name}:$Port HTTP/1.1`r`nHost: ${Name}:$Port`r`nUser-Agent: AzLocalConnectivity/1.0`r`n`r`n"
            $text = Read-Answer $stream $true
            if ($text -match '^HTTP/\d\.\d (\d{3})') { $r.ProxyStatus = [int]$Matches[1] }
            $r.Ms.proxy = $time.ElapsedMilliseconds
            if ($r.ProxyStatus -ne 200) { throw "the proxy answered: $(($text -split "`r?`n")[0])" }
        }

        # ---- the encryption. Every certificate is taken, also a wrong one, so that the script can say whose it is.
        if ($Tls) {
            $r.Step = 'tls'; $time.Restart()
            $seen = @{ Trust = ''; Status = ''; Chain = @() }
            $look = {
                param($sender, $certificate, $chain, $errors)
                $seen.Trust = "$errors"
                $seen.Status = @($chain.ChainStatus | ForEach-Object { "$($_.Status)" }) -join ', '
                $seen.Chain = @($chain.ChainElements | ForEach-Object {
                        @{ Subject = $_.Certificate.Subject; Issuer = $_.Certificate.Issuer; Thumb = $_.Certificate.Thumbprint
                            From = $_.Certificate.NotBefore.ToUniversalTime(); To = $_.Certificate.NotAfter.ToUniversalTime() } })
                return $true
            }.GetNewClosure()
            $ssl = New-Object System.Net.Security.SslStream($stream, $false, [System.Net.Security.RemoteCertificateValidationCallback]$look)
            $null = $open.Add($ssl)
            try { $ssl.AuthenticateAsClient($Name, $null, [System.Security.Authentication.SslProtocols]::Tls12, $false) }
            finally { $r.Trust = $seen.Trust; $r.ChainStatus = $seen.Status; $r.Chain = $seen.Chain }
            $r.Tls = "$($ssl.SslProtocol)"
            $stream = $ssl
            $r.Ms.tls = $time.ElapsedMilliseconds
        }

        # ---- the answer.
        $r.Step = 'answer'; $time.Restart()
        $tcp.ReceiveTimeout = $AnswerSeconds * 1000
        $what = $Path
        if ($Proxy -and -not $Tls) { $what = "http://${Name}:$Port$Path" }
        Send-Text $stream "GET $what HTTP/1.1`r`nHost: $Name`r`nUser-Agent: AzLocalConnectivity/1.0`r`nAccept: */*`r`nConnection: close`r`n`r`n"
        $text = Read-Answer $stream $false
        $r.Ms.answer = $time.ElapsedMilliseconds
        if ($text -notmatch '^HTTP/\d\.\d (\d{3})') { throw 'the connection was closed without an answer' }
        $r.Status = [int]$Matches[1]
        $end = $text.IndexOf("`r`n`r`n"); if ($end -lt 0) { $end = $text.Length }
        foreach ($line in ($text.Substring(0, $end) -split "`r`n" | Select-Object -Skip 1)) {
            $cut = $line.IndexOf(':')
            if ($cut -gt 0) { $r.Headers[$line.Substring(0, $cut).Trim().ToLowerInvariant()] = $line.Substring($cut + 1).Trim() }
        }
        if ($text.Length -gt $end + 4) { $r.Body = $text.Substring($end + 4, [Math]::Min(2048, $text.Length - $end - 4)) }
        if ($r.Headers['date']) {
            $when = [DateTimeOffset]::MinValue
            $style = [Globalization.DateTimeStyles]::AssumeUniversal
            if ([DateTimeOffset]::TryParse($r.Headers['date'], [Globalization.CultureInfo]::InvariantCulture, $style, [ref]$when)) {
                $r.Clock = [Math]::Round(([DateTime]::UtcNow - $when.UtcDateTime).TotalSeconds)
            }
        }
        $r.Step = 'done'
    }
    catch {
        # The number of the error says more than its text, and it is the same in every language of Windows.
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        $r.Error = "$($e.Message)" -replace '\s+', ' '
        if ($e -is [System.Net.Sockets.SocketException]) { $r.Code = "$($e.SocketErrorCode)" }
        elseif ($e -is [System.ComponentModel.Win32Exception]) { $r.Code = 'Win32 0x{0:X8}' -f $e.NativeErrorCode }
        elseif ($e -is [System.TimeoutException]) { $r.Code = 'TimedOut' }
        else { $r.Code = $e.GetType().Name }
    }
    finally { foreach ($x in $open) { try { $x.Dispose() } catch { $null = $_ } } }
    return $r
}

# Tries many addresses at the same time, and those that failed once more. What fails twice is a fault and no accident.
function Invoke-Probe($List, [string]$Way = $script:Way) {
    $first = @(Invoke-ProbeRound $List $Way)
    $again = @(for ($i = 0; $i -lt $first.Count; $i++) {
            if (($first[$i].Step -ne 'done' -or $first[$i].Status -eq 503) -and -not @($List)[$i].Once) { $i }
        })
    if ($again.Count) {
        $second = @(Invoke-ProbeRound @($again | ForEach-Object { @($List)[$_] }) $Way)
        for ($n = 0; $n -lt $again.Count; $n++) { $first[$again[$n]] = $second[$n] }
    }
    return $first
}
function Invoke-ProbeRound($List, [string]$Way) {
    $pool = [runspacefactory]::CreateRunspacePool(1, 16)
    $pool.Open()
    try {
        $jobs = @(foreach ($a in @($List)) {
                $shell = [powershell]::Create()
                $shell.RunspacePool = $pool
                $null = $shell.AddScript($ProbeCode.ToString()).AddArgument($a.Name).AddArgument($a.Port).AddArgument($a.Tls).AddArgument($a.Path)
                $null = $shell.AddArgument($Way).AddArgument($TimeoutSeconds).AddArgument($(if ($a.Answer) { $a.Answer } else { 2 * $TimeoutSeconds }))
                @{ Shell = $shell; Run = $shell.BeginInvoke() }
            })
        foreach ($job in $jobs) { @($job.Shell.EndInvoke($job.Run))[-1]; $job.Shell.Dispose() }
    }
    finally { $pool.Close(); $pool.Dispose() }
}
#endregion

#region WHAT A RESULT MEANS ===========================================================================================
# The causes in the order in which they are solved: what comes first can be the reason for all that follows.
# Means = what is behind it.   Who = who can solve it.   Do = what to do or to ask for.
$Causes = [ordered]@{
    'node-net'     = @{ Title = 'The network settings of this node are not right'; Who = 'You, or the team for the switches'
        Means = 'A node needs an address, a gateway that answers, and only one way out. The registration and the deployment depend on it.'
        Do = 'Check the cable, the VLAN of the switch port, the address, the prefix length and the gateway. Only one network port may have a gateway.' }
    'node-wall'    = @{ Title = 'The firewall of Windows on this node blocks'; Who = 'You, or the team for the group policies'
        Means = 'The connection never leaves the node: a rule of Windows itself forbids it.'
        Do = 'Look at the outgoing rules: Get-NetFirewallRule -Direction Outbound -Action Block -Enabled True. ' +
            'Remove the rule, or move the node out of the group policy that sets it.' }
    'node-hosts'   = @{ Title = 'The hosts file of this node changes names'; Who = 'You'
        Means = 'An entry in the hosts file wins over DNS. An old address there leads to the wrong place.'
        Do = 'Take the lines out of C:\Windows\System32\drivers\etc\hosts.' }
    'dns-dead'     = @{ Title = 'A DNS server does not answer'; Who = 'The team for DNS or the firewall'
        Means = 'The registration wants an answer from every DNS server that is set on the node. One silent server is enough to stop it.'
        Do = 'Allow port 53 (UDP and TCP) from this node to the DNS server, or take the dead server out of the settings of the network port.' }
    'dns-name'     = @{ Title = 'DNS does not know names of Microsoft'; Who = 'The team for DNS'
        Means = 'The DNS server answers, but not with an address. It does not forward to the internet, or a DNS filter hides the name.'
        Do = 'Let the DNS servers resolve these names. After the change, run Clear-DnsClientCache on this node and test again.' }
    'dns-private'  = @{ Title = 'DNS gives a private or an empty address for a public name'; Who = 'The team for DNS or Azure'
        Means = 'Either a DNS filter leads the name nowhere, or a private endpoint is in use. Azure Local does not support an ' +
            'Azure Arc private link scope: the names of Azure Arc must have public addresses.'
        Do = 'Take the private DNS zones for Azure Arc away for this node (privatelink.his.arc.azure.com, ' +
            'privatelink.guestconfiguration.azure.com, privatelink.dp.kubernetesconfiguration.azure.com), or the names out of the DNS filter.' }
    'clock'        = @{ Title = 'The clock of this node is wrong'; Who = 'You'
        Means = 'Sign-ins and certificates hold for a certain time. With a wrong clock, Azure and the domain refuse them.'
        Do = 'Set a time server that this node reaches: w32tm /config /manualpeerlist:"<server>,0x8" ' +
            '/syncfromflags:manual /update, then w32tm /resync /force. Allow port 123 (UDP) to it.' }
    'node-tls'     = @{ Title = 'The encryption settings of this node do not fit Azure'; Who = 'You, or the team for the group policies'
        Means = 'Azure takes TLS 1.2 and newer with certain ciphers. A hardening of Windows has switched them off here.'
        Do = 'Switch TLS 1.2 on again, and the ciphers TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384 and ' +
            'TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256 (Enable-TlsCipherSuite -Name ...).' }
    'proxy-set'    = @{ Title = 'The proxy is not set in the same way everywhere'; Who = 'You'
        Means = 'Windows keeps the proxy in three places, and the registration needs the same value in all of them. Its bypass list must be right as well.'
        Do = 'Give the proxy to the registration itself, with -Proxy and -ProxyBypass of Invoke-AzStackHciArcInitialization: ' +
            'it sets all places. The bypass list has commas, no empty entry and no <local>.' }
    'proxy-down'   = @{ Title = 'The proxy does not answer'; Who = 'The team for the proxy'
        Means = 'Everything that goes to Azure goes through the proxy, so nothing works.'
        Do = 'Check the name and the port of the proxy, and allow this node to reach it.' }
    'proxy-signin' = @{ Title = 'The proxy asks for a sign-in'; Who = 'The team for the proxy'
        Means = 'Azure Local cannot sign in to a proxy.'
        Do = 'Let this node through the proxy without a sign-in, by its address.' }
    'proxy-refuse' = @{ Title = 'The proxy refuses addresses'; Who = 'The team for the proxy'
        Means = 'The proxy works, but it does not open the way to these names.'
        Do = 'Allow the names in the list for the network team on the proxy.' }
    'inspect'      = @{ Title = 'The encryption is opened on the way (TLS inspection)'; Who = 'The team for the firewall or the proxy'
        Means = 'A device between this node and Azure opens the encrypted connection and closes it again with a certificate of its own. ' +
            'Azure Local does not support this, and the registration stops.'
        Do = 'Switch the inspection off for the address of this node, or at least for all names in the list for the network team.' }
    'root'         = @{ Title = 'A root certificate is missing on this node'; Who = 'You, or the teams for the firewall and the group policies'
        Means = 'The certificate of the server is the genuine one, but this node cannot check it, so every sign-in and download is refused. ' +
            'Windows loads missing root certificates by itself from ctldl.windowsupdate.com (port 80).'
        Do = 'Allow http://ctldl.windowsupdate.com, and look for the group policy "Turn off Automatic Root Certificates Update": ' +
            'it must not be on. Then test again.' }
    'cert'         = @{ Title = 'The certificate does not belong to the address'; Who = 'The team for DNS or the firewall'
        Means = 'Another server answers under this name, or the certificate is not valid now.'
        Do = 'Look at the name in the certificate below: it shows who answers. Check DNS and the clock.' }
    'wall-drop'    = @{ Title = 'A firewall drops the connection'; Who = 'The team for the firewall'
        Means = 'The name is known, but nobody answers on the port: the packets vanish on the way.'
        Do = 'Allow the names in the list for the network team, from the address of this node.' }
    'wall-refuse'  = @{ Title = 'A firewall refuses the connection'; Who = 'The team for the firewall'
        Means = 'The connection is refused at once. A firewall on the way rejects it.'
        Do = 'Allow the names in the list for the network team, from the address of this node.' }
    'wall-name'    = @{ Title = 'The connection opens, but it is cut when the encryption starts'; Who = 'The team for the firewall'
        Means = 'The port is open, and the connection breaks as soon as the name of the server is sent. ' +
            'A firewall that filters by name or by application does this.'
        Do = 'Allow the names in the URL filter and in the application filter as well, not only the port. ' +
            'If all names fail here, let the team also check the packet size (MTU) on the way.' }
    'wall-part'    = @{ Title = 'Only some of the addresses behind a name are allowed'; Who = 'The team for the firewall'
        Means = 'The firewall works with fixed IP addresses. Azure changes them all the time, so the connection works today and fails tomorrow.'
        Do = 'Allow by name (FQDN), or by the service tags of Azure, not by single addresses.' }
    'blocked-page' = @{ Title = 'A page of a filter comes back instead of the answer'; Who = 'The team for the firewall or the proxy'
        Means = 'The connection works, but another device answers in place of Microsoft.'
        Do = 'Allow the names in the web filter.' }
    'no-answer'    = @{ Title = 'The connection opens, but no answer comes'; Who = 'The team for the firewall'
        Means = 'The encryption works, and the request is lost after it. Often a device on the way checks the content.'
        Do = 'Take the names out of the content check, and test again.' }
    'server'       = @{ Title = 'The service of Microsoft itself is not available'; Who = 'Nobody here: wait'
        Means = 'The way is open, but the server says that it cannot serve now. The registration does not take this answer (503).'
        Do = 'Test again in ten minutes. If it stays, look at https://azure.status.microsoft.' }
    'tool'         = @{ Title = 'This test did not finish'; Who = 'The makers of this script'
        Means = 'A part of the script broke, so its result is missing. This says nothing about your network.'
        Do = 'Send the folder of this run to the person who gave you the script.' }
    'lan'          = @{ Title = 'A server in your own network does not answer'; Who = 'The team for the internal firewall'
        Means = 'The registration does not need it, but the deployment or the move of the VMs does.'
        Do = 'Allow the ports that are named below between the two addresses.' }
    'arc'          = @{ Title = 'The registration or the Arc agent reports an error'; Who = 'You'
        Means = 'These are the words of Microsoft''s own programs on this node. They can be older than your last repair: look at the time.'
        Do = 'Solve the other points first, when there are some. Then start the registration again.' }
}

# Root certificates that the addresses of this list really use. A root certificate that Windows got from Microsoft''s own
# list (store AuthRoot) counts as public as well. Every other one belongs to a company, so somebody opened the encryption.
$PublicRoots = @(
    'DF3C24F9BFD666761B268073FE06D1CC8D4F82A4', '7E04DE896A3E666D00E687D33FFAD93BE83D349E'   # DigiCert Global Root G2, G3
    'A8985D3A65E5E5C4B2D7D66D40C6DD2FB19C5436', '5FB7EE0633E259DBAD0C4C9AE6D38F1A61C7DC25'   # DigiCert Global Root CA, High Assurance EV
    '8F43288AD272F3103B6FB1428485EA3014C0BCFE', '06F1AA330B927B753A40E68CDF22E34BCBEF3352'   # Microsoft Root 2011, ECC Product Root 2018
    '73A5E64A3BFF8316FF0EDCCC618A906E4EAE4D74', '999A64C37FF47D9FAB95F14769891460EEC4C3C5'   # Microsoft RSA Root 2017, ECC Root 2017
    'D69B561148F01C77C54578C10926DF5B856976AD', '8094640EB5A7A1CA119C1FDDD59F810263A7FBD1'   # GlobalSign R3, R6
    'B1BC968BD4F49D622AA89A81F2150152A41D829C', '925A8F8D2C6D04E0665F596AFF22D863E8256F3F'   # GlobalSign Root CA, Starfield Services G2
    '2B8F1B57330DBBA2D07A6C51F70EE90DDAB9AD8E', 'CABD2A79A1076A31F21D253635CB039D4329A5E8'   # USERTrust RSA, ISRG Root X1
)
$KnownIssuers = 'O="?(DigiCert Inc|Microsoft Corporation|GlobalSign|Starfield Technologies)'

# Who made the certificate? public = a public authority, missing = a public one that this node does not know, private = somebody else.
function Get-CertificateKind($Probe) {
    if (-not $Probe.Chain.Count) { return 'none' }
    $top = $Probe.Chain[-1]
    if ($top.Thumb -in $PublicRoots) { if ($Probe.ChainStatus -match 'UntrustedRoot') { return 'missing' }; return 'public' }
    if (Test-Path "Cert:\LocalMachine\AuthRoot\$($top.Thumb)") { return 'public' }
    if ($Probe.ChainStatus -match 'PartialChain' -and $top.Issuer -match $KnownIssuers) { return 'missing' }
    return 'private'
}

# The short name in a certificate: CN and O without the rest.
function Get-ShortName([string]$Subject) {
    return (@([regex]::Matches($Subject, '(?:^|, )(?:CN|O)=("[^"]+"|[^,]+)') | ForEach-Object { $_.Value.Trim(', ') }) -join ', ')
}

# What came back for one address, as state, cause and text.
function Get-Verdict($Address, $Probe) {
    $hit = { param($State, $Cause, $Text) @{ State = $State; Cause = $Cause; Text = $Text } }
    switch ($Probe.Step) {
        'name' { return (Get-NameVerdict $Probe $hit) }
        'port' { return (Get-PortVerdict $Probe $hit) }
        'proxy' { return (Get-ProxyVerdict $Probe $hit) }
        'tls' { return (Get-TlsVerdict $Probe $hit) }
    }
    if ($Probe.Chain.Count) {
        $first = $Probe.Chain[0]
        switch (Get-CertificateKind $Probe) {
            'private' {
                $by = "the certificate was made by $(Get-ShortName $first.Issuer), not by a public authority"
                if ($Probe.Body -match $FilterMakers) { return (& $hit 'FAIL' 'blocked-page' "a filter answered ('$($Matches[0])'): $by") }
                return (& $hit 'FAIL' 'inspect' $by)
            }
            'missing' { return (& $hit 'FAIL' 'root' "this node does not know the root certificate $(Get-ShortName $Probe.Chain[-1].Issuer)") }
        }
        if ($Probe.Trust -match 'NameMismatch') { return (& $hit 'FAIL' 'cert' "the certificate belongs to $(Get-ShortName $first.Subject)") }
        if ($Probe.ChainStatus -match 'NotTimeValid') {
            return (& $hit 'FAIL' 'cert' "the certificate is valid from $($first.From.ToString('u')) to $($first.To.ToString('u'))")
        }
    }
    # A relay of Azure waits for its own protocol. When it closes after a web request, the way is open all the same.
    if ($Probe.Step -eq 'answer' -and $Address.Name -like '*.servicebus.windows.net') { return (& $hit 'OK' '' 'the encrypted connection works') }
    if ($Probe.Step -eq 'answer') { return (& $hit 'FAIL' 'no-answer' "connected, but no answer: $($Probe.Error)") }
    return (Get-AnswerVerdict $Address $Probe $hit)
}
function Get-NameVerdict($Probe, $hit) {
    if ($Probe.Proxy) { return (& $hit 'FAIL' 'proxy-down' "the name of the proxy is not known: $($Probe.Error)") }
    if ($Probe.Code -eq 'TimedOut' -or $Probe.Code -eq 'TryAgain') { return (& $hit 'FAIL' 'dns-dead' 'DNS gave no answer') }
    return (& $hit 'FAIL' 'dns-name' 'DNS does not know this name')
}
function Get-PortVerdict($Probe, $hit) {
    $ips = @($Probe.Ips | Select-Object -First 4) -join ', '
    if ($Probe.Proxy) { return (& $hit 'FAIL' 'proxy-down' "the proxy $($Probe.Proxy) does not answer ($($Probe.Code))") }
    if (@($Probe.Ips | Where-Object { -not (Test-PrivateIp $_) }).Count -eq 0) { return (& $hit 'FAIL' 'dns-private' "DNS gives the address $ips") }
    if ($Probe.Code -eq 'AccessDenied') { return (& $hit 'FAIL' 'node-wall' "the firewall of Windows on this node blocks it ($ips)") }
    if ($Probe.Code -in 'NetworkUnreachable', 'HostUnreachable', 'NetworkDown') { return (& $hit 'FAIL' 'node-net' "there is no way to $ips ($($Probe.Code))") }
    if ($Probe.Code -in 'ConnectionRefused', 'ConnectionReset') { return (& $hit 'FAIL' 'wall-refuse' "refused at once ($ips)") }
    return (& $hit 'FAIL' 'wall-drop' "nobody answers on port $($Probe.Port) ($ips)")
}
function Get-ProxyVerdict($Probe, $hit) {
    if ($Probe.ProxyStatus -eq 407) { return (& $hit 'FAIL' 'proxy-signin' 'the proxy asks for a sign-in (407)') }
    if ($Probe.ProxyStatus -in 502, 503, 504) { return (& $hit 'FAIL' 'proxy-refuse' "the proxy cannot reach it ($($Probe.ProxyStatus))") }
    if ($Probe.ProxyStatus) { return (& $hit 'FAIL' 'proxy-refuse' "the proxy refuses it ($($Probe.ProxyStatus))") }
    return (& $hit 'FAIL' 'proxy-refuse' "the proxy closed the connection ($($Probe.Code))")
}
function Get-TlsVerdict($Probe, $hit) {
    # 0x80090331: no common algorithm. 0x80090302 and 0x8009030E: this node cannot do TLS 1.2 at all.
    if ($Probe.Code -match '80090331|80090302|8009030E') { return (& $hit 'FAIL' 'node-tls' "no common encryption ($($Probe.Code))") }
    if ($Probe.Chain.Count -and (Get-CertificateKind $Probe) -eq 'private') {
        return (& $hit 'FAIL' 'inspect' "the certificate was made by $(Get-ShortName $Probe.Chain[0].Issuer), not by a public authority")
    }
    $how = switch -Regex ($Probe.Code) { 'Reset|Aborted' { 'reset' } 'IOException' { 'closed' } 'TimedOut' { 'no answer came' } default { $_ } }
    return (& $hit 'FAIL' 'wall-name' "connected, and then cut when the encryption started ($how)")
}
# The makers of filters, and the words of a page that blocks. A genuine page of Microsoft can hold such words too, but no such maker.
$FilterMakers = 'FortiGuard|FortiGate|Zscaler|Palo Alto|Blue ?Coat|Symantec Web|Cisco Umbrella|Netskope|Forcepoint|Websense|Sophos|WatchGuard|' +
    'Barracuda|SonicWall|Check ?Point|UserCheck|Untangle|Smoothwall'
$FilterWords = "$FilterMakers|" + 'web page (is )?blocked|access (has been )?denied|has been blocked|blocked by|url filter'
function Get-AnswerVerdict($Address, $Probe, $hit) {
    $s = $Probe.Status
    if (-not $Address.Tls -and $s -eq 407) { return (& $hit 'FAIL' 'proxy-signin' 'the proxy asks for a sign-in (407)') }
    $right = switch ($Address.Expect) {
        '' { $true }
        'registry' { "$($Probe.Headers['docker-distribution-api-version'])" -match 'registry/2' }
        'der' { $Probe.Body.Length -gt 0 -and [int]$Probe.Body[0] -eq 0x30 }
        'cab' { $Probe.Body.StartsWith('MSCF') }
        default { $Probe.Body -match [regex]::Escape($Address.Expect) }
    }
    $filter = $Probe.Body -match $FilterWords -and $s -in 200, 302, 403, 451, 503
    if ($filter -and (-not $right -or -not $Address.Tls)) { return (& $hit 'FAIL' 'blocked-page' "a filter answered ($s): '$($Matches[0])'") }
    if ($s -eq 503 -and ($right -or $Address.Tls)) {
        return (& $hit $(if ($Address.Need -eq 'register') { 'FAIL' } else { 'NOTE' }) 'server' 'the server says: not available now (503)')
    }
    if (-not $right) {
        if ($s -ge 500 -and $Address.Tls) { return (& $hit 'NOTE' 'server' "the server has a fault of its own ($s)") }
        return (& $hit 'FAIL' 'blocked-page' "an answer came ($s), but not the one of Microsoft")
    }
    if ($Probe.Shut.Count) {
        return (& $hit 'NOTE' 'wall-part' "it works, but $($Probe.Shut -join ', ') of the addresses $($Probe.Ips -join ', ') did not answer")
    }
    return (& $hit 'OK' '' "answers ($s)")
}
#endregion

#region PART 1: THIS NODE =============================================================================================
# Purpose: is the node itself in order? Without an address, a gateway and one way out, every other test fails.
function Invoke-Part1 {
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Write-Say "$env:COMPUTERNAME, $($os.ProductName) $($os.DisplayVersion), build $($os.CurrentBuild).$($os.UBR), PowerShell $($PSVersionTable.PSVersion)"
    if (-not $script:IsAdmin) { Add-Note 'Not started as Administrator. The tests run, but some settings of the node stay unread.' }
    $ports = @(Get-NetAdapter @Quiet | Where-Object { "$($_.Status)" -eq 'Up' } | Sort-Object Name)
    $ways = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 @Quiet | Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric })
    foreach ($p in $ports) {
        $ip = @(Get-NetIPAddress -InterfaceIndex $p.ifIndex -AddressFamily IPv4 @Quiet)
        $dns = @(Get-DnsClientServerAddress -InterfaceIndex $p.ifIndex -AddressFamily IPv4 @Quiet | ForEach-Object { $_.ServerAddresses })
        $vlan = "$(@(Get-NetAdapterAdvancedProperty -Name $p.Name -RegistryKeyword 'VLANID' @Quiet | ForEach-Object { $_.RegistryValue }) -join '')"
        $gate = @($ways | Where-Object { $_.ifIndex -eq $p.ifIndex } | ForEach-Object { $_.NextHop })
        $text = "$($p.Name): "
        $text += if ($ip.Count) { @($ip | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join ' ' } else { 'no address' }
        if ($gate.Count) { $text += ", gateway $($gate -join ' ')" }
        if ($dns.Count) { $text += ", DNS $($dns -join ' ')" }
        if ($vlan -and $vlan -ne '0') { $text += ", VLAN $vlan" }
        Write-Say "$text, $($p.LinkSpeed)"
    }
    Test-WayOut $ways
    Test-OwnWall
    Test-HostsFile
}

# One gateway, on one network port, and it answers.
function Test-WayOut($Ways) {
    $nets = @($Ways | ForEach-Object { $_.ifIndex } | Select-Object -Unique)
    if (-not $Ways.Count) { Add-Fail 'No network port has a gateway. This node cannot leave its own network.' 'node-net'; return }
    if ($nets.Count -gt 1) {
        Add-Fail "$($nets.Count) network ports have a gateway. The answers can come back on the wrong port, and Azure Local allows only one." 'node-net'
    }
    $main = $Ways[0]
    $gate = $main.NextHop
    $mine = @(Get-NetIPAddress -InterfaceIndex $main.ifIndex -AddressFamily IPv4 @Quiet | ForEach-Object { $_.IPAddress })
    $script:From = @($mine | Where-Object { $_ -notlike '169.254.*' })[0]
    if (-not $script:From) { Add-Fail "The network port with the gateway has no address of its own ($($main.InterfaceAlias))." 'node-net'; return }
    if ($gate -eq '0.0.0.0') { Add-Ok "This node goes out from $script:From through $($main.InterfaceAlias)."; return }
    $ping = Send-Ping $gate 32
    $known = @(Get-NetNeighbor -InterfaceIndex $main.ifIndex -IPAddress $gate @Quiet | Where-Object { "$($_.State)" -notin 'Unreachable', 'Incomplete' })
    if ($ping) {
        Add-Ok "The gateway $gate answers. This node goes out from $script:From."
        if (-not (Send-Ping $gate 1472)) {
            Add-Note 'The gateway answers small packets, but none of the full size (1500 bytes). Look at the MTU of this network.'
        }
    }
    elseif ($known.Count) { Add-Note "The gateway $gate is there, but it does not answer a ping. Microsoft asks for ICMP from the nodes to their gateway." }
    else { Add-Fail "The gateway $gate does not answer at all. This node uses the address $script:From." 'node-net' }
}
function Send-Ping([string]$Target, [int]$Size) {
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($i in 1..2) {
            $back = $ping.Send($Target, 1500, (New-Object byte[] $Size), (New-Object System.Net.NetworkInformation.PingOptions 64, $true))
            if ("$($back.Status)" -eq 'Success') { return $true }
        }
        return $false
    }
    catch { return $false }
    finally { $ping.Dispose() }
}

# The firewall of Windows itself: does it forbid outgoing connections?
function Test-OwnWall {
    $shut = @(Get-NetFirewallProfile -PolicyStore ActiveStore @Quiet |
            Where-Object { "$($_.Enabled)" -eq 'True' -and "$($_.DefaultOutboundAction)" -eq 'Block' } | ForEach-Object { $_.Name })
    if ($shut.Count) {
        Add-Fail "The firewall of Windows blocks everything that goes out and has no rule of its own (profile $($shut -join ', '))." 'node-wall'
    }
    $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Direction Outbound -Action Block -Enabled True @Quiet)
    if ($rules.Count) {
        $some = @($rules | Select-Object -First 5 | ForEach-Object { $_.DisplayName }) -join '; '
        Add-Note "Rules of the Windows firewall that block outgoing connections: $($rules.Count), such as $some" 'node-wall'
    }
    if (-not $shut.Count -and -not $rules.Count) { Add-Ok 'The firewall of Windows blocks nothing that goes out.' }
}

# The hosts file wins over DNS. An old entry for a name of Microsoft leads to a wrong server.
function Test-HostsFile {
    $file = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
    $lines = @(Get-Content $file @Quiet | ForEach-Object { ($_ -replace '#.*', '').Trim() } | Where-Object { $_ })
    $bad = @($lines | Where-Object { $_ -match 'microsoft|azure|windows|digicert|globalsign|msft|visualstudio' })
    if ($bad.Count) { Add-Fail "The hosts file has $($bad.Count) entries for names of Microsoft: $(@($bad | Select-Object -First 3) -join '; ')" 'node-hosts' }
    elseif ($lines.Count) { Add-Note "The hosts file has $($lines.Count) entries, none for a name of Microsoft." }
    else { Add-Ok 'The hosts file is empty.' }
}
#endregion

#region PART 2: NAMES (DNS) ===========================================================================================
# Purpose: every DNS server that is set on the node must answer, and give public addresses for the names of Azure. The
# registration checks every server, also the second and the third one that nobody notices in daily work.
$DnsNames = 'login.microsoftonline.com', 'management.azure.com', 'gbl.his.arc.azure.com', 'eastus-gas.guestconfiguration.azure.com',
    'hciarcvmscontainerregistry.azurecr.io'
function Invoke-Part2 {
    $up = @(Get-NetAdapter @Quiet | Where-Object { $_.Status -eq 'Up' } | ForEach-Object { $_.ifIndex })
    $servers = @(Get-DnsClientServerAddress -AddressFamily IPv4 @Quiet | Where-Object { -not $up.Count -or $_.InterfaceIndex -in $up } |
            ForEach-Object { $_.ServerAddresses } | Where-Object { $_ } | Select-Object -Unique)
    if (-not $servers.Count) { Add-Fail 'No DNS server is set on this node.' 'dns-dead'; return }
    if ($script:Way) { Write-Say 'With a proxy, the proxy looks up the names of Azure. The DNS servers matter for the proxy and for your domain.' }
    foreach ($server in $servers) { Test-DnsServer $server }
    if (-not $script:Way) { Test-ArcNames }
}

# Asks one server for five names of Azure.
function Test-DnsServer([string]$Server) {
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $none = New-Object System.Collections.ArrayList
    $dead = 0
    foreach ($name in $DnsNames) {
        try {
            $got = @(Resolve-DnsName -Name $name -Type A -Server $Server -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop | Where-Object { $_.IPAddress })
            if (-not $got.Count) { $null = $none.Add($name) }
        }
        catch {
            # 9003 = the server says that the name does not exist. 1460 and the like = no answer.
            if ("$($_.Exception.NativeErrorCode)" -in '9003', '9501', '9002', '9005') { $null = $none.Add($name) } else { $dead++; if ($dead -ge 2) { break } }
        }
    }
    $ms = [Math]::Round($time.ElapsedMilliseconds / $DnsNames.Count)
    $tcp = Test-Port $Server 53
    if ($dead -ge 2) {
        $text = "The DNS server $Server gives no answer."
        if ($script:Way) { Add-Note $text 'dns-dead' $Server } else { Add-Fail $text 'dns-dead' $Server }
        return
    }
    if ($none.Count) {
        $text = "The DNS server $Server does not know $($none.Count) of $($DnsNames.Count) names: $($none -join ', ')"
        if ($script:Way) { Add-Note $text } else { Add-Fail $text 'dns-name' $Server }
        return
    }
    Add-Ok "The DNS server $Server knows all $($DnsNames.Count) names (about $ms ms each)."
    if ($tcp -ne 'open') { Add-Note "The DNS server $Server answers on UDP, but not on TCP port 53. Long answers need TCP." }
}

# The names of Azure Arc must lead to public addresses: Azure Local does not support an Azure Arc private link scope.
function Test-ArcNames {
    $names = 'gbl.his.arc.azure.com', 'eastus-gas.guestconfiguration.azure.com', 'eastus.dp.kubernetesconfiguration.azure.com'
    $known = 0
    $inside = @(foreach ($name in $names) {
            $ip = @(Resolve-DnsName -Name $name -Type A -DnsOnly @Quiet | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
            if ($ip.Count) { $known++ }
            if (@($ip | Where-Object { Test-PrivateIp $_ }).Count) { "$name = $($ip -join ', ')" }
        })
    if ($inside.Count) { Add-Fail "Names of Azure Arc lead to private addresses: $($inside -join '; ')" 'dns-private' }
    elseif ($known -eq $names.Count) { Add-Ok 'The names of Azure Arc lead to public addresses.' }
    else { Write-Say "Only $known of $($names.Count) names of Azure Arc gave an address, so it is not known whether they lead to public ones." }
}
#endregion

#region PART 3: CLOCK =================================================================================================
# Purpose: a sign-in at Azure and at the domain is refused when the clock is wrong. Five minutes are the limit.
function Invoke-Part3 {
    $source = 'only an administrator can read it'
    if ($script:IsAdmin) { $source = ("$(& w32tm.exe /query /source)" -replace '\s+', ' ').Trim() }
    Write-Say "This node says: $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss')) UTC. Its time source: $source"
    $ntp = Get-NtpOffset 'time.windows.com'
    if ($null -ne $ntp) { Write-Clock $ntp 'time.windows.com' }
    else {
        $web = @(Invoke-Probe @([pscustomobject]@{ Name = 'www.msftconnecttest.com'; Port = 80; Tls = $false; Path = '/connecttest.txt' }))[0]
        if ($null -ne $web.Clock) { Write-Clock $web.Clock 'a web server of Microsoft' }
        Add-Note ('time.windows.com does not answer on port 123 (UDP). That is fine when your nodes use a time server of your own. ' +
            'Then enter it in the deployment: the resource bridge needs it too.')
        if ($null -eq $web.Clock) { Add-Note 'No clock outside could be asked, so the time of this node is not checked.' }
    }
    if ($source -match 'Local CMOS|Free-running|0x80070426') { Add-Note 'No time server is in use on this node. Its clock will drift.' 'clock' }
}
function Write-Clock([double]$Offset, [string]$Who) {
    $off = [Math]::Abs($Offset)
    $text = if ($off -lt 2) { "The clock of this node is right. It was compared with $Who." }
    else { "The clock of this node and $Who differ by $([Math]::Round($off)) seconds." }
    if ($off -gt 240) { Add-Fail $text 'clock' } elseif ($off -gt 30) { Add-Note $text 'clock' } else { Add-Ok $text }
}

# Asks a time server (NTP, UDP port 123) and gives the difference in seconds, or nothing when it does not answer.
function Get-NtpOffset([string]$Server, [int]$Port = 123) {
    foreach ($i in 1..2) {
        $sent = [DateTime]::UtcNow
        $got = Read-Ntp $Server $Port
        $back = [DateTime]::UtcNow
        if (-not $got -or $got.Length -lt 48) { continue }
        # Bytes 40 to 47: when the server answered, in seconds since 1900 and parts of a second
        $whole = ([uint64]$got[40] * 16777216) + ([uint64]$got[41] * 65536) + ([uint64]$got[42] * 256) + $got[43]
        $rest = (([uint64]$got[44] * 16777216) + ([uint64]$got[45] * 65536)) / 4294967296
        if ($whole -eq 0) { continue }
        $their = (New-Object DateTime 1900, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)).AddSeconds($whole + $rest)
        return ($sent.AddTicks([long](($back - $sent).Ticks / 2)) - $their).TotalSeconds
    }
    return $null
}
function Read-Ntp([string]$Server, [int]$Port) {
    $udp = New-Object System.Net.Sockets.UdpClient
    $ask = New-Object byte[] 48
    $ask[0] = 0x23                                         # version 4, client
    try {
        $udp.Client.ReceiveTimeout = 3000
        $udp.Connect($Server, $Port)
        $null = $udp.Send($ask, 48)
        $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        return $udp.Receive([ref]$from)
    }
    catch { return $null }                                 # only the network can fail in here: no answer
    finally { $udp.Dispose() }
}
#endregion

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

#region THE RESULT ====================================================================================================
# What is wrong, in the order in which it is solved, and what to ask for. Then the files.
function Get-Problem {
    $n = 0
    foreach ($key in $Causes.Keys) {
        $mine = @($Findings | Where-Object { $_.Cause -eq $key })
        if (-not $mine.Count) { continue }
        $n++
        $c = $Causes[$key]
        $do = $c.Do
        if ($key -eq 'arc' -and $script:Connected) {
            $do = 'This node is connected to Azure, so the registration itself is done. When the same error comes again, open a case with Microsoft.'
        }
        [pscustomobject]@{ No = $n; Key = $key; Hard = [bool]@($mine | Where-Object { $_.State -eq 'FAIL' }).Count
            Title = $c.Title; Means = $c.Means; Who = $c.Who; Do = $do; Lines = @($mine | ForEach-Object { $_.Text } | Select-Object -Unique) }
    }
}

# The rules for the network team: every name that failed on the way, each rule once.
$WallCauses = 'wall-drop', 'wall-refuse', 'wall-name', 'wall-part', 'blocked-page', 'no-answer', 'inspect', 'proxy-refuse', 'dns-name'
$NeedShort = [ordered]@{ register = 'registration'; note = 'registration (only a warning)'; deploy = 'deployment'; later = 'running cluster' }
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
    if (@($Rules | Where-Object { $_.Seen -match 'DNS' }).Count) { 'Some of the names are not known in DNS. The DNS servers of the node must resolve them.' }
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
    Set-Content -LiteralPath (Join-Path $Place 'Connectivity-Report.html') -Value (Get-Page $Problems $Rules $rows) -Encoding UTF8
}
function Save-Table($Rows, [string]$File) { Set-Content -LiteralPath $File -Value @($Rows | ConvertTo-Csv @NoType) -Encoding UTF8 }
$NoType = @{}
if ($PSVersionTable.PSVersion.Major -lt 6) { $NoType.NoTypeInformation = $true }    # PowerShell 7 leaves the type line away by itself

# The report as one web page. Every text goes through Get-Safe, so that nothing in it can act as HTML.
function Get-Safe([string]$Text) { return [System.Net.WebUtility]::HtmlEncode($Text) }
$ColumnText = @{ NeededFor = 'Needed for'; Seen = 'What was seen'; What = 'What was seen'; To = 'Allow'; Tls = 'TLS'; Certificate = 'Certificate made by' }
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
    $found = @($Findings | Where-Object { $_.Part -notin 5, 6 -or -not $_.Item } | Select-Object @{ n = 'Result'; e = { $_.State } }, Part, Text)
    $page += '<h2>What the parts found</h2>', (Get-Table $found @('Result', 'Part', 'Text'))
    if ($Rows.Count) {
        $bad = @($Rows | Where-Object { $_.Result -eq 'FAIL' }).Count
        $sorted = @($Rows | Sort-Object { @('FAIL', 'NOTE', 'OK').IndexOf($_.Result) }, Group, Name)
        $page += "<h2>All $($Rows.Count) addresses, $bad blocked</h2>"
        $page += Get-Table $sorted @('Result', 'Name', 'Port', 'What', 'NeededFor', 'Addresses', 'Tls', 'Certificate')
    }
    $page += '<p class="small">Made by Test-AzLocalConnectivity.ps1 1.0.0. This page holds names and addresses of your network, and lines from the log ' +
        'of the Arc agent. Screen.log also holds the name of your account. Read them before you send them to somebody.</p></body></html>'
    return ($page -join "`n")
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

#region START =========================================================================================================
$PartText = @{
    1 = 'This node', 'Has the node an address and a gateway that answers, and does it block anything itself?'
    2 = 'Names (DNS)', 'Does every DNS server of this node answer, and are the answers right?'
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
    if ($script:Way -and $script:Way -notmatch '^http://[^/:]+:\d+/?$') {
        Write-Marked 'STOP  ' "-Proxy must look like http://proxy.contoso.com:8080. Azure Local takes no proxy with https:// and none with a password." Red
        return 2
    }
    if (-not $Chosen.Count -or @($Chosen | Where-Object { "$_" -notmatch '^[1-8]$' }).Count) {
        Write-Marked 'STOP  ' '-Part takes numbers from 1 to 8, such as -Part 5 or -Part 2,5.' Red
        return 2
    }
    if ($ArcGateway -and $ArcGateway -notmatch '^https://') { $script:ArcGateway = "https://$ArcGateway" }
    $place = Join-Path $Folder "$env:COMPUTERNAME-$([DateTime]::Now.ToString('yyyyMMdd-HHmmss'))"
    try { $null = New-Item -ItemType Directory -Path $place -Force } catch { $null = $_ }
    if (-not (Test-Path -LiteralPath $place -PathType Container)) {
        Write-Marked 'STOP  ' "The folder for the report cannot be made: $place. Give another one with -Folder." Red
        return 2
    }
    try { $null = Start-Transcript -Path (Join-Path $place 'Screen.log') } catch { $null = $_ }
    try {
        Write-Head "Test-AzLocalConnectivity 1.0.0: $env:COMPUTERNAME, region East US"
        Write-Say 'This test changes nothing on the node.'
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
