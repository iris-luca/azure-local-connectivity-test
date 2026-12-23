#Requires -Version 5.1
<#
  Test-AzLocalConnectivity.ps1                                                   version 1.1.0, 23 December 2026

  WHAT IT IS FOR
  A node of Azure Local cannot be registered with Azure Arc, or its deployment stops, and the message says that a
  connection fails. This script tests every connection that the node needs in the region East US. It says which one fails,
  at which step it fails, what that means and who can solve it. It also writes the list of rules for the network team.

  IT CHANGES NOTHING. It installs nothing, sets nothing and sends nothing to us. It writes one folder with its report.
  Only when you start it with -Fix, it can change the DNS settings of this node. Then it asks before each change.

  HOW TO START (on the node, in PowerShell as Administrator)
      powershell -ExecutionPolicy Bypass -File C:\AzLocal\Test-AzLocalConnectivity.ps1
  It takes one to three minutes. After a repair, start it again in the same way. Run it on EVERY node: one node with another
  DNS server is enough to stop the validation of the cluster.

  THE PARTS. Without -Part, all of them run.
      1  This node          network ports, address, gateway, the firewall of Windows, the hosts file
      2  Names (DNS)        about 90 names on every DNS server: which one fails, at which place of its way, and why?
      3  Clock              a wrong clock breaks every sign-in
      4  Proxy and TLS      is a proxy set, everywhere the same, and does it answer? Is TLS 1.2 on?
      5  Azure              about 75 addresses: name, port, proxy, encryption, certificate, answer
      6  Registry           a real download from the container registry of Microsoft, as the deployment does it
      7  Local network      domain controllers and other nodes (with -Domain and -OtherNode)
      8  Azure Arc          what the registration itself wrote on this node, and the check of the Arc agent
  One part alone:     ... -Part 5            Two parts:     ... -Part 2,5

  WHEN NAMES FAIL (DNS). Part 2 writes three files: DNS-Names.txt is the whole list of what must be looked up, DNS-Names.csv
  holds the answer of every DNS server, and DNS-To-Ask-For.txt is a text for your DNS team, with the reason and the repair.
      -Part 2                                      only this test: about one minute
      -Part 2 -DnsServer 10.0.0.1,10.0.0.2         test these DNS servers, from any Windows PC, or on the DNS server itself
      -Part 2 -WatchMinutes 60                     look up all names twice a minute, and show only what changes
      -Part 2 -Fix                                 repair the DNS settings of this node; it asks before each change
      -ClusterName <name>                          the name of the new cluster: is there an old DNS entry in the way?
      -ExtraName updates.contoso.com               look up names of your own as well
      -NoPublicDns                                 do not compare with public DNS. Without this, 1.1.1.1 and 8.8.8.8 are asked,
                                                   only for names of Azure that fail, never for your domain

  IF YOU USE ONE OF THESE, NAME IT
      -Proxy http://proxy.contoso.com:8080         test through this proxy, also when it is not set on the node yet
      -ArcGateway https://<id>.gw.arc.azure.com    you register through an Azure Arc gateway
      -KeyVault <name>  -WitnessStorage <name>     the key vault and the storage account of your deployment
      -Domain contoso.com                          test the domain too: its DNS entries and its domain controllers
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
    [string[]]$DnsServer = @(),                    # addresses of DNS servers; empty = those that are set on this computer
    [string]$ClusterName = '',                     # the name that the new cluster gets
    [string[]]$ExtraName = @(),                    # more names to look up, such as updates.contoso.com
    [ValidateRange(0, 1440)][int]$WatchMinutes = 0,  # part 2 goes on for so many minutes and shows what changes
    [switch]$Fix,                                  # part 2 repairs the DNS settings of this node; it asks before each change
    [switch]$NoPublicDns,                          # part 2 does not compare with public DNS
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
$Unknown = "$(@($args)[0])"                        # a parameter that this script does not have: PowerShell itself says nothing
# Started with "powershell -File", a list such as 2,5 arrives as one text. So every list is taken apart here. With a space after the
# comma, the rest of the list lands in another parameter: the comma at the end of a part gives that away.
$Loose = @(@($Part) + $OtherNode + $DnsServer + $ExtraName + $Proxy | Where-Object { "$_" -match '^\s*,|,\s*$' }).Count
$OtherNode = @($OtherNode -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Chosen = @($Part -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)
$DnsServer = @($DnsServer -split '[,; ]+' | Where-Object { $_ } | Select-Object -Unique)
$ExtraName = @($ExtraName -split '[,; ]+' | Where-Object { $_ } | ForEach-Object { ($_ -replace '^\w+://' -split '[/:]')[0].TrimEnd('.').ToLowerInvariant() })
$ClusterName = ($ClusterName.Trim() -split '\.')[0]
$Domain = $Domain.Trim().Trim('.')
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
function Get-Many([int]$Count, [string]$Word) { return "$Count $Word$(if ($Count -ne 1) { 's' })" }
function Get-Some([string[]]$List, [int]$Show = 4) {
    return "$(@($List | Select-Object -First $Show) -join ', ')$(if ($List.Count -gt $Show) { ' and more' })"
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
    'dns-set'      = @{ Title = 'The DNS settings of this node are not right'; Who = 'You'
        Means = 'Every node needs the same DNS servers, on the network port with the gateway. Each of them must know your domain and the internet.'
        Do = 'Put them right before the deployment. Microsoft does not support a change of the DNS servers after it. -Fix helps on this node.' }
    'dns-dead'     = @{ Title = 'A DNS server does not answer'; Who = 'The team for DNS or the firewall'
        Means = 'The registration wants an answer from every DNS server that is set on the node. One silent server is enough to stop it.'
        Do = 'Allow port 53 (UDP and TCP) to this server, or take the dead server out: of the settings of the network port, or, on a DNS server, ' +
            'of its forwarders.' }
    'dns-refuse'   = @{ Title = 'A DNS server does not look up names of the internet for this node'; Who = 'The team for DNS'
        Means = 'It answers only for its own zones, or only for certain computers.'
        Do = 'Let this node ask it for every name (recursion), and give the server forwarders. The commands are in DNS-To-Ask-For.txt.' }
    'dns-zone'     = @{ Title = 'A private DNS zone hides names'; Who = 'The team for DNS or Azure'
        Means = 'Your DNS holds a zone of its own for these names, and they are missing in it. So it says "no such name" and does not ask the ' +
            'internet. Such a zone is often made for a private link. Azure Local does not support a private link for Azure Arc.'
        Do = 'Best: DNS servers without private zones for Azure Arc for the nodes. Decide this before the deployment, because they cannot be ' +
            'changed after it. DNS-To-Ask-For.txt names the zone, who holds it, and the other ways to repair it.' }
    'dns-private'  = @{ Title = 'DNS gives a private address for a public name'; Who = 'The team for DNS or Azure'
        Means = 'A private endpoint is in use for this name. Azure Local does not support an Azure Arc private link scope: the names of ' +
            'Azure Arc must have public addresses.'
        Do = 'Take the private DNS zones for Azure Arc away for this node: privatelink.his.arc.azure.com, ' +
            'privatelink.guestconfiguration.azure.com, privatelink.dp.kubernetesconfiguration.azure.com.' }
    'dns-sink'     = @{ Title = 'A DNS filter leads names nowhere'; Who = 'The team for the DNS filter or the firewall'
        Means = 'The DNS server gives the address of a filter, or one that leads nowhere, in place of the right one.'
        Do = 'Let these names through in the filter, and the domains behind them too. They stand in part 2 of DNS-Names.txt.' }
    'dns-fail'     = @{ Title = 'A DNS server gives no useful answer'; Who = 'The team for DNS'
        Means = 'The server works, but it cannot find out names. One of its forwarders does not answer, or a filter stops the question.'
        Do = 'Send DNS-To-Ask-For.txt to this team. It holds the commands that show which forwarder fails.' }
    'dns-tcp'      = @{ Title = 'DNS does not work over TCP'; Who = 'The team for DNS or the firewall'
        Means = 'Most answers fit into UDP. A long one needs TCP as well, and that is blocked.'
        Do = 'Allow port 53 over TCP too, from this node to its DNS servers.' }
    'dns-name'     = @{ Title = 'DNS does not know names of Microsoft'; Who = 'The team for DNS'
        Means = 'The DNS server answers, but not with an address. A DNS filter hides the name, or the server remembers an old answer.'
        Do = 'Let the DNS servers look up these names. Where it breaks stands in DNS-To-Ask-For.txt: part 2 of this script writes it.' }
    'dns-flap'     = @{ Title = 'DNS gives an address only sometimes'; Who = 'The team for DNS'
        Means = 'The same question to the same server brings an address one time and none the next time. Often the server has several ' +
            'forwarders, and one of them does not know the name.'
        Do = 'Test every forwarder alone: the commands are in DNS-To-Ask-For.txt. -Part 2 -WatchMinutes 30 shows how often it happens.' }
    'dns-caught'   = @{ Title = 'Another device answers the DNS questions'; Who = 'The team for the firewall'
        Means = 'The questions of this node may never reach its DNS servers: a device on the way answers them. A repair on the DNS server ' +
            'then has no effect here.'
        Do = 'Look for a DNS proxy, a DNS filter or "transparent DNS" in the firewall, and let the questions of this node through.' }
    'dns-client'   = @{ Title = 'Windows on this node finds other answers than its DNS servers give'; Who = 'You'
        Means = 'Before Windows asks a DNS server, it looks into its own memory, into the hosts file and into its rules (NRPT).'
        Do = 'Run Clear-DnsClientCache and test again, or use -Fix. If it stays, look into the hosts file and at Get-DnsClientNrptPolicy -Effective.' }
    'dns-domain'   = @{ Title = 'DNS does not know your own domain'; Who = 'The team for DNS'
        Means = 'The check before the deployment asks every DNS server for your domain, and the nodes must find the domain controllers. One ' +
            'server that does not know it is enough to stop the deployment.'
        Do = 'Use only DNS servers that know your domain, or forward the domain from the others to a server that knows it.' }
    'dns-own'      = @{ Title = 'An old DNS entry for a node or the cluster is in the way'; Who = 'The team for DNS'
        Means = 'The deployment writes the entries for the cluster itself. It cannot write over an entry that somebody else made.'
        Do = 'Take the old entry (A) out of the zone of your domain, or let it show the right address.' }
    'dns-gone'     = @{ Title = 'A name does not exist, in public DNS neither'; Who = 'You'
        Means = 'Nobody knows this name now. When it is a key vault or a storage account of your own, it is not made yet, or its name is ' +
            'written wrong. When it is a name of Microsoft, Microsoft has taken it away, and that is no fault of yours.'
        Do = 'Check the name that you gave to the script. For a name of Microsoft there is nothing to do.' }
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
    # Behind the address of a DNS filter, whoever answers is not Microsoft.
    if (-not $Probe.Proxy -and $Probe.Ips.Count -and -not @($Probe.Ips | Where-Object { $_ -notmatch $FilterIp }).Count) {
        return (& $hit 'FAIL' 'dns-sink' "DNS gives the address $($Probe.Ips[0]). It belongs to a filter, or it leads nowhere")
    }
    switch ($Probe.Step) {
        'name' { return (Get-NameVerdict $Address $Probe $hit) }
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
# Part 2 has asked every DNS server itself, so it knows the reason. Without part 2, only the fact is known.
function Get-NameVerdict($Address, $Probe, $hit) {
    if ($Probe.Proxy) { return (& $hit 'FAIL' 'proxy-down' "the name of the proxy is not known: $($Probe.Error)") }
    $rows = @($NameRows | Where-Object { $_.Name -eq $Address.Name })
    $bad = @($rows | Where-Object { $_.State -ne 'OK' } | Sort-Object State)[0]
    if ($bad.Cause -eq 'dns-gone') { return (& $hit 'NOTE' 'dns-gone' $bad.Why) }
    if ($bad) { return (& $hit 'FAIL' $bad.Cause "no address. DNS server $($bad.Server): $($bad.Why)") }
    # Such a server is there, so nobody is to look for a closed port 53.
    if (-not $rows.Count -and $NameBlind.Count) { return (& $hit 'FAIL' 'dns-fail' "no address. DNS server $($NameBlind[0]) finds out no name of Azure") }
    if ($Probe.Code -in 'TimedOut', 'TryAgain') { return (& $hit 'FAIL' 'dns-dead' 'DNS gave no answer') }
    if ($rows.Count) { return (& $hit 'FAIL' 'dns-client' 'the DNS servers know this name, but Windows on this node does not find it') }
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

# The hosts file wins over DNS. An old entry for a name of Microsoft leads to a wrong server. What counts is the domain at the end of
# a name: a server of your own can be called windows-fs01, and a comment can say anything. Theirs = the names of Microsoft in a line.
$HostsFile = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
function Get-HostsLine {
    $no = 0
    foreach ($line in @(Get-Content -LiteralPath $HostsFile @Quiet)) {
        $no++
        $names = @(($line -replace '#.*').Trim() -split '\s+' | Where-Object { $_ } | Select-Object -Skip 1)
        if (-not $names.Count) { continue }
        $theirs = @($names | Where-Object { $_ -like '*.*' -and (@($_.TrimEnd('.').Split('.') | Select-Object -Last 2) -join '.') -in $NameDomains })
        [pscustomobject]@{ No = $no; Text = $line.Trim(); Names = $names; Theirs = $theirs }
    }
}
function Test-HostsFile {
    $lines = @(Get-HostsLine)
    $bad = @($lines | Where-Object { $_.Theirs.Count })
    if ($bad.Count) {
        $some = @($bad | Select-Object -First 3 | ForEach-Object { "line $($_.No): $($_.Text)" }) -join '; '
        Add-Fail "The hosts file has $(Get-Many $bad.Count 'line') with names of Microsoft: $some" 'node-hosts'
    }
    elseif ($lines.Count) { Add-Note "The hosts file has $(Get-Many $lines.Count 'line') with names, none of them a name of Microsoft." }
    else { Add-Ok 'The hosts file is empty.' }
}
#endregion

#region ASKING A DNS SERVER ===========================================================================================
# A small DNS client of its own. Windows shows only the end of an answer. This one also shows at which name of a chain the
# answer breaks, which zone said no, and who holds that zone: that is what the DNS team needs to know. It asks as Windows
# does: over UDP, and over TCP when an answer is too long for UDP. It only asks, and it uses no memory of Windows.
$DnsType = @{ A = 1; CNAME = 5; SOA = 6; SRV = 33 }
$DnsCode = @{ 0 = 'NOERROR'; 1 = 'FORMERR'; 2 = 'SERVFAIL'; 3 = 'NXDOMAIN'; 4 = 'NOTIMP'; 5 = 'REFUSED' }
$KnownAsk = @{ Name = '127.in-addr.arpa'; Type = 'SOA' }   # every DNS server knows this by itself, also when it finds out nothing else
$DnsWait = 2000, 3000, 5000                   # how long to wait for an answer: the first time, the second, the third
$DnsMute = 'silent', 'closed', 'noway'        # the states of a server that says nothing at all
$DnsPort = @{}                                # the checks of this script let a server listen on another port than 53
function Get-DnsPort([string]$Server) { if ($DnsPort[$Server]) { return $DnsPort[$Server] }; return 53 }

# A question as the bytes that go over the network. Unchecked = the server shall not check signatures (DNSSEC).
function New-DnsAsk($Ask, [int]$Id) {
    $bytes = New-Object System.Collections.Generic.List[byte]
    foreach ($x in ($Id -shr 8), ($Id -band 255), 1, $(if ($Ask.Unchecked) { 16 } else { 0 }), 0, 1, 0, 0, 0, 0, 0, 0) { $bytes.Add([byte]$x) }
    foreach ($label in $Ask.Name.TrimEnd('.').Split('.')) {
        $text = [System.Text.Encoding]::UTF8.GetBytes($label)
        $bytes.Add([byte]$text.Length)
        $bytes.AddRange($text)
    }
    foreach ($x in 0, 0, $DnsType[$Ask.Type], 0, 1) { $bytes.Add([byte]$x) }
    return , $bytes.ToArray()
}

# One name out of an answer. A name can point to an earlier place in the same answer; a ring of such pointers is an error. So is a
# name that is too long, or one with other characters than letters, digits, - and _: these texts go into commands that somebody
# copies. Loose = the name is only shown, so every such character turns into a question mark.
function Read-DnsName([byte[]]$Data, [int]$At, [switch]$Loose) {
    $labels = @()
    $next = -1
    $jumps = 0
    $size = 0
    while ($true) {
        if ($At -ge $Data.Length) { throw 'the answer is cut' }
        $n = [int]$Data[$At]
        if ($n -eq 0) { $At++; break }
        if ($n -ge 192) {
            if ($next -lt 0) { $next = $At + 2 }
            $At = 256 * ($n - 192) + $Data[$At + 1]
            $jumps++
            if ($jumps -gt 40) { throw 'the names of the answer run in a ring' }
            continue
        }
        $size += $n + 1
        if ($n -gt 63 -or $size -gt 254 -or $At + $n -ge $Data.Length) { throw 'the answer holds a name that is too long' }
        $label = [System.Text.Encoding]::UTF8.GetString($Data, $At + 1, $n)
        $plain = $label -replace '[^\p{L}\p{N}_-]', '?'
        if (-not $Loose -and $plain -ne $label) { throw 'the answer holds a name with characters that no name has' }
        $labels += $plain
        $At += $n + 1
    }
    return @{ Name = ($labels -join '.').ToLowerInvariant(); Next = $(if ($next -ge 0) { $next } else { $At }) }
}

# One row of an answer: a name, its kind, how many seconds it may be remembered, and its value as text.
function Read-DnsRow([byte[]]$Data, [int]$At) {
    $n = Read-DnsName $Data $At
    $At = $n.Next
    if ($At + 10 -gt $Data.Length) { throw 'the answer is cut' }
    $type = 256 * $Data[$At] + $Data[$At + 1]
    $ttl = [long]16777216 * $Data[$At + 4] + 65536 * $Data[$At + 5] + 256 * $Data[$At + 6] + $Data[$At + 7]
    $size = 256 * $Data[$At + 8] + $Data[$At + 9]
    $At += 10
    if ($At + $size -gt $Data.Length) { throw 'the answer is cut' }
    $value = switch ($type) {
        1 { if ($size -ne 4) { throw 'the answer holds an address of a wrong length' }; $Data[$At..($At + 3)] -join '.' }
        5 { (Read-DnsName $Data $At).Name }                          # the goal of an alias
        6 { (Read-DnsName $Data $At -Loose).Name }                   # the first server of a zone
        33 { (Read-DnsName $Data ($At + 6)).Name }
    }
    return @{ Row = @{ Part = 0; Name = $n.Name; Type = $type; Ttl = $ttl; Value = "$value" }; Next = $At + $size }
}

# An answer, taken apart. Own = the server holds the zone itself. Looks = it looks names up for others. Cut = too long for UDP.
# Rows of part 1 are the answer, part 2 says who is responsible, part 3 holds additions: some filters name their list there.
function Read-DnsReply([byte[]]$Data) {
    if ($Data.Length -lt 12) { throw 'the answer is too short' }
    $r = @{ Id = 256 * $Data[0] + $Data[1]; Own = [bool]($Data[2] -band 4); Cut = [bool]($Data[2] -band 2); Looks = [bool]($Data[3] -band 128)
        Code = "$($DnsCode[[int]($Data[3] -band 15)])"; Name = ''; Rows = @() }
    if (-not $r.Code) { $r.Code = "code $($Data[3] -band 15)" }
    $at = 12
    if (256 * $Data[4] + $Data[5]) { $n = Read-DnsName $Data $at; $r.Name = $n.Name; $at = $n.Next + 4 }
    if ($r.Cut) { return $r }
    $parts = @(1) * (256 * $Data[6] + $Data[7]) + @(2) * (256 * $Data[8] + $Data[9]) + @(3) * (256 * $Data[10] + $Data[11])
    if ($parts.Count -gt 3000) { throw 'the answer holds too many rows' }
    foreach ($part in $parts) {
        try { $one = Read-DnsRow $Data $at } catch { if ($part -eq 3) { break }; throw }
        $one.Row.Part = $part
        $r.Rows += $one.Row
        $at = $one.Next
    }
    return $r
}

# Asks one server many questions at the same time, over UDP. A question without an answer is asked again, twice. One result
# for every question, in the same order. State: answer, silent (nobody answers), closed (no DNS server listens there), noway
# (this computer has no route to it) or broken (an answer came that nobody can read). Ms = from the first question to the answer.
function Send-DnsList([string]$Server, $Asks, [int[]]$Wait = $DnsWait) {
    $Asks = @($Asks)
    $out = @(foreach ($a in $Asks) { @{ Server = $Server; Name = $a.Name; Type = $a.Type; State = 'silent'; Reply = $null; Ms = 0; Way = 'UDP' } })
    $first = Get-Random -Minimum 1 -Maximum 30000
    $todo = New-Object System.Collections.Queue
    for ($i = 0; $i -lt $Asks.Count; $i++) { $todo.Enqueue(@{ No = $i; Try = 0; Born = -1; At = 0 }) }
    $open = @{}
    $heard = $false
    $shut = 0
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $udp = New-Object System.Net.Sockets.UdpClient -ArgumentList ([System.Net.IPAddress]$Server).AddressFamily
    try {
        try { $udp.Connect($Server, (Get-DnsPort $Server)) } catch { foreach ($o in $out) { $o.State = 'noway' }; return , $out }
        while ($todo.Count -or $open.Count) {
            while ($todo.Count -and $open.Count -lt 25) {
                $one = $todo.Dequeue()
                $one.At = $time.ElapsedMilliseconds
                if ($one.Born -lt 0) { $one.Born = $one.At }
                $bytes = New-DnsAsk $Asks[$one.No] ($first + $one.No)
                $open[$first + $one.No] = $one
                try { $null = $udp.Send($bytes, $bytes.Length) } catch { $shut++ }
            }
            if ($udp.Client.Poll(20000, [System.Net.Sockets.SelectMode]::SelectRead)) {
                $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                try { $data = $udp.Receive([ref]$from) }
                catch { $shut++; if ($shut -ge 3 -and -not $heard) { foreach ($o in $out) { $o.State = 'closed' }; break }; continue }
                if ($data.Length -lt 2) { continue }
                $id = 256 * $data[0] + $data[1]
                $one = $open[$id]
                if (-not $one) { continue }                          # a second answer to the same question
                $heard = $true
                $open.Remove($id)
                $o = $out[$one.No]
                $o.Ms = $time.ElapsedMilliseconds - $one.Born
                try { $o.Reply = Read-DnsReply $data; $o.State = 'answer' } catch { $o.State = 'broken' }
                continue
            }
            foreach ($id in @($open.Keys)) {
                $one = $open[$id]
                if ($time.ElapsedMilliseconds - $one.At -lt $Wait[$one.Try]) { continue }
                $open.Remove($id)
                if ($one.Try + 1 -lt $Wait.Count) { $one.Try++; $todo.Enqueue($one) }
                elseif (-not $heard) { $todo.Clear(); $open.Clear(); break }       # a dead server is not asked a hundred times
            }
        }
    }
    finally { $udp.Close() }
    return , $out
}

# One question over TCP, as Windows asks when an answer is too long for UDP.
function Send-DnsTcp([string]$Server, $Ask, [int]$Wait = 4000) {
    $o = @{ Server = $Server; Name = $Ask.Name; Type = $Ask.Type; State = 'silent'; Reply = $null; Ms = 0; Way = 'TCP' }
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    $tcp = New-Object System.Net.Sockets.TcpClient -ArgumentList ([System.Net.IPAddress]$Server).AddressFamily
    try {
        if (-not $tcp.ConnectAsync($Server, (Get-DnsPort $Server)).Wait($Wait)) { return $o }
        $stream = $tcp.GetStream()
        $stream.ReadTimeout = $Wait
        $bytes = New-DnsAsk $Ask (Get-Random -Minimum 1 -Maximum 60000)
        $all = [byte[]](@(($bytes.Length -shr 8), ($bytes.Length -band 255)) + $bytes)
        $stream.Write($all, 0, $all.Length)
        $head = Read-Bytes $stream 2
        $o.Reply = Read-DnsReply (Read-Bytes $stream (256 * $head[0] + $head[1]))
        $o.State = 'answer'
    }
    catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        if ($e -is [System.Net.Sockets.SocketException] -and "$($e.SocketErrorCode)" -eq 'ConnectionRefused') { $o.State = 'closed' }
    }
    finally { $tcp.Dispose(); $o.Ms = $time.ElapsedMilliseconds }
    return $o
}
function Read-Bytes($Stream, [int]$Count) {
    $data = New-Object byte[] $Count
    $have = 0
    while ($have -lt $Count) {
        $n = $Stream.Read($data, $have, $Count - $have)
        if ($n -le 0) { throw 'the connection was closed in the middle of an answer' }
        $have += $n
    }
    return , $data
}

# Many questions to one server, the long answers over TCP as well. State 'cut' = the answer is too long for UDP, and TCP does not work.
function Send-DnsAsk([string]$Server, $Asks, [int[]]$Wait = $DnsWait) {
    $out = Send-DnsList $Server $Asks $Wait
    $dead = $false
    for ($i = 0; $i -lt $out.Count; $i++) {
        if ($out[$i].State -ne 'answer' -or -not $out[$i].Reply.Cut) { continue }
        $tcp = if ($dead) { @{ State = 'silent' } } else { Send-DnsTcp $Server @($Asks)[$i] }
        if ($tcp.State -eq 'answer') { $out[$i] = $tcp } else { $dead = $true; $out[$i].State = 'cut' }
    }
    return , $out
}

# The same over HTTPS (port 443), for public DNS servers: many networks let only their own DNS servers use port 53. An answer
# counts only when the certificate is a public one. So nobody on the way can change it.
function Send-DnsWeb([string]$Server, $Asks, [int]$Seconds = $TimeoutSeconds) {
    $TimeoutSeconds = [Math]::Min($Seconds, $TimeoutSeconds)                          # Invoke-Probe takes its limit from here
    $Asks = @($Asks)
    $latin = [System.Text.Encoding]::GetEncoding(28591)
    $list = @(foreach ($a in $Asks) {
            $q = [Convert]::ToBase64String((New-DnsAsk $a 0)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            [pscustomobject]@{ Name = $Server; Port = 443; Tls = $true; Path = "/dns-query?dns=$q"; Once = $true }
        })
    $said = @(Invoke-Probe $list)
    $out = @(for ($i = 0; $i -lt $Asks.Count; $i++) {
            $o = @{ Server = $Server; Name = $Asks[$i].Name; Type = $Asks[$i].Type; State = 'silent'; Reply = $null; Ms = 0; Way = 'HTTPS' }
            $right = $said[$i].Status -eq 200 -and $said[$i].Headers['content-type'] -match '^application/dns' -and (Get-CertificateKind $said[$i]) -eq 'public'
            if ($right) { try { $o.Reply = Read-DnsReply ($latin.GetBytes($said[$i].Body)); $o.State = 'answer' } catch { $o.State = 'broken' } }
            $o
        })
    return , $out
}
#endregion

#region THE WAY OF A NAME =============================================================================================
# Most names of Azure are an alias: they point to another name, that one to the next, and only the last one has an address.
# Every name on this way must be known, and they lie in different zones. So the script follows the way on every DNS server and
# keeps the place where it breaks.
#
# At = the name that was asked last: the end of the way, or the place where it breaks. Way = all names up to there.
# Code = why it breaks: NXDOMAIN (no such name), EMPTY (the name is there, but without an address), SERVFAIL, REFUSED, silent,
# closed, broken, cut (too long for UDP, and TCP does not work) or ring. Zone and Holder = who said no. Left = for how many
# seconds the server may remember this. Filter = the list of a DNS filter that hides the name. First = the first no on the way.
# Half = the server says no to the question for the address, but it knows the alias, and the way behind it ends well.
function New-DnsTrail([string]$Server, [string]$Name) {
    return @{ Server = $Server; Name = $Name; At = $Name; Way = @($Name); Ips = @(); Good = $false; Done = $false; Ask = 'A'; Code = ''
        Zone = ''; Holder = ''; Own = $false; Looks = $true; Left = 0; Filter = ''; Ms = 0; Tcp = $false; Signed = $false
        First = $null; Half = $false }
}

# Follows many names on one server. The questions of one round go out together. Web = over HTTPS, for public DNS servers.
function Get-DnsTrail([string]$Server, [string[]]$Names, [int[]]$Wait = $DnsWait, [switch]$Web) {
    $trails = @(foreach ($n in $Names) { New-DnsTrail $Server $n.ToLowerInvariant().TrimEnd('.') })
    foreach ($hop in 1..20) {
        $open = @($trails | Where-Object { -not $_.Done })
        if (-not $open.Count) { break }
        $asks = @($open | ForEach-Object { @{ Name = $_.At; Type = $_.Ask } })
        $got = if ($Web) { Send-DnsWeb $Server $asks } else { Send-DnsAsk $Server $asks $Wait }
        # When not one name brings an answer of use, the server has a fault, not the names: to follow their ways would only take time.
        if ($hop -eq 1) { $lost = -not @($got | Where-Object { $_.State -notin $DnsMute -and "$($_.Reply.Code)" -ne 'SERVFAIL' }).Count }
        for ($i = 0; $i -lt $open.Count; $i++) { Step-DnsTrail $open[$i] @($got)[$i]; if ($lost) { $open[$i].Done = $true } }
    }
    foreach ($t in @($trails | Where-Object { -not $_.Done -and -not $_.Code })) { $t.Code = 'too many aliases' }
    # SERVFAIL can mean that the server rejects a signature. Then the same question without the check gets an answer.
    $sick = @($trails | Where-Object { $_.Code -eq 'SERVFAIL' })
    if ($Web -or -not $sick.Count) { return , $trails }
    if ($lost) { Test-Signed $Server $sick[0..0] $Wait }                         # one name first, when nothing works
    if (-not $lost -or $sick[0].Signed) { Test-Signed $Server $sick $Wait }
    return , $trails
}
function Test-Signed([string]$Server, $Trails, [int[]]$Wait) {
    $got = Send-DnsAsk $Server @($Trails | ForEach-Object { @{ Name = $_.At; Type = 'A'; Unchecked = $true } }) $Wait
    for ($i = 0; $i -lt $Trails.Count; $i++) { $Trails[$i].Signed = ($got[$i].State -eq 'answer' -and $got[$i].Reply.Code -eq 'NOERROR') }
}

# What the ways of all names say about the server. '' = it is of use for some of them. blind = it is there, but it finds out nothing. That
# is the picture of a server whose forwarders are all dead: SERVFAIL, or silence for longer than anybody waits. But what it holds itself,
# it says at once. silent, closed and noway = it gives no answer at all.
function Test-AnyUse($Trails) { return [bool]@($Trails | Where-Object { $_.Good -or $_.Signed -or $_.Code -notin ($DnsMute + 'SERVFAIL') }).Count }
function Get-ServerState([string]$Server, $Trails) {
    if (Test-AnyUse $Trails) { return '' }
    if (@($Trails | Where-Object { $_.Code -eq 'SERVFAIL' }).Count) { return 'blind' }
    $code = @($Trails)[0].Code
    if ($code -eq 'silent' -and (Send-DnsList $Server $KnownAsk $DnsWait[0])[0].State -eq 'answer') { return 'blind' }
    return $code
}
function Get-BlindText([string]$What) {
    return "$What is there, but it finds out no name of Azure: it says so (SERVFAIL), or no answer comes in " +
        "$([int](($DnsWait | Measure-Object -Sum).Sum / 1000)) seconds. Most often none of its forwarders answers."
}

# Takes one answer into the way of a name. A server may leave the way out when it says no. Then it is asked for the alias
# alone (CNAME): this finds the exact name that is missing, and not only the first one. It only finds the place: when the way
# ends with an address all the same, the first no still holds. A program asks for the address, and it gets that no.
function Step-DnsTrail($Trail, $Got) {
    $Trail.Ms = [Math]::Max($Trail.Ms, $Got.Ms)
    if ($Got.Way -eq 'TCP') { $Trail.Tcp = $true }
    if ($Got.State -ne 'answer') {
        if (-not $Trail.Code) { $Trail.Code = $Got.State }
        if ($Got.State -eq 'silent' -and $Trail.Ask -eq 'A') { Save-FirstNo $Trail; $Trail.Ask = 'CNAME' } else { $Trail.Done = $true }
        return
    }
    $from = $Trail.At
    while ($true) {
        $alias = @($Got.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 5 -and $_.Name -eq $Trail.At })[0]
        if (-not $alias) { break }
        if ($alias.Value -in $Trail.Way) { $Trail.Code = 'ring'; $Trail.Done = $true; return }
        if ($Trail.Way.Count -ge 20) { $Trail.Code = 'too many aliases'; $Trail.Done = $true; return }
        $Trail.At = $alias.Value
        $Trail.Way += $alias.Value
    }
    $Trail.Ips = @($Got.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 1 -and $_.Name -eq $Trail.At } | ForEach-Object { $_.Value })
    if ($Trail.Ips.Count) {
        $Trail.Done = $true
        if ($Trail.First) { foreach ($k in $Trail.First.Keys) { $Trail[$k] = $Trail.First[$k] }; $Trail.Half = $true; $Trail.Ips = @(); return }
        $Trail.Good = $true; $Trail.Code = ''
        return
    }
    $moved = $Trail.At -ne $from
    if ($moved) { $Trail.Code = ''; $Trail.Ask = 'A' }
    if ($moved -and $Got.Reply.Code -eq 'NOERROR') { return }                     # the way goes on: ask for the next name
    if ($Trail.Ask -eq 'CNAME') { $Trail.Done = $true; return }                   # no alias there: the first answer holds
    $Trail.Code = if ($Got.Reply.Code -eq 'NOERROR') { 'EMPTY' } else { $Got.Reply.Code }
    $Trail.Own = $Got.Reply.Own
    $Trail.Looks = $Got.Reply.Looks
    $said = @($Got.Reply.Rows | Where-Object { $_.Part -eq 2 -and $_.Type -eq 6 })[0]
    $Trail.Zone = ''; $Trail.Holder = ''; $Trail.Left = 0
    if ($said) { $Trail.Zone = $(if ($said.Name) { $said.Name } else { '.' }); $Trail.Holder = $said.Value; $Trail.Left = $said.Ttl }
    $list = @($Got.Reply.Rows | Where-Object { $_.Part -eq 3 -and $_.Type -eq 6 })[0]
    $Trail.Filter = if ($list) { $list.Name } else { '' }
    Save-FirstNo $Trail
    if (-not $moved) { $Trail.Ask = 'CNAME' } elseif ($said) { $Trail.Done = $true }            # without a zone, the last name is asked alone
}
function Save-FirstNo($Trail) {
    if ($Trail.First) { return }
    $Trail.First = @{}
    foreach ($k in 'At', 'Way', 'Code', 'Zone', 'Holder', 'Own', 'Looks', 'Left', 'Filter') { $Trail.First[$k] = $Trail[$k] }
}
#endregion

#region PART 2: NAMES (DNS): WHAT IS ASKED, AND WHERE =================================================================
# Purpose: every DNS server of this node must give a right address for every name that Azure Local needs. The registration and
# the check before the deployment look them up. One server that does not know one name is enough to stop them.
#
# The names are those of the address table and the ones here. seen = on no list of Microsoft, but a running cluster in East US
# asked for it on 23 December 2026. When such a name fails, it is only a note.
$MoreNames = @'
Need;Name;Port
register;microsoft.com;asked only in DNS
deploy;time.windows.com;123 UDP
seen;eastus-qos.prod.warm.ingest.monitor.core.windows.net;443
seen;westus-mdm.prod.hot.ingest.monitor.core.windows.net;443
seen;cdn.oneget.org;443
'@
$NameRows = @()                               # the result of every name on every DNS server
$NameItems = @()                              # the list of names itself
$NameDead = @()                               # DNS servers without any answer of use
$NameBlind = @()                              # those of them that are there, but find out nothing. They can still know your domain
$Outside = @{}                                # what public DNS says about the names that fail
$OutShut = @{}                                # ways to public DNS that are shut: they are not tried again for the next server

function Get-NameList {
    $out = [ordered]@{}
    $rank = @($NeedShort.Keys)
    $add = {
        param($Name, $Need, $Port, [bool]$Own, [bool]$Gateway)
        $old = $out[$Name]
        if (-not $old) { $out[$Name] = [pscustomobject]@{ Name = $Name; Need = $Need; Port = "$Port"; Own = $Own; Gateway = $Gateway }; return }
        if ($rank.IndexOf($Need) -lt $rank.IndexOf($old.Need)) { $old.Need = $Need }
        if ("$Port" -notin ($old.Port -split ', ')) { $old.Port += ", $Port" }
        $old.Gateway = $old.Gateway -and $Gateway
    }
    foreach ($a in @(Get-Address (Get-Maker))) { & $add $a.Name $a.Need $a.Port ($a.Group -eq 'own') $a.Gateway }
    foreach ($m in @($MoreNames | ConvertFrom-Csv -Delimiter ';')) { & $add $m.Name $m.Need $m.Port $false $false }
    foreach ($n in $ExtraName) { & $add $n 'asked' '' $false $false }
    return @($out.Values)
}

# The DNS servers that are set on this node, with the network port of each. The addresses fec0:0:0:ffff::1 to 3 stand on every
# port without an IPv6 server of its own: they are no servers.
function Get-NameServer {
    $ports = @(Get-NetAdapter @Quiet | Where-Object { "$($_.Status)" -eq 'Up' } | ForEach-Object { $_.ifIndex })
    $gates = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 @Quiet | ForEach-Object { $_.ifIndex })
    foreach ($family in 'IPv4', 'IPv6') {
        foreach ($row in @(Get-DnsClientServerAddress -AddressFamily $family @Quiet)) {
            if ($ports.Count -and $row.InterfaceIndex -notin $ports) { continue }
            foreach ($ip in @($row.ServerAddresses | Where-Object { $_ -and $_ -notlike 'fec0:0:0:ffff::*' })) {
                if ($ip -match '^fe80:[^%]+$') { $ip = "$ip%$($row.InterfaceIndex)" }           # such an address holds only on its own port
                [pscustomobject]@{ Server = "$ip"; Port = "$($row.InterfaceAlias)"; Index = $row.InterfaceIndex; Family = $family
                    Gate = ($row.InterfaceIndex -in $gates) }
            }
        }
    }
}

# What one server is asked for. A public one cannot know names of your own, and they are nobody's business there.
function Get-AskList([string]$Server, $List) { return @($List | Where-Object { $_.Need -ne 'asked' -or $Server -notmatch $OpenDns }) }

function Invoke-Part2 {
    $places = @(Get-NameServer)
    $mine = @($places | ForEach-Object { $_.Server } | Select-Object -Unique)
    $servers = if ($DnsServer.Count) { $DnsServer } else { $mine }
    if (-not $servers.Count) { Add-Fail 'No DNS server is set on this node.' 'dns-set'; return }
    $same = -not @($servers | Where-Object { $_ -notin $mine }).Count -and -not @($mine | Where-Object { $_ -notin $servers }).Count
    if (Test-DnsRole) { $same = $false; Write-Say 'This computer is a DNS server itself. So its own zones and forwarders are tested too.' }
    elseif (-not $same) { Write-Say 'These are not the DNS servers that this computer uses. So its own settings are left out.' }
    $list = @(Get-NameList)
    $script:NameItems = $list
    Write-Say "$($list.Count) names are looked up, three times on every DNS server: $($servers -join ', ')"
    if ($script:Way) { Write-Say 'With a proxy, the proxy looks up the names of Azure. So a name that fails here is only a note. Your domain is no note.' }
    Test-AllNames $places $servers $list $same
    if ($Fix -and (Invoke-NameFix $places)) {
        Write-Say 'Something was changed. So the names are tested again. Only this second result counts.'
        foreach ($f in @($Findings | Where-Object { $_.Part -eq 2 })) { $Findings.Remove($f) }
        $places = @(Get-NameServer)
        if (-not $DnsServer.Count) { $servers = @($places | ForEach-Object { $_.Server } | Select-Object -Unique) }
        Test-AllNames $places $servers $list $true
    }
    Save-NameHistory $servers
    if ($WatchMinutes) { Watch-Name $servers $list (60 * $WatchMinutes) }
}
# A dead server can be only a note: an IPv6 one, or any with a proxy. But when all of them are dead, nothing was tested, and that is never good.
# With a proxy, a server that finds out no name of Azure is good enough: the proxy looks these names up.
function Add-NothingTested([string[]]$Servers) {
    if (@($Findings | Where-Object { $_.State -eq 'FAIL' -and $_.Item -in $Servers }).Count) { return }
    if ($NameBlind.Count -and $script:Way) { return }
    if ($NameBlind.Count) { Add-Fail "No DNS server finds out a name of Azure: $($NameBlind -join ', ')." 'dns-fail' $NameBlind[0]; return }
    Add-Fail 'No DNS server answered, so not one name was tested. A node needs DNS also with a proxy: for its domain and for the cluster.' 'dns-dead'
}
function Test-AllNames($Places, [string[]]$Servers, $List, [bool]$Same) {
    $script:NameRows = @()
    $script:NameDead = @()
    $script:NameBlind = @()
    if ($Same) { Test-NameSettings $Places }
    Test-NameCaught
    foreach ($s in $Servers) { Test-NameServer $s $List }
    if (-not $NameRows.Count) { Add-NothingTested $Servers }
    if (Test-DnsRole) { Show-DnsRole $List }
    if ($Same) { Test-WindowsLookup $List ([bool]@($Servers | Where-Object { $_ -match $OpenDns }).Count) }
    Test-NameDomain $Servers $Same
}

# The settings of this node. What Microsoft asks for: the same DNS servers on every node, each of them knows the domain and the
# internet, and none lies in the ranges that the resource bridge and Kubernetes use for themselves.
$SelfDns = '^127\.|^::1$'
# Google, Cloudflare, Quad9, OpenDNS, Level 3, Neustar, AdGuard, CleanBrowsing, Control D, Comodo, Yandex, and the one of Azure itself.
$OpenDns = '^((8\.8\.[48]\.[48]|1\.[01]\.[01]\.[123]|9\.9\.9\.\d+|149\.112\.112\.\d+|208\.67\.22[02]\.\d+|4\.2\.2\.[1-6]|64\.6\.6[45]\.6|' +
    '156\.154\.7[01]\.\d+|94\.140\.1[45]\.\d+|185\.228\.16[89]\.\d+|76\.76\.(2|10)\.\d+|8\.(26\.56|20\.247)\.\d+|77\.88\.8\.\d+|168\.63\.129\.16)$|' +
    '2001:4860:4860::|2606:4700:4700::|2620:fe::|2620:119:(35|53)::)'
function Test-NameSettings($Places) {
    $before = $Findings.Count
    $own = @(Get-NetIPAddress @Quiet | ForEach-Object { $_.IPAddress })
    foreach ($s in @($Places | ForEach-Object { $_.Server } | Select-Object -Unique)) {
        if ($s -match $SelfDns -or $s -in $own) { Add-Fail "This node asks itself for names ($s), but a node is no DNS server." 'dns-set' $s }
        elseif ($s -match '^10\.(9[6-9]|10\d|11[01]|244)\.') {
            Add-Note "The DNS server $s lies in a range that Kubernetes uses inside of the cluster (10.96.0.0/12 or 10.244.0.0/16)." 'dns-set' $s
        }
        elseif ($s -match $OpenDns) {
            Add-Note "The DNS server $s is a public one. It cannot know your domain, and Microsoft does not support it here." 'dns-set' $s
        }
    }
    if (-not @($Places | Where-Object { $_.Family -eq 'IPv4' }).Count) {
        Add-Note 'Only IPv6 DNS servers are set on this node. The deployment of Azure Local takes IPv4 addresses of DNS servers only.' 'dns-set'
    }
    $names = @($Places | Group-Object Port | ForEach-Object { $_.Name })
    $odd = @($Places | Where-Object { -not $_.Gate })
    if ($odd.Count -and $odd.Count -lt $Places.Count) {
        $some = @($odd | ForEach-Object { "$($_.Port) ($($_.Server))" }) -join ', '
        Add-Note "DNS servers are also set on a network port without a gateway: $some. Windows can ask them too." 'dns-set'
    }
    elseif ($names.Count -gt 1) { Add-Note "DNS servers are set on $($names.Count) network ports: $($names -join ', '). One is enough." 'dns-set' }
    $rule = "$((Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' @Quiet).SearchList)"
    if ($rule) { Add-Note "A group policy sets the list of DNS suffixes ($rule). Microsoft does not support that on Azure Local." 'dns-set' }
    $service = Get-Service Dnscache @Quiet
    if ($service -and "$($service.Status)" -ne 'Running') { Add-Fail 'The service "DNS Client" of Windows does not run.' 'dns-client' }
    if ($Findings.Count -eq $before) { Add-Ok 'The DNS settings of this node are in order.' }
    if (@($Places | ForEach-Object { $_.Server } | Select-Object -Unique).Count -eq 1) {
        Write-Say 'Only one DNS server is set. After the deployment you cannot add a second one: decide this before.'
    }
}
#endregion

#region PART 2: WHY A NAME HAS NO ADDRESS =============================================================================
# Who holds a zone tells whether it is the public one. These are the holders of all 115 zones behind the names of the table, read
# in public DNS on 23 December 2026. Every other holder is a server of your own, or an Azure private DNS zone. The name of a zone
# proves nothing: Microsoft has public zones with "privatelink" in their name too.
$PublicHolder = '(^|\.)(azure-dns\.(com|net|org|info)|dns-tm\.com|[a-z0-9-]*msedge\.net|akam\.net|akamai\.(net|com)|akamaiedge\.net|akamaitech\.net|' +
    'akadns\.net|awsdns-\d+\.(com|net|org|co\.uk)|cloudflare\.(net|com)|fastly\.net|impervadns\.net|digicertdns\.com|constellix\.com|nsone\.net|' +
    'broadcom\.net|dell\.com|hpecore\.net|hds\.com|gtld-servers\.net|root-servers\.net)$'
function Test-OwnZone($Trail) { return [bool]$Trail.Zone -and $Trail.Holder -notmatch $PublicHolder }

# Why this server gives no address. Cause is a key of $Causes. Why says it in one sentence that fits one name and many names.
function Get-NameReason($Trail) {
    $said = Get-NoReason $Trail
    if ($Trail.Half) { $said.Why += '. Yet it knows the alias of the name, and the rest of the way' }
    return $said
}
function Get-NoReason($Trail) {
    $hit = { param($Cause, $Why) @{ Cause = $Cause; Why = $Why } }
    switch ($Trail.Code) {
        'silent' {
            return (& $hit 'dns-fail' ('the server stays silent for it, although it answers for others. ' +
                        'One of its forwarders is dead, or a DNS filter drops the question'))
        }
        'cut' { return (& $hit 'dns-tcp' 'the answer is too long for UDP, and the server does not answer over TCP') }
        'ring' { return (& $hit 'dns-name' 'the aliases lead in a ring') }
        'REFUSED' { return (& $hit 'dns-refuse' 'the server refuses to look it up (REFUSED)') }
        'SERVFAIL' {
            if ($Trail.Signed) { return (& $hit 'dns-fail' 'the server rejects the signature of the answer (DNSSEC)') }
            return (& $hit 'dns-fail' 'the server cannot find it out (SERVFAIL)')
        }
    }
    if ($Trail.Code -notin 'NXDOMAIN', 'EMPTY') { return (& $hit 'dns-fail' "the server gives an answer that is of no use ($($Trail.Code))") }
    $no = if ($Trail.Code -eq 'EMPTY') { 'says that there is no address for it' } else { 'says that it does not exist' }
    if ($Trail.Filter) { return (& $hit 'dns-name' "a filter list of the server hides it ($($Trail.Filter))") }
    if ($Trail.Zone -eq '.' -and (Test-OwnZone $Trail)) {
        return (& $hit 'dns-zone' "$($Trail.Holder) holds the root zone '.' itself. So it believes that no other zone exists, and asks nobody")
    }
    if (Test-OwnZone $Trail) { return (& $hit 'dns-zone' "the private zone $($Trail.Zone) $no. It is held by $($Trail.Holder)") }
    if (-not $Trail.Looks) { return (& $hit 'dns-refuse' 'the server answers only for its own zones and asks nobody else (recursion is off)') }
    if ($Trail.Zone) { return (& $hit 'dns-name' "the server $no. It names the public zone $($Trail.Zone), so its answer is an old one, or a filter made it") }
    return (& $hit 'dns-name' "the server $no and names no zone. DNS filters answer in this way")
}

# An address came, but is it a right one? Known addresses of filters: Cisco Umbrella 146.112.61.x, FortiGate 208.91.112.55, an old
# one of Palo Alto 72.5.65.111. Newer ones of Palo Alto are an alias with the word sinkhole.
$FilterIp = '^(0\.|127\.|146\.112\.61\.|208\.91\.112\.55$|72\.5\.65\.111$)'
function Test-OddIp([string]$Ip) { return $Ip -match $FilterIp -or $Ip -match '^198\.1[89]\.' -or (Test-PrivateIp $Ip) }
function Get-AddressReason($Trail, $Item) {
    $odd = @($Trail.Ips | Where-Object { Test-OddIp $_ })
    $sink = @($Trail.Ips | Where-Object { $_ -match $FilterIp })
    if ($sink.Count -or "$($Trail.Way)" -match 'sinkhole') {
        return @{ Cause = 'dns-sink'; Why = "the server gives the address $(@($sink + $Trail.Ips)[0]). It belongs to a filter, or it leads nowhere" }
    }
    # A private endpoint for a key vault or a storage account of your own is supported.
    if (-not $odd.Count -or $Item.Own) { return $null }
    $arc = $Item.Name -match '\.(his\.arc|guestconfiguration|kubernetesconfiguration)\.azure\.com$'
    if ($arc) { return @{ Cause = 'dns-private'; Why = "the server gives the private address $($odd[0]). Names of Azure Arc must have public ones" } }
    return @{ Cause = 'dns-private'; Why = "the server gives the private address $($odd[0]). Part 5 shows whether that works"; Soft = $true }
}

# What the rest of the world gets for a name. Asked over HTTPS first: many networks let only their own DNS servers use port 53.
# Names of your domain and names from -ExtraName are never asked outside.
$PublicDns = '1.1.1.1', '8.8.8.8'
# Can this be an answer of public DNS? Over port 53 a device on the way can answer in its place: then a no names no zone, or a zone
# that nobody outside holds, and an address belongs to a filter or to a private network.
function Test-OutsideAnswer($Trail, [bool]$Web) {
    if ($Trail.Good) { return -not @($Trail.Ips | Where-Object { Test-OddIp $_ }).Count }
    if ($Trail.Code -notin 'NXDOMAIN', 'EMPTY') { return $false }
    return $Web -or ([bool]$Trail.Zone -and -not (Test-OwnZone $Trail))
}
function Find-Outside([string[]]$Names) {
    $todo = @($Names | Where-Object { $_ -and -not $Outside.ContainsKey($_) } | Select-Object -Unique | Select-Object -First 40)
    if ($NoPublicDns -or -not $todo.Count) { return }
    foreach ($web in $true, $false) {
        # Over port 53 a device on the way can answer in place of the public server. Then its answer proves nothing.
        if (-not $web -and $script:Caught) { return }
        foreach ($ip in $PublicDns) {
            if ($OutShut["$web $ip"]) { continue }
            # One question first: when this way is shut, forty of them would only wait.
            $first = @(@{ Name = 'microsoft.com'; Type = 'A' })
            $said = if ($web) { Send-DnsWeb $ip $first 4 } else { Send-DnsAsk $ip $first $DnsWait[0] }
            if (@($said)[0].State -ne 'answer') { $OutShut["$web $ip"] = $true; continue }
            $got = Get-DnsTrail $ip $todo $DnsWait[0..1] -Web:$web
            foreach ($t in @($got | Where-Object { Test-OutsideAnswer $_ $web })) { $Outside[$t.Name] = $t }
            $todo = @($todo | Where-Object { -not $Outside.ContainsKey($_) })
            if (-not $todo.Count) { return }
        }
    }
}

# Is a fault of this name only a note? With a proxy or an Arc gateway the node does not look the name up itself.
function Test-SoftItem($Item) { return [bool]$script:Way -or ([bool]$ArcGateway -and $Item.Gateway) -or $Item.Need -eq 'seen' }

# The verdict for one name on one server. It stays OK, or it gets a state, a cause and a reason.
function Set-NameResult($Row) {
    $t = $Row.Trail
    $there = $Outside[$Row.Name]
    if ($t.Good) {
        $said = Get-AddressReason $t $Row.Item
        if ($said -and $Row.Bad -lt $Row.Tries) { $said.Why = "in $($Row.Bad) of $($Row.Tries) tries, $($said.Why)" }
    }
    elseif ($there -and -not $there.Good) {
        $said = @{ Cause = 'dns-gone'; Why = 'public DNS does not know this name either'; Soft = $true }
        if ($Row.Item.Own) { $said.Why += '. It is not made yet, or it is written wrong' }
    }
    else {
        $said = Get-NameReason $t
        if ($Row.Bad -lt $Row.Tries) {
            $said = @{ Cause = 'dns-flap'; Why = "$($Row.Bad) of $($Row.Tries) tries gave no right address: $($said.Why)"; Soft = ($Row.Bad -eq 1) }
        }
    }
    if (-not $said) { return }
    $Row.State = if ($said.Soft -or (Test-SoftItem $Row.Item)) { 'NOTE' } else { 'FAIL' }
    $Row.Cause = $said.Cause
    $Row.Why = $said.Why
}
#endregion

#region PART 2: THE TESTS =============================================================================================
# One DNS server: all names, three times. When it changes its answer from one time to the next, that is a fault too.
function Test-NameServer([string]$Server, $List) {
    $all = $List.Count
    $List = @(Get-AskList $Server $List)
    if ($List.Count -lt $all) { Write-Say "$Server is a public DNS server, so it is not asked for names of your own." }
    $names = @($List | ForEach-Object { $_.Name })
    $rounds = New-Object System.Collections.ArrayList
    foreach ($i in 1..3) {
        $got = Get-DnsTrail $Server $names $(if ($i -eq 1) { $DnsWait } else { $DnsWait[0..1] })
        $null = $rounds.Add($got)
        if (-not (Test-AnyUse $got) -or @($got | Where-Object { $_.Code -in $DnsMute }).Count -gt 20) { break }      # to ask again would only take time
    }
    $tcp = Send-DnsTcp $Server $KnownAsk
    $state = Get-ServerState $Server @($rounds | ForEach-Object { $_ })
    if ($state) { Add-DeadServer $Server $state $tcp; return }
    $rows = @(for ($n = 0; $n -lt $names.Count; $n++) { New-NameRow $Server $List[$n] @(foreach ($r in $rounds) { $r[$n] }) })
    $odd = @($rows | Where-Object { $_.Bad })
    Find-Outside @($odd | Where-Object { $_.Item.Need -ne 'asked' } | ForEach-Object { $_.Name })
    foreach ($r in $odd) { Set-NameResult $r }
    $script:NameRows += $rows
    Show-NameResult $Server $rows $tcp
    Test-PrivateZone $Server $rows
}

# One name on one server, out of all tries. A wrong address counts as bad, also when it comes only once. Of the tries without an
# address, the one with an answer says more than silence: a slow server gives its reason only when it has the time.
function New-NameRow([string]$Server, $Item, $Tries) {
    $no = @($Tries | Where-Object { -not $_.Good })
    $wrong = @($Tries | Where-Object { $_.Good -and (Get-AddressReason $_ $Item) })
    $best = @(@($no | Where-Object { $_.Code -notin $DnsMute }) + $no + $wrong + $Tries)[0]
    $slow = [int]($Tries | ForEach-Object { $_.Ms } | Measure-Object -Maximum).Maximum
    return [pscustomobject]@{ Server = $Server; Name = $Item.Name; Item = $Item; State = 'OK'; Cause = ''; Why = ''; Trail = $best
        Bad = $no.Count + $wrong.Count; Tries = $Tries.Count; Ms = $slow }
}

# A server without any answer of use is one fault of its own, not a fault of every name.
function Add-DeadServer([string]$Server, [string]$State, $Tcp) {
    $script:NameDead += $Server
    $text = "The DNS server $Server gives no answer."
    $cause = 'dns-dead'
    if ($State -eq 'blind') { $script:NameBlind += $Server; $text = Get-BlindText "The DNS server $Server"; $cause = 'dns-fail' }
    elseif ($Tcp.State -eq 'answer') { $text = "The DNS server $Server answers over TCP, but not over UDP: something blocks UDP port 53." }
    elseif ($State -eq 'closed') { $text = "The computer $Server is there, but it is no DNS server: nothing listens on UDP port 53." }
    elseif ($State -eq 'noway') { $text = "This computer has no way to the DNS server ${Server}: no gateway or route leads there." }
    $v6 = $Server -like '*:*'
    if ($v6) { $text += ' The check of Microsoft asks only the IPv4 servers. But Windows asks this one too, and waits for it.' }
    Add-Finding $(if ($v6 -or $script:Way) { 'NOTE' } else { 'FAIL' }) $text $cause $Server
}

# These zones lie on the way of names of the list, and companies make private zones with the same names. In public DNS the holder is
# always Microsoft. So a server that names another holder has a private zone: names in it are missing sooner or later.
$ArcZones = 'privatelink.his.arc.azure.com', 'privatelink.guestconfiguration.azure.com', 'privatelink.dp.kubernetesconfiguration.azure.com'
$MoreZones = 'privatelink.azure.com', 'privatelink.monitor.azure.com', 'privatelink.obo.arc.azure.com'
function Test-PrivateZone([string]$Server, $Rows) {
    $got = Send-DnsAsk $Server @($ArcZones + $MoreZones | ForEach-Object { @{ Name = $_; Type = 'SOA' } })
    foreach ($g in $got) {
        $own = @($g.Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq 6 -and $_.Name -eq $g.Name })[0]
        if (-not $own -or $own.Value -match $PublicHolder) { continue }
        # When names are missing in it, the lines above say so already.
        if (@($Rows | Where-Object { $_.State -ne 'OK' -and $_.Trail.Zone -eq $g.Name }).Count) { continue }
        $text = "The DNS server $Server has a private zone $($g.Name), held by $($own.Value). No name is missing in it now."
        if ($g.Name -in $ArcZones) { $text += ' But Azure Local does not support a private link for Azure Arc.' }
        Add-Note $text 'dns-zone' $Server
    }
}

