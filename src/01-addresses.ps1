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
