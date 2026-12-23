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