# What one server got right, and every fault once: names with the same reason stand together.
function Show-NameResult([string]$Server, $Rows, $Tcp) {
    $slow = [int]($Rows | ForEach-Object { $_.Ms } | Measure-Object -Maximum).Maximum
    $bad = @($Rows | Where-Object { $_.State -ne 'OK' })
    if (-not $bad.Count) { Add-Ok "The DNS server $Server gives a right address for all $($Rows.Count) names. The slowest one took $slow ms." }
    else {
        $hard = [bool]@($bad | Where-Object { $_.State -eq 'FAIL' }).Count
        $text = "The DNS server $Server gives a right address for $($Rows.Count - $bad.Count) of $($Rows.Count) names."
        Write-Marked $(if ($hard) { 'FAIL  ' } else { 'NOTE  ' }) $text $(if ($hard) { 'Red' } else { 'Yellow' })
        foreach ($g in @($bad | Group-Object State, Cause, Why | Sort-Object { $_.Group[0].State }, { -$_.Count })) {
            $one = $g.Group[0]
            $text = "${Server}: $(Get-NameText $g.Group): $($one.Why)."
            $null = $Findings.Add([pscustomobject]@{ Part = $script:PartNo; State = $one.State; Text = $text; Cause = $one.Cause; Item = $Server })
            Write-Marked '        ' $text $(if ($one.State -eq 'FAIL') { 'Red' } else { 'Yellow' })
        }
    }
    if ($Tcp.State -ne 'answer') { Add-Note "The DNS server $Server answers over UDP, but not over TCP port 53. Long answers need TCP." 'dns-tcp' $Server }
    if ($slow -gt 5000) { Add-Note "The DNS server $Server needed up to $slow ms for one name. Windows waits only a few seconds." 'dns-fail' $Server }
}
# One name with the place where it breaks, or the first names of many.
function Get-NameText($Rows) {
    $t = $Rows[0].Trail
    if ($Rows.Count -eq 1) { return "$($Rows[0].Name)$(if (-not $t.Good -and $t.At -ne $Rows[0].Name) { " breaks at $($t.At)" })" }
    return "$(Get-Many $Rows.Count 'name') ($(Get-Some @($Rows | ForEach-Object { $_.Name })))"
}

# Asks an address where nobody can be: 192.0.2.53 is reserved for examples in books. When an answer comes all the same, a device
# on the way answers DNS questions itself. Then a repair on the DNS server may never reach this node.
$NobodyIp = '192.0.2.53'
function Test-NameCaught {
    $said = Send-DnsList $NobodyIp @(@{ Name = 'microsoft.com'; Type = 'A' }) $DnsWait[0]
    $script:Caught = $said[0].State -eq 'answer'
    if (-not $script:Caught) { return }
    Add-Note 'A device between this node and the DNS servers answers DNS questions itself, whatever address is asked.' 'dns-caught'
}

# How Windows itself looks up the names, as the check of Microsoft does it. Its own memory, its rules (NRPT) and the hosts file come
# before every DNS server.
function Get-WindowsAnswer([string[]]$Names) {
    $null = [System.Threading.ThreadPool]::SetMinThreads(64, 64)     # every lookup waits in a thread of its own
    $tasks = @(foreach ($n in $Names) { [System.Net.Dns]::GetHostAddressesAsync($n) })
    $time = [System.Diagnostics.Stopwatch]::StartNew()
    while ($time.ElapsedMilliseconds -lt 30000 -and @($tasks | Where-Object { -not $_.IsCompleted }).Count) { Start-Sleep -Milliseconds 50 }
    $out = @{}
    for ($i = 0; $i -lt $Names.Count; $i++) {
        $out[$Names[$i]] = @(if ("$($tasks[$i].Status)" -eq 'RanToCompletion') { $tasks[$i].Result | ForEach-Object { "$_" } })
    }
    return $out
}
function Test-WindowsLookup($List, [bool]$Public) {
    if ($Public) { $List = @($List | Where-Object { $_.Need -ne 'asked' }) }          # Windows could ask the public server for them
    $right = @{}
    foreach ($r in $NameRows) { if (-not $right.ContainsKey($r.Name)) { $right[$r.Name] = $r.Trail.Ips } }
    foreach ($r in @($NameRows | Where-Object { $_.State -ne 'OK' })) { $right.Remove($r.Name) }
    $names = @($List | ForEach-Object { $_.Name } | Where-Object { $right.ContainsKey($_) })
    if (-not $names.Count) { return }                                  # no server knows a name: Windows cannot be better
    $said = Get-WindowsAnswer $names
    $gone = @($names | Where-Object { -not $said[$_].Count })
    $odd = { param($Ips) [bool]@($Ips | Where-Object { Test-OddIp $_ }).Count }
    $else = @($names | Where-Object { (& $odd $said[$_]) -and -not (& $odd $right[$_]) })
    if (-not $gone.Count -and -not $else.Count) { Add-Ok "Windows itself finds these names too ($($names.Count))."; return }
    $add = if ($script:Way) { ${function:Add-Note} } else { ${function:Add-Fail} }
    if ($gone.Count) {
        $old = @(Get-DnsClientCache @Quiet | Where-Object { $_.Entry -in $gone -and [int]$_.Status -ne 0 } |
                ForEach-Object { $_.Entry } | Select-Object -Unique)
        $text = "Windows on this node does not find $(Get-Many $gone.Count 'name') that the DNS servers know: "
        $text += "$(Get-Some $gone)."
        if ($old.Count) { $text += " For $($old.Count) of them Windows remembers an old answer." }
        & $add $text 'dns-client'
    }
    if ($else.Count) {
        $text = "Windows on this node leads $(Get-Many $else.Count 'name') to another place than the DNS servers: "
        $text += "$($else[0]) = $($said[$else[0]] -join ', ')."
        $lines = @(Get-HostsLine | Where-Object { @($_.Names | Where-Object { $_ -in $else }).Count } | ForEach-Object { $_.No })
        if ($lines.Count) { $text += " Its hosts file says so in line $($lines -join ', ')." }
        & $add $text 'dns-client'
    }
    $rules = @(Get-DnsClientNrptPolicy -Effective @Quiet | ForEach-Object { $_.Namespace } | Where-Object { $_ } | Select-Object -Unique)
    if ($rules.Count) { Write-Say "Rules on this node send some names to certain DNS servers (NRPT): $(@($rules | Select-Object -First 6) -join ', ')" }
}

# Your own domain. The check before the deployment asks every DNS server for the name of the domain itself. The join asks for the
# domain controllers. Old entries for the node or the cluster stand in the way: the cluster cannot write its own over them.
function Get-DomainName {
    if ($Domain) { return $Domain }
    $me = Get-CimInstance Win32_ComputerSystem @Quiet
    if ($me.PartOfDomain) { return $me.Domain }
}
function Test-NameDomain([string[]]$Servers, [bool]$Same) {
    $name = Get-DomainName
    if (-not $name) { Write-Say 'Your domain was not tested. The deployment needs it on every DNS server. Give its name with -Domain contoso.com.'; return }
    $mine = @(if ($Same) { Get-NetIPAddress -AddressFamily IPv4 @Quiet | ForEach-Object { $_.IPAddress } })
    foreach ($s in @($Servers | Where-Object { $_ -notin $NameDead -or $_ -in $NameBlind })) {
        if ($s -notmatch $OpenDns) { Test-DomainOn $s $name $mine; continue }
        Add-Fail "The DNS server $s is a public one. It cannot know your domain $name, so it was not asked for it." 'dns-domain' $s
    }
}
function Test-DomainOn([string]$Server, [string]$Name, [string[]]$Mine) {
    $asks = @(@{ Name = $Name; Type = 'A' }, @{ Name = "_ldap._tcp.dc._msdcs.$Name"; Type = 'SRV' }, @{ Name = "$env:COMPUTERNAME.$Name"; Type = 'A' },
        @{ Name = "no-such-name-$(Get-Random -Maximum 99999).$Name"; Type = 'A' })
    if ($ClusterName) { $asks += @{ Name = "$ClusterName.$Name"; Type = 'A' } }
    $got = Send-DnsAsk $Server $asks
    $row = {
        param($No, $Type)
        @($got[$No].Reply.Rows | Where-Object { $_.Part -eq 1 -and $_.Type -eq $Type } | ForEach-Object { $_.Value } | Select-Object -Unique)
    }
    # A big domain has a long list of domain controllers. It does not fit into UDP.
    if (@($got[0], $got[1] | Where-Object { $_.State -eq 'cut' }).Count) {
        Add-Fail "The DNS server $Server knows the domain $Name, but its answer is too long for UDP, and it does not answer over TCP port 53." 'dns-tcp' $Server
        return
    }
    $dc = @(& $row 1 33)
    $code = {
        param($No)
        if ($got[$No].State -ne 'answer') { return $got[$No].State }
        if ($got[$No].Reply.Code -eq 'NOERROR') { 'no entry' } else { $got[$No].Reply.Code }
    }
    $miss = @(if (-not @(& $row 0 1).Count) { "the name $Name itself ($(& $code 0))" }
        if (-not $dc.Count) { "its domain controllers (_ldap._tcp.dc._msdcs.$Name, $(& $code 1))" })
    if ($miss.Count) { Add-Fail "The DNS server $Server does not know $($miss -join ' and ')." 'dns-domain' $Server; return }
    $trails = Get-DnsTrail $Server @($dc | Select-Object -First 16)
    $lost = @($trails | Where-Object { -not $_.Good } | ForEach-Object { $_.Name })
    if ($lost.Count) { Add-Note "The DNS server $Server knows the domain $Name, but gives no address for: $($lost -join ', ')." 'dns-domain' $Server }
    else { Add-Ok "The DNS server $Server knows the domain $Name and its $($dc.Count) domain controllers." }
    $any = @(& $row 3 1)
    if ($any.Count) {
        Add-Note "The DNS server $Server gives the address $($any[0]) for every name in $Name, also for one that nobody made (entry *)." 'dns-own' $Server
        return
    }
    $node = @(& $row 2 1)
    if ($Mine.Count -and $node.Count -and -not @($node | Where-Object { $_ -in $Mine }).Count) {
        $text = "The DNS server $Server has an old entry for this node: $env:COMPUTERNAME = $($node -join ', ')."
        Add-Note "$text The node does not have this address." 'dns-own' $Server
    }
    if (-not $ClusterName) { return }
    $cluster = @(& $row 4 1)
    if ($cluster.Count) {
        $text = "The DNS server $Server has an entry for the cluster already: $ClusterName = $($cluster -join ', ')."
        Add-Note "$text It must be the address that the new cluster gets." 'dns-own' $Server
    }
    else { Add-Ok "The DNS server $Server has no old entry for the cluster $ClusterName. Only a deployment without a domain needs one before it starts." }
}
#endregion

#region PART 2: ITS FILES =============================================================================================
# DNS-Names.txt        the whole list: every name, the domains behind them, and the way of each name
# DNS-Names.csv        one row for every name, with the answer of every DNS server
# DNS-To-Ask-For.txt   only when something fails: where it breaks, and how the DNS team sees and repairs it
#
# The domains in which all names and all their aliases lie, read on 23 December 2026. A DNS filter must let them through.
$NameDomains = ('aka.ms akadns.net akahost.net akamai.net akamaiedge.net akamaized.net a-msedge.net arc-msedge.net arm-msedge.net azcr.io azure.com ' +
    'azure.net azurecr.io azureedge.net azurefd.net azurewebsites.net cloudapp.net cloudflare.net cloudfront.net digicert.com edgekey.net edgesuite.net ' +
    'fastly.net fb-t-msedge.net globalsign.com globalsigncdn.com impervadns.net mcr-msedge.net microsoft.com microsoftmetrics.com ' +
    'microsoftonline.com msftcloudes.com msftconnecttest.com msidentity.com oneget.org p-dc-msedge.net p-msedge.net powershellgallery.com ' +
    'symantec.com symcd.com tm-azurefd.net t-msedge.net trafficmanager.net visualstudio.com waconazure.com windows.com windows.net ' +
    'windowsupdate.com') -split ' '

# The best way that is known for a name: the one of public DNS, or that of a server that answered well.
function Get-BestTrail([string]$Name) {
    if ($Outside[$Name] -and $Outside[$Name].Good) { return $Outside[$Name] }
    $rows = @($NameRows | Where-Object { $_.Name -eq $Name })
    return @(@($rows | Where-Object { $_.State -eq 'OK' }) + $rows | ForEach-Object { $_.Trail })[0]
}
# A server that gives no answer is a fault of its own. It makes a name bad only when no other server gave an address for it.
function Get-NameTable {
    $servers = @(Get-TestedServer)
    foreach ($item in $NameItems) {
        $mine = @($NameRows | Where-Object { $_.Name -eq $item.Name })
        $bad = @($mine | Where-Object { $_.State -ne 'OK' } | Sort-Object State)[0]
        $result = if ($bad) { $bad.State } elseif ($mine.Count) { 'OK' } elseif ($NameDead.Count -and -not $script:Way) { 'FAIL' } else { 'NOTE' }
        $row = [ordered]@{ Result = $result; Name = $item.Name; NeededFor = $NeedShort[$item.Need]; Port = $item.Port }
        foreach ($s in $servers) {
            $row[$s] = $(if ($s -in $NameBlind) { 'the server finds out no name' } elseif ($s -in $NameDead) { 'the server gives no answer' }
                else { 'not asked: a public server' })
        }
        foreach ($m in $mine) { $row[$m.Server] = $(if ($m.State -eq 'OK') { $m.Trail.Ips -join ' ' } else { $m.Why }) }
        $row.BreaksAt = "$(if ($bad -and -not $bad.Trail.Good) { $bad.Trail.At })"
        $row.Zone = "$($bad.Trail.Zone)"
        $row.HeldBy = "$($bad.Trail.Holder)"
        $row.WholeWay = "$((Get-BestTrail $item.Name).Way -join ' > ')"
        [pscustomobject]$row
    }
}

function Get-NameListText {
    $items = $NameItems
    $ways = @(@(foreach ($i in $items) { Get-BestTrail $i.Name }) | Where-Object { $_ })
    # Only ways that end well: the way to a filter must not stand among the domains that the filter lets through.
    $good = @($NameRows | Where-Object { $_.State -eq 'OK' } | ForEach-Object { $_.Trail }) + @($Outside.Values | Where-Object { $_.Good })
    $far = @($good | ForEach-Object { $_.Way } | Where-Object { $_ -like '*.*' } | ForEach-Object { $_.Split('.')[-2..-1] -join '.' })
    'WHAT AN AZURE LOCAL NODE MUST BE ABLE TO LOOK UP IN DNS, REGION EAST US'
    "Made by Test-AzLocalConnectivity.ps1 1.1.0 on $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm')) UTC."
    ''
    "1. THE NAMES ($($items.Count)). Every DNS server of every node must give an address for each of them."
    foreach ($need in $NeedShort.Keys) {
        $some = @($items | Where-Object { $_.Need -eq $need } | Sort-Object Name)
        if ($some.Count) { ''; "   $($NeedShort[$need]):"; $some | ForEach-Object { "      $($_.Name)" } }
    }
    ''
    '   Azure gives the nodes more names below these at any time:'
    @(Get-AllRule | Where-Object { $_.To -like '*[*]*' } | ForEach-Object { "      $($_.To)" } | Select-Object -Unique | Sort-Object)
    ''
    '2. THE DOMAINS BEHIND THEM. Most names are an alias for other names, and Microsoft changes those at any time. So a DNS filter'
    '   must let through these domains, each with everything below it:'
    @($NameDomains + $far | Sort-Object -Unique | ForEach-Object { "      $_" })
    ''
    '3. PRIVATE ZONES HIDE NAMES. A DNS server that holds a zone answers for it alone. What is missing in the zone does not exist for'
    '   the nodes. Azure Local does not support an Azure Arc private link scope. So the DNS servers of the nodes must not hold these'
    '   zones, and must not forward them to a private DNS zone in Azure:'
    @($ArcZones | ForEach-Object { "      $_" })
    '   Names of the list also lead into these. When your DNS holds one of them, look that nothing is missing in it:'
    @($MoreZones | ForEach-Object { "      $_" })
    ''
    '4. YOUR OWN DOMAIN. Every DNS server of the nodes must also know:'
    '      contoso.com                          the name of your domain itself (A)'
    '      _ldap._tcp.dc._msdcs.contoso.com     the domain controllers (SRV), and the address of each of them (A)'
    '   Old entries (A) for the names of the nodes and of the new cluster must be gone, or show the right address.'
    ''
    '5. THE WAY OF EVERY NAME, as it was on this day'
    if (-not $ways.Count) { '   No DNS server gave an answer, so it is not known.' }
    foreach ($w in $ways) { ''; "   $($w.Name)"; Get-WayText $w }
}
# The way of a name after its first name, one step in a line, and the addresses at its end.
function Get-WayText($Trail) {
    @($Trail.Way | Select-Object -Skip 1 | ForEach-Object { "      > $_" })
    if ($Trail.Good) { "      = $($Trail.Ips -join ', ')" } else { "      here it breaks: $($Trail.Code)" }
}

# How the DNS team sees one fault on its own server, and what repairs it. The commands are those of a Windows DNS server.
function Get-NameHelp($Rows) {
    $Row = $Rows[0]
    $at = $Row.Trail.At
    $server = $Row.Server
    $apart = 'Give the nodes DNS servers without this zone. Microsoft asks for that when a company uses private links for Azure Arc.'
    $filter = 'A DNS filter hides the name (in the firewall, or as a service). Let it through, and the domains in part 2 of DNS-Names.txt.'
    $forward = "Resolve-DnsName $at -Type A -DnsOnly -Server <address of the forwarder>"
    if ($Row.Item.Need -eq 'asked') {
        return @{ See = "Resolve-DnsName $at -DnsOnly -Server $server", 'Get-DnsServerZone'
            Do = 'Check how the name is written.', 'Add it to its zone, or forward the zone to a DNS server that knows it.' }
    }
    switch ($Row.Cause) {
        'dns-zone' { return (Get-ZoneHelp $Rows $apart) }
        'dns-private' { return @{ See = "Resolve-DnsName $($Row.Name) -DnsOnly -Server $server", 'Get-DnsServerZone'; Do = , $apart } }
        'dns-tcp' {
            return @{ See = , "Test-NetConnection $server -Port 53"
                Do = , 'Allow port 53 over TCP, from the node to this server and from this server to its forwarders.' }
        }
        'dns-refuse' {
            return @{ See = 'Get-DnsServerRecursion', 'Get-DnsServerQueryResolutionPolicy', 'Get-DnsServerForwarder'
                Do = , "Allow $script:From to ask this server for names of the internet (recursion), and set forwarders." }
        }
        { $_ -in 'dns-fail', 'dns-flap' } {
            $signed = if ($Row.Trail.Signed) { 'It rejects a signature (DNSSEC): check its clock, and whether the forwarder passes signatures on.' }
            return @{ See = 'Get-DnsServerForwarder', 'Test-DnsServer -IPAddress <address of the forwarder> -Context Forwarder', $forward
                Do = 'This server must reach every one of its forwarders on port 53, UDP and TCP. Take one out that does not answer.', $filter, $signed }
        }
    }
    return @{ See = 'Get-DnsServerForwarder', $forward; Do = $filter, 'Or the server remembers an old answer: Clear-DnsServerCache -Force' }
}
# A private zone that does not hold the names. The quick way copies the missing entries from public DNS into the zone.
function Get-ZoneHelp($Rows, [string]$Apart) {
    $zone = $Rows[0].Trail.Zone
    $azure = $Rows[0].Trail.Holder -match 'azureprivatedns\.net$'
    $look = "Get-DnsServerZone -Name '$zone' | Format-List ZoneName, ZoneType, MasterServers"
    if ($zone -eq '.') {
        return @{ See = , $look; Do = , 'Take the zone "." away from this server, and set forwarders. With this zone it never asks another server.' }
    }
    $new = @(foreach ($r in $Rows) { Get-NewEntry $r $azure }) | Select-Object -Unique
    if ($azure) {
        $help = @{ See = "$look     (a conditional forwarder to Azure?)", "In the Azure portal: Private DNS zones > $zone > Recordsets"; Run = $new
            Do = $Apart, 'Or, in the Azure portal: Private DNS zones > this zone > Virtual network links > your link > "Enable fallback to internet".',
                'Or, when nobody needs the zone: take away the conditional forwarder that leads to it.' }
        if ($new) { $help.Do += 'Or, as a quick way for today, add the missing names to this zone in the portal. Their goals can change at any time.' }
        return $help
    }
    $help = @{ See = $look, "Get-DnsServerResourceRecord -ZoneName '$zone'"; Run = $new
        Do = $Apart, 'Or, when nobody needs the zone: take it away, or the conditional forwarder that leads to it.' }
    if ($new) { $help.Do += 'Or, as a quick way for today, add the missing names on the server that holds the zone. Their goals can change at any time.' }
    return $help
}
# The entry that is missing in a private zone: for the portal of Azure, or as a command for a Windows DNS server.
function Get-NewEntry($Row, [bool]$Azure) {
    $next = Get-NextName $Row
    $leaf = $Row.Trail.At -replace "\.?$([regex]::Escape($Row.Trail.Zone))$", ''
    if (-not $next -or -not $leaf) { return }
    if ($Azure) { return "$leaf   CNAME   $next" }
    return "Add-DnsServerResourceRecordCName -ZoneName '$($Row.Trail.Zone)' -Name '$leaf' -HostNameAlias '$next'"
}
# The name that public DNS gives as the next one, after the place where the way breaks.
function Get-NextName($Row) {
    $there = $Outside[$Row.Name]
    if (-not $there -or -not $there.Good) { return '' }
    $i = [array]::IndexOf([string[]]$there.Way, [string]$Row.Trail.At)
    if ($i -lt 0 -or $i + 1 -ge $there.Way.Count) { return '' }
    return $there.Way[$i + 1]
}

function Get-DnsText {
    $bad = @($NameRows | Where-Object { $_.State -eq 'FAIL' })
    'To the DNS team: what Azure Local needs from your DNS servers, and what they do not give now'
    "Tested on $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm')) UTC from $env:COMPUTERNAME, address $script:From. Every name was asked three times."
    'The deployment of Azure Local stops until every DNS server of the node gives a right address for every name.'
    $known = @($bad | ForEach-Object { $_.Name } | Select-Object -Unique | Where-Object { $Outside[$_].Good })
    if ($known.Count) { "In public DNS, $($known.Count) of the names that fail here do have an address today." }
    $n = 0
    foreach ($g in @($bad | Group-Object Server, Cause, Why)) { $n++; Get-DnsCase $n $g.Group }
    $other = @(Get-DnsOther)
    if ($other.Count) { ''; ''; $(if ($n) { 'ALSO SEEN' } else { 'WHAT IS WRONG' }); @($other | ForEach-Object { "   - $($_.Text)" }) }
    if ($NameBlind.Count) {
        ''
        "   A server that finds out nothing ($($NameBlind -join ', ')). To see why, in PowerShell on this server:"
        '      Get-DnsServerForwarder'
        '      Test-DnsServer -IPAddress <address of the forwarder> -Context Forwarder'
        '   To repair it: the server must reach every one of its forwarders on port 53, UDP and TCP. Take one out that does not answer.'
    }
    ''
    ''
    'AFTER THE REPAIR'
    '   On the DNS server:   Clear-DnsServerCache -Force       it forgets its old answers'
    '   On the node:         Clear-DnsClientCache'
    '   Then test again:     powershell -ExecutionPolicy Bypass -File Test-AzLocalConnectivity.ps1 -Part 2'
    ''
    'YOU CAN RUN THIS TEST YOURSELF, on any Windows PC or on the DNS server. There it also reads its zones and tests its forwarders:'
    "   powershell -ExecutionPolicy Bypass -File Test-AzLocalConnectivity.ps1 -Part 2 -DnsServer $(@(Get-TestedServer) -join ',')"
    '   It is at https://github.com/iris-luca/azure-local-connectivity-test. The whole list of names and domains is in DNS-Names.txt.'
}
function Get-TestedServer { @($NameRows | ForEach-Object { $_.Server }) + $NameDead | Select-Object -Unique }
function Get-DnsOther {
    $keys = 'dns-dead', 'dns-domain', 'dns-own', 'dns-tcp', 'dns-caught'
    $whole = { param($f) $f.State -eq 'NOTE' -and $f.Cause -eq 'dns-zone' }                # a private zone in which nothing is missing yet
    @($Findings | Where-Object { $_.Part -eq 2 -and $_.State -ne 'OK' -and
            ($_.Cause -in $keys -or $_.Item -eq 'role' -or ($_.Cause -eq 'dns-fail' -and $_.Item -in $NameBlind) -or (& $whole $_)) })
}
function Get-DnsCase([int]$No, $Rows) {
    $one = $Rows[0]
    $t = $one.Trail
    $there = $Outside[$one.Name]
    $help = Get-NameHelp $Rows
    ''
    ''
    "$No. DNS SERVER $($one.Server): $($Rows.Count) $(if ($Rows.Count -eq 1) { 'NAME' } else { 'NAMES' })"
    @($Rows | ForEach-Object { "      $($_.Name)" })
    "   What is wrong: $($one.Why)."
    if ($t.Zone) { "   Who said so: the zone $($t.Zone), held by $($t.Holder). The server may remember this for $($t.Left) seconds." }
    "   The way of $($one.Name) on this server:"
    Get-WayText $t
    if ($there -and $there.Good) { '   The same way in public DNS:'; Get-WayText $there }
    '   To see it, in PowerShell on the DNS server:'
    @($help.See | ForEach-Object { "      $_" })
    '   To repair it:'
    @($help.Do | Where-Object { $_ } | ForEach-Object { "      - $_" })
    @($help.Run | Where-Object { $_ } | ForEach-Object { "        $_" })
}

function Test-DnsAsk { return [bool](@($NameRows | Where-Object { $_.State -eq 'FAIL' }).Count -or @(Get-DnsOther).Count) }
function Save-NameFiles([string]$Place) {
    if (-not $NameItems.Count) { return }
    Save-Table @(Get-NameTable) (Join-Path $Place 'DNS-Names.csv')
    Set-Content -LiteralPath (Join-Path $Place 'DNS-Names.txt') -Value @(Get-NameListText) -Encoding UTF8
    if (Test-DnsAsk) { Set-Content -LiteralPath (Join-Path $Place 'DNS-To-Ask-For.txt') -Value @(Get-DnsText) -Encoding UTF8 }
}

# One line for every run and every server, in a file beside the folders of the runs. So a repair can be followed: which names are
# good again, and which ones are new.
# When it is open in Excel, it cannot be written: this must not end the test.
function Save-NameHistory([string[]]$Servers) {
    $file = Join-Path $Folder 'DNS-History.csv'
    try { Add-NameHistory $file $Servers }
    catch { Write-Say "This run does not stand in DNS-History.csv, because the file cannot be read or written: $(Get-ErrorText $_)" }
}
function Add-NameHistory([string]$File, [string[]]$Servers) {
    $there = [bool](Get-Item -LiteralPath $File @Quiet).Length
    $old = @(if ($there) { Import-Csv -LiteralPath $File })
    $names = @($NameItems | ForEach-Object { $_.Name })
    $rows = @(foreach ($s in $Servers) {
            $bad = @($NameRows | Where-Object { $_.Server -eq $s -and $_.State -ne 'OK' } | ForEach-Object { $_.Name })
            if ($s -in $NameDead) { $bad = $names }
            $last = @($old | Where-Object { $_.Server -eq $s })[-1]
            if ($last) { Show-NameHistory $s $last $bad $names }
            [pscustomobject]@{ Time = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'); Node = $env:COMPUTERNAME; Server = $s; Names = $names.Count
                Good = $names.Count - $bad.Count; NoRightAddress = $bad -join ' ' }
        })
    $lines = @($rows | ConvertTo-Csv @NoType | Select-Object -Skip ([int]$there))            # the names of the columns stand there already
    Add-Content -LiteralPath $File -Value $lines -Encoding UTF8
}
function Show-NameHistory([string]$Server, $Last, [string[]]$Bad, [string[]]$Names) {
    $was = @($Last.NoRightAddress -split ' ' | Where-Object { $_ -and $_ -in $Names })
    $mended = @($was | Where-Object { $_ -notin $Bad })
    $new = @($Bad | Where-Object { $_ -notin $was })
    if (-not $was.Count -and -not $Bad.Count) { return }
    $some = { param($List) if ($List.Count) { " ($(Get-Some $List 3))" } }
    Write-Say ("${Server}, compared with $($Last.Time): good again: $($mended.Count)$(& $some $mended), " +
        "new faults: $($new.Count)$(& $some $new), still without a right address: $($Bad.Count - $new.Count).")
}
#endregion

#region PART 2: -FIX AND -WATCHMINUTES ================================================================================
# -Fix repairs what is wrong on this node itself. Every change is shown as a command, and it is done only after a yes. The command
# that takes it back goes into DNS-Undo.ps1 first. The script never changes a DNS server: DNS-To-Ask-For.txt is for its team.
function Get-NameFix($Places) {
    if (@($Findings | Where-Object { $_.Part -eq 2 -and $_.State -ne 'OK' }).Count) {
        @{ Text = 'Clear the memory of the DNS client. Windows forgets its old answers.'; Run = 'Clear-DnsClientCache'; Back = '' }
    }
    Get-HostsFix
    if (Test-Member) {
        Write-Say 'This node is part of a cluster, so its DNS servers stay: Microsoft does not support a change after the deployment.'
        return
    }
    $set = { param($Index, $To) "Set-DnsClientServerAddress -InterfaceIndex $Index -ServerAddresses $(@($To | ForEach-Object { "'$_'" }) -join ', ')" }
    $none = { param($Index) "Set-DnsClientServerAddress -InterfaceIndex $Index -ResetServerAddresses" }
    $main = @($Places | Where-Object { $_.Gate -and $_.Family -eq 'IPv4' })
    foreach ($g in @($Places | Where-Object { -not $_.Gate -and $_.Family -eq 'IPv4' -and $main.Count } | Group-Object Index)) {
        @{ Text = "Take the DNS servers off the port $($g.Group[0].Port). It has no gateway."; Run = (& $none $g.Name)
            Back = (& $set $g.Name @($g.Group | ForEach-Object { $_.Server })) }
    }
    $want = @(Get-WantedServer $main)
    if (-not $want.Count) { return }
    $ways = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 @Quiet | ForEach-Object { $_.ifIndex })
    $index = @(@($main | ForEach-Object { $_.Index }) + $ways)[0]
    if (-not $index) { return }
    $old = @($main | Where-Object { $_.Index -eq $index } | ForEach-Object { $_.Server })
    $text = "Set the DNS servers of the port with the gateway to: $($want -join ', '). Before: $(if ($old.Count) { $old -join ', ' } else { 'none' })."
    if (-not (Get-DomainName)) { $text += ' Nobody has tested whether they know your domain: -Domain contoso.com does that.' }
    @{ Text = $text
        Run = "$(& $set $index $want); Clear-DnsClientCache"
        Back = $(if ($old.Count -and -not (Test-DhcpDns $index)) { & $set $index $old } else { & $none $index }) }
}
# The lines of the hosts file that hold nothing but names of Microsoft. A line with a name of your own as well is left to you. The file
# is read and written byte by byte (28591 = one character for every byte), so nothing else in it changes, whatever its characters are.
function Get-HostsFix {
    $lines = @(Get-HostsLine | Where-Object { $_.Theirs.Count })
    foreach ($m in @($lines | Where-Object { $_.Theirs.Count -lt $_.Names.Count })) {
        Write-Say "Line $($m.No) of the hosts file has a name of Microsoft and one of your own. Mend it by hand: $($m.Text)"
    }
    $lines = @($lines | Where-Object { $_.Theirs.Count -eq $_.Names.Count })
    if (-not $lines.Count) { return }
    if (([System.IO.File]::ReadAllBytes($HostsFile)[0..1] -join ' ') -in '255 254', '254 255') {
        Write-Say 'The hosts file is saved as Unicode (UTF-16). Save it as plain text, then -Fix can mend its lines.'
        return
    }
    $copy = Join-Path $script:Place 'hosts.before'
    @{ Text = 'Take these lines out of the hosts file. They lead names of Microsoft to a fixed address:'
        More = @($lines | ForEach-Object { "$($_.No): $($_.Text)" })
        Back = "Copy-Item -LiteralPath '$copy' -Destination '$HostsFile' -Force"
        Run = "Copy-Item -LiteralPath '$HostsFile' -Destination '$copy'; `$e = [Text.Encoding]::GetEncoding(28591); `$n = 0; " +
            "`$all = [regex]::Matches(`$e.GetString([IO.File]::ReadAllBytes('$copy')), '[^\r\n]*(\r\n|\r|\n|\z)'); " +
            "`$rest = @(`$all | Where-Object { `$n++; `$n -notin $(@($lines | ForEach-Object { $_.No }) -join ', ') } | ForEach-Object { `$_.Value }); " +
            "[IO.File]::WriteAllBytes('$HostsFile', `$e.GetBytes(-join `$rest))" }
}
# Is this node part of a cluster? It is one also when its cluster service is stopped: then the service still starts by itself, or
# the database of the cluster lies on the disk.
function Test-Member {
    $service = Get-Service ClusSvc @Quiet
    if (-not $service) { return $false }
    if ("$($service.Status)" -ne 'Stopped' -or "$($service.StartType)" -ne 'Disabled') { return $true }
    return Test-Path -LiteralPath (Join-Path $env:SystemRoot 'Cluster\CLUSDB')
}
# Did the DNS servers of a port come from DHCP? Then the way back is to forget the ones that were typed, not to type the old ones.
function Test-DhcpDns([int]$Index) {
    $id = (Get-NetAdapter -InterfaceIndex $Index @Quiet).InterfaceGuid
    if (-not $id) { return $false }
    $set = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$id" @Quiet
    return -not $set.NameServer -and [bool]$set.DhcpNameServer
}
# The DNS servers that the port should have: those of -DnsServer, else the old ones without the dead ones. They are set only when every
# one of them is without a fault: it gives a right address for every name, it knows your domain, and it is no public one.
function Get-WantedServer($Main) {
    $now = @($Main | ForEach-Object { $_.Server } | Select-Object -Unique)
    $alive = @($NameRows | ForEach-Object { $_.Server }) + @(if ($script:Way) { $NameBlind })      # with a proxy, your domain is enough
    $want = @(if ($DnsServer.Count) { $DnsServer } else { $now | Where-Object { $_ -in $alive } })
    if (-not $want.Count -or ($now -join ' ') -eq ($want -join ' ')) { return }
    $sick = @($Findings | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Item })
    $bad = @($want | Where-Object { $_ -notin $alive -or $_ -in $sick -or $_ -match $OpenDns })
    if (-not $bad.Count) { return $want }
    if ($DnsServer.Count) { Write-Say "The servers of -DnsServer are not set on this node, because they have faults of their own: $($bad -join ', ')" }
    else { Write-Say "The dead server stays in the settings for now, because the others have faults of their own: $($bad -join ', ')" }
}

function Invoke-NameFix($Places) {
    if (-not $script:IsAdmin) { Write-Say '-Fix works only in PowerShell as Administrator. Nothing was changed.'; return $false }
    # The service alone counts, also when it is stopped or its commands are missing: a domain controller is no node.
    if (Get-Service DNS @Quiet) { Write-Say '-Fix repairs the settings of a node. This computer is a DNS server, so nothing was changed.'; return $false }
    $fixes = @(Get-NameFix $Places)
    if (-not $fixes.Count) { Write-Say '-Fix: there is nothing to repair on this node.'; return $false }
    $done = 0
    foreach ($f in $fixes) {
        Write-Host ''
        Write-Marked 'FIX   ' $f.Text 'Cyan'
        foreach ($m in @($f.More | Where-Object { $_ })) { Write-Marked '      ' "   $m" 'Cyan' }
        Write-Marked '      ' " $($f.Run)"
        $said = try { Read-Host '        Do this now? [y/N]' } catch { '' }
        if ("$said" -notmatch '^\s*(y|yes)\s*$') { Write-Marked '      ' 'It stays as it was.'; continue }
        try {
            if ($f.Back) { Add-Content -LiteralPath (Join-Path $script:Place 'DNS-Undo.ps1') -Value $f.Back -Encoding UTF8 }
            $null = & ([scriptblock]::Create($f.Run))
            $done++
            Write-Marked '      ' $(if ($f.Back) { 'Done. DNS-Undo.ps1 takes it back.' } else { 'Done.' })
        }
        catch { Write-Marked '      ' "This did not work: $(Get-ErrorText $_)" 'Red' }
    }
    Write-Host ''
    return [bool]$done
}

# -WatchMinutes looks up all names twice a minute and shows only what changes. So a fault that comes and goes is caught before the
# deployment meets it. Every change goes into DNS-Watch.csv at once: Ctrl+C loses nothing.
function Watch-Name([string[]]$Servers, $List, [double]$Seconds) {
    $file = Join-Path $script:Place 'DNS-Watch.csv'
    $end = [DateTime]::Now.AddSeconds($Seconds)
    Write-Host ''
    Write-Say "Watching these names until $($end.ToString('HH:mm')), twice a minute. Only changes are shown. Ctrl+C ends it: DNS-Watch.csv keeps them."
    $script:Unwritten = @()
    Add-WatchLine $file 'Time,Server,Name,Now,BreaksAt'
    $seen = [ordered]@{}
    $round = 0
    while ([DateTime]::Now -lt $end) {
        $round++
        $next = [DateTime]::Now.AddSeconds($WatchSeconds)
        foreach ($s in $Servers) { Watch-Server $s @(Get-AskList $s $List) $seen $file }
        while ([DateTime]::Now -lt $next -and [DateTime]::Now -lt $end) { Start-Sleep -Milliseconds 200 }
    }
    Show-Watch @($seen.Values) $round
    if ($script:Unwritten.Count) { Write-Say 'DNS-Watch.csv is open in another program, so some lines are missing in it. Screen.log has them all.' }
}
function Watch-Server([string]$Server, $List, $Seen, [string]$File) {
    $got = Get-DnsTrail $Server @($List | ForEach-Object { $_.Name }) $DnsWait[0..1]
    $state = Get-ServerState $Server $got
    $now = if (-not $state) { 'OK' } elseif ($state -eq 'blind') { 'the server finds out nothing' } else { 'the server is silent' }
    Add-Look $Seen $Server 'any name' $now 'any name' $File ([bool]$script:Way -or $Server -like '*:*')
    if ($state) { return }
    for ($i = 0; $i -lt $List.Count; $i++) {
        $t = $got[$i]
        $now = if (-not $t.Good) { $t.Code } elseif (Get-AddressReason $t $List[$i]) { "address $($t.Ips[0])" } else { 'OK' }
        Add-Look $Seen $Server $t.Name $now $t.At $File (Test-SoftItem $List[$i])
    }
}
# One look at one name. What has changed goes on the screen and into the file. Fell = how often a good name turned bad. Soft = the
# deployment does not need this name from this server: with a proxy, for example.
function Add-Look($Seen, [string]$Server, [string]$Name, [string]$Now, [string]$At, [string]$File, [bool]$Soft) {
    $key = "$Server|$Name"
    if (-not $Seen.Contains($key)) { $Seen[$key] = @{ Server = $Server; Name = $Name; Last = ''; Looks = 0; Bad = 0; Fell = 0; Soft = $Soft } }
    $w = $Seen[$key]
    $before = $w.Last
    $w.Last = $Now
    $w.Looks++
    if ($Now -ne 'OK') { $w.Bad++; if ($before -eq 'OK') { $w.Fell++ } }
    if ($Now -eq $before -or ($Now -eq 'OK' -and -not $before)) { return }
    $time = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')
    Add-WatchLine $File "$time,$Server,$Name,$Now,$At"
    $text = if ($Now -eq 'OK') { 'has a right address again' } else { "has no right address: $Now$(if ($At -ne $Name) { " at $At" })" }
    Write-Marked "$($time.Substring(11))  " "${Server}: $Name $text" $(if ($Now -eq 'OK') { 'Green' } else { 'Red' })
}
# A file that is open in Excel cannot be written. Then the lines wait for the next one, and the watch goes on.
function Add-WatchLine([string]$File, [string]$Line) {
    $script:Unwritten += $Line
    try { Add-Content -LiteralPath $File -Value $script:Unwritten -Encoding UTF8; $script:Unwritten = @() } catch { $null = $_ }
}
# The end of the watch. A name that was bad at first and good from then on was repaired. A name that turned bad is a fault: once is
# a note, more often stops a deployment, when it needs that name. A name that was bad all the time stands in the result of part 2 already.
function Show-Watch($Seen, [int]$Rounds) {
    $some = @($Seen | Where-Object { $_.Bad -and $_.Bad -lt $_.Looks })
    if (-not $some.Count) { Add-Ok "The answers stayed the same in all $Rounds rounds."; return }
    foreach ($g in @($some | Where-Object { -not $_.Fell } | Group-Object { $_.Server })) {
        $names = "$(Get-Many $g.Count 'name') ($(Get-Some @($g.Group | ForEach-Object { $_.Name })))"
        Add-Ok "$($g.Name) was repaired while it was watched: a right address again for $names. Test again: the result above is from before."
    }
    foreach ($g in @($some | Where-Object { $_.Fell } | Group-Object { "$($_.Server)|$($_.Bad)" })) {
        $one = $g.Group[0]
        $names = if ($g.Count -eq 1) { $one.Name } else { "$(Get-Many $g.Count 'name') ($(Get-Some @($g.Group | ForEach-Object { $_.Name })))" }
        $text = "While it was watched, $($one.Server) gave no right answer for $names in $($one.Bad) of $Rounds rounds."
        $hard = $one.Bad -gt 1 -and @($g.Group | Where-Object { -not $_.Soft }).Count
        if ($hard) { Add-Fail $text 'dns-flap' $one.Server } else { Add-Note $text 'dns-flap' $one.Server }
    }
}
$WatchSeconds = 30
#endregion

#region PART 2: ON THE DNS SERVER ITSELF ==============================================================================
# Started on a Windows DNS server, the script reads its settings as well. So it can say which of its own zones hides a name, and
# which of its forwarders does not know one. It only reads.
function Test-DnsRole {
    return "$((Get-Service DNS @Quiet).Status)" -eq 'Running' -and [bool](Get-Command Get-DnsServerZone @Quiet)
}
function Show-DnsRole($List) {
    $names = @($List | Where-Object { $_.Need -ne 'asked' } | ForEach-Object { $_.Name })
    try {
        $zones = @(Get-DnsServerZone | Where-Object { -not $_.IsReverseLookupZone -and $_.ZoneName -notin 'TrustAnchors', '..RootHints' })
        $ahead = Get-DnsServerForwarder
        $looks = [bool](Get-DnsServerRecursion).Enable
    }
    catch { Add-Note "The settings of this DNS server cannot be read: $(Get-ErrorText $_)"; return }
    $script:NameUsers = Get-NameUser
    if (-not $looks) { Add-RoleFail 'On this DNS server, recursion is switched off: it asks nobody for names of the internet.' 'dns-refuse' }
    foreach ($z in $zones) { Test-RoleZone $z $names }
    foreach ($ip in @($ahead.IPAddress | Where-Object { $_ })) { Test-RoleForwarder "$ip" $names '' }
    if (-not @($ahead.IPAddress).Count -or $ahead.UseRootHint) {
        Write-Say 'This DNS server also asks the servers of the internet itself (root hints). For that it needs port 53 to every address, UDP and TCP.'
    }
    if (-not (Get-Command Get-DnsServerQueryResolutionPolicy @Quiet)) { return }            # Windows Server 2012 R2 has none
    $rules = @(Get-DnsServerQueryResolutionPolicy @Quiet)
    if ($rules.Count) { Write-Say "This DNS server has $(Get-Many $rules.Count 'rule') of its own for questions: Get-DnsServerQueryResolutionPolicy" }
}
# With a proxy, the nodes do not need this server for names of Azure. Then a fault is only a note.
function Add-RoleFail([string]$Text, [string]$Cause) { Add-Finding $(if ($script:Way) { 'NOTE' } else { 'FAIL' }) $Text $Cause 'role' }

# Which names of the list lead over which other names? So a fault of an alias can be judged like the names that need it.
function Get-NameUser {
    $out = @{}
    $byName = @{}
    foreach ($i in $NameItems) { $byName[$i.Name] = $i }
    foreach ($t in @($NameRows | ForEach-Object { $_.Trail }) + @($Outside.Values) + @($NameItems | ForEach-Object { @{ Name = $_.Name; Way = @($_.Name) } })) {
        $item = $byName[$t.Name]
        if (-not $item) { continue }
        foreach ($n in $t.Way) { if (-not $out[$n]) { $out[$n] = @{} }; $out[$n][$item.Name] = $item }
    }
    return $out
}
# A name that public DNS does not know either is only a note too: Microsoft has taken it away.
function Test-SoftName([string]$Name) {
    $users = @($script:NameUsers[$Name].Values | Where-Object { $_ })
    $hard = @($users | Where-Object { -not (Test-SoftItem $_) -and -not ($Outside[$_.Name] -and -not $Outside[$_.Name].Good) })
    return [bool]$script:Way -or ($users.Count -and -not $hard.Count)
}

# A zone of this server that lies on the way of a name. The server answers for it alone, and never asks anybody else.
function Test-RoleZone($Zone, [string[]]$Names) {
    $name = $Zone.ZoneName
    $below = { param($List) @($List | Where-Object { $name -eq '.' -or $_ -eq $name -or $_ -like "*.$name" } | Select-Object -Unique) }
    $ways = @($Names) + @($NameRows | ForEach-Object { $_.Trail.Way }) + @($Outside.Values | ForEach-Object { $_.Way })
    $hit = & $below $ways
    if (-not $hit.Count) { return }
    $kind = "$($Zone.ZoneType)"
    if ($kind -eq 'Forwarder') {
        foreach ($ip in @($Zone.MasterServers)) { Test-RoleForwarder "$ip" $hit $name }
        return
    }
    if ($name -eq '.') {
        Add-RoleFail "This DNS server holds the root zone '.' itself ($kind). So it asks nobody else, whatever forwarders it has." 'dns-zone'
        return
    }
    $bad = @($NameRows | Where-Object { $_.State -eq 'FAIL' -and $_.Trail.Zone -eq $name } | ForEach-Object { $_.Name } | Select-Object -Unique)
    $some = "$(@($bad | Select-Object -First 6) -join ', ')$(if ($bad.Count -gt 6) { " and $($bad.Count - 6) more" })"
    $text = "This DNS server holds the zone $name itself ($kind). $(Get-Many $hit.Count 'name') of the list lead into it."
    if ($bad.Count) { Add-RoleFail "$text Missing there: $some." 'dns-zone' }
    else { Add-Finding 'NOTE' "$text Nothing is missing there now. When Microsoft changes a name, it will be." 'dns-zone' 'role' }
}

# A server that this one asks. Every one of them must know every name: Windows uses the next one only when the first is silent.
function Test-RoleForwarder([string]$Server, [string[]]$Names, [string]$Zone) {
    $what = if ($Zone) { "The forwarder $Server for the zone $Zone" } else { "The forwarder $Server" }
    $got = Get-DnsTrail $Server $Names
    $bad = @($got | Where-Object { -not $_.Good })
    if (-not $bad.Count) { Add-Finding 'OK' "$what knows every name of the list that belongs to it ($($Names.Count))." '' 'role'; return }
    $state = Get-ServerState $Server $got
    if ($state -eq 'blind') { Add-RoleFail (Get-BlindText $what) 'dns-fail'; return }
    if ($state) { Add-RoleFail "$what gives no answer to this server." 'dns-dead'; return }
    # Does the rest of the world know these names? Asked only for names of Azure, never for one of your own.
    Find-Outside @($bad | ForEach-Object { $_.Name } | Where-Object { 'asked' -notin @($script:NameUsers[$_].Values | ForEach-Object { $_.Need }) })
    foreach ($g in @($bad | Group-Object { [bool](Test-SoftName $_.Name) }, { (Get-NameReason $_).Why })) {
        $one = $g.Group[0]
        $said = Get-NameReason $one
        $some = Get-Some @($g.Group | ForEach-Object { "$($_.Name)$(if ($_.At -ne $_.Name) { " at $($_.At)" })" })
        $state = if (Test-SoftName $one.Name) { 'NOTE' } else { 'FAIL' }
        Add-Finding $state "$what gives no address for $(Get-Many $g.Count 'name') ($some): $($said.Why)." $said.Cause 'role'
    }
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
    $all = @(foreach ($key in $Causes.Keys) { Get-ProblemOf $key })
    $n = 0
    foreach ($p in @($all | Where-Object { $_.Hard }) + @($all | Where-Object { -not $_.Hard })) { $n++; $p.No = $n; $p }      # notes come last
}
function Get-ProblemOf([string]$Key) {
    $mine = @($Findings | Where-Object { $_.Cause -eq $Key })
    if (-not $mine.Count) { return }
    $c = $Causes[$Key]
    $do = $c.Do
    if ($Key -eq 'arc' -and $script:Connected) {
        $do = 'This node is connected to Azure, so the registration itself is done. When the same error comes again, open a case with Microsoft.'
    }
    [pscustomobject]@{ No = 0; Key = $Key; Hard = [bool]@($mine | Where-Object { $_.State -eq 'FAIL' }).Count
        Title = $c.Title; Means = $c.Means; Who = $c.Who; Do = $do; Lines = @($mine | ForEach-Object { $_.Text } | Select-Object -Unique) }
}

# The rules for the network team: every name that failed on the way, each rule once.
$WallCauses = 'wall-drop', 'wall-refuse', 'wall-name', 'wall-part', 'blocked-page', 'no-answer', 'inspect', 'proxy-refuse'
$NeedShort = [ordered]@{ register = 'registration'; note = 'registration (only a warning)'; deploy = 'deployment'; later = 'running cluster'
    seen = 'seen on a running cluster'; asked = 'you asked for it' }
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
    $lost = @($Tested | Where-Object { $_.State -eq 'FAIL' -and $_.Cause -like 'dns-*' }).Count
    if ($lost) { Write-Say "DNS gives no right address for $lost of the addresses, so the way to them is not tested. Test again when DNS is repaired." }
    if (Test-DnsAsk) {
        Write-Host ''
        Write-Say 'For the DNS team: DNS-To-Ask-For.txt is a text for a mail. It says where each name breaks, how to see it, and how to repair it.'
    }
    if ($NameItems.Count) { Write-Say "The whole list of what must be looked up: DNS-Names.txt ($($NameItems.Count) names, and the domains behind them)." }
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
    try { Save-NameFiles $Place } catch { Write-Say "The files of part 2 (DNS) could not be written: $(Get-ErrorText $_)" }
    Set-Content -LiteralPath (Join-Path $Place 'Connectivity-Report.html') -Value (Get-Page $Problems $Rules $rows) -Encoding UTF8
}
function Save-Table($Rows, [string]$File) { Set-Content -LiteralPath $File -Value @($Rows | ConvertTo-Csv @NoType) -Encoding UTF8 }
$NoType = @{}
if ($PSVersionTable.PSVersion.Major -lt 6) { $NoType.NoTypeInformation = $true }    # PowerShell 7 leaves the type line away by itself

# The report as one web page. Every text goes through Get-Safe, so that nothing in it can act as HTML.
function Get-Safe([string]$Text) { return [System.Net.WebUtility]::HtmlEncode($Text) }
$ColumnText = @{ NeededFor = 'Needed for'; Seen = 'What was seen'; What = 'What was seen'; To = 'Allow'; Tls = 'TLS'; Certificate = 'Certificate made by'
    BreaksAt = 'Breaks at'; HeldBy = 'Held by' }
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
    try { $page += Get-NamePage } catch { $page += "<h2>DNS</h2><p>This part of the report could not be made: $(Get-Safe (Get-ErrorText $_))</p>" }
    $found = @($Findings | Where-Object { $_.Part -notin 5, 6 -or -not $_.Item } | Select-Object @{ n = 'Result'; e = { $_.State } }, Part, Text)
    $page += '<h2>What the parts found</h2>', (Get-Table $found @('Result', 'Part', 'Text'))
    if ($Rows.Count) {
        $bad = @($Rows | Where-Object { $_.Result -eq 'FAIL' }).Count
        $sorted = @($Rows | Sort-Object { @('FAIL', 'NOTE', 'OK').IndexOf($_.Result) }, Group, Name)
        $page += "<h2>All $($Rows.Count) addresses, $bad blocked</h2>"
        $page += Get-Table $sorted @('Result', 'Name', 'Port', 'What', 'NeededFor', 'Addresses', 'Tls', 'Certificate')
    }
    $page += '<p class="small">Made by Test-AzLocalConnectivity.ps1 1.1.0. This page holds names and addresses of your network, and lines from the log ' +
        'of the Arc agent. Screen.log also holds the name of your account. Read them before you send them to somebody.</p></body></html>'
    return ($page -join "`n")
}
# The names that fail, with one column for every DNS server.
function Get-NamePage {
    if (-not $NameItems.Count) { return }
    $servers = @(Get-TestedServer)
    $bad = @(Get-NameTable | Where-Object { $_.Result -ne 'OK' } | Sort-Object { @('FAIL', 'NOTE').IndexOf($_.Result) })
    $safe = Get-Safe (@($servers | Where-Object { $_ -notin $NameDead }) -join ', ')
    $dead = if ($NameDead.Count) { "<p class=""bad"">Not one name has an address on: $(Get-Safe ($NameDead -join ', ')).</p>" }
    if (-not $bad.Count) { return "<h2>DNS</h2>$dead<p>All $($NameItems.Count) names have a right address on: $safe.</p>" }
    "<h2>DNS: $($bad.Count) of $($NameItems.Count) names without a right address</h2>$dead<p>One column for every DNS server. The text for the DNS team is " +
    'in DNS-To-Ask-For.txt, the whole list of names in DNS-Names.txt.</p>'
    Get-Table $bad (@('Result', 'Name') + $servers + @('BreaksAt', 'Zone', 'HeldBy'))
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
