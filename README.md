# Azure Local: connectivity test for East US

A node of Azure Local cannot be registered with Azure Arc, or its deployment stops, and the message says that a connection fails, for example to a container registry (`*.azurecr.io`, `mcr.microsoft.com`). This script runs on that node and tests the connections that the node needs in the region East US, about 90 addresses. It shows which connection fails and at which step, what that means, and who can solve it. It also writes the list of rules for your network team.

**Download:** [Test-AzLocalConnectivity.ps1](https://github.com/iris-luca/azure-local-connectivity-test/releases/latest/download/Test-AzLocalConnectivity.ps1)

It is one file. It installs nothing, changes no setting of the node, needs no sign-in to Azure, and sends nothing to us. It only writes its report into the folder `C:\AzLocal\Connectivity`.

## Run it

1. Sign in to the new node as Administrator and open PowerShell. If the menu SConfig opens, choose 15. Then load the file:

   ```powershell
   New-Item C:\AzLocal -ItemType Directory -Force
   Invoke-WebRequest https://github.com/iris-luca/azure-local-connectivity-test/releases/latest/download/Test-AzLocalConnectivity.ps1 -OutFile C:\AzLocal\Test-AzLocalConnectivity.ps1 -UseBasicParsing
   ```

   If this fails, the node does not reach GitHub. That says nothing about Azure. Bring the file in another way: [Bring the file to a node without internet](#bring-the-file-to-a-node-without-internet).

2. Start it:

   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\AzLocal\Test-AzLocalConnectivity.ps1
   ```

3. After one to three minutes, read the end of the screen, from the line `== RESULT` on. Solve the points in the order in which they stand there: the first one can be the reason for the others.
4. Give your network team the file `Rules-To-Ask-For.txt`. The last line of the screen says where it is.
5. After the repair, start the script again. When it finds no fault, start the registration again.

`-ExecutionPolicy Bypass` holds for this one start only and changes no setting.

If one of these fits your node, add it at the end of the line:

| Add | When |
|---|---|
| `-Proxy http://proxy.contoso.com:8080` | The node will use a proxy that is not set on it yet. A proxy that is set already is found and used without this |
| `-ArcGateway https://<id>.gw.arc.azure.com` | You register through an Azure Arc gateway |
| `-KeyVault contoso-kv` | You have the key vault for the deployment already |
| `-WitnessStorage contosowitness` | The cluster will use a storage account as its witness |
| `-Domain contoso.com` | The node is not in your domain yet. The script then tests the domain controllers too |
| `-OtherNode 10.0.0.11,10.0.0.12` | You want to test the way to other nodes, such as those of the old cluster |
| `-Part 5,6` | You want to repeat only some parts |

## What it tests

| Part | What it tests |
|---|---|
| 1 This node | Network ports, address, gateway, the firewall of Windows, the hosts file |
| 2 Names (DNS) | Every DNS server of the network ports in use: does it answer, and are the answers right? |
| 3 Clock | Azure refuses a node with a wrong clock |
| 4 Proxy and TLS | Is a proxy set, everywhere the same, and does it open the way? Is TLS 1.2 on? |
| 5 Azure, East US | About 75 addresses, one step after the other: name, port, proxy, encryption, certificate, answer |
| 6 Container registries (ACR and MCR) | 13 addresses of the registries, and a real download of a small file, as the deployment does it |
| 7 Local network | Domain controllers and other nodes. The registration does not need them, the deployment does |
| 8 Azure Arc on this node | What the registration itself wrote down on the node, and the check of the Arc agent |

## What you will see

This is the end of the screen on a node behind a firewall that blocks three addresses of the registries and opens the encryption of the sign-in:

```text
== RESULT
  79 of 84 addresses work from this node.
  The registration with Azure Arc stops on 4 of the others.

  1. The encryption is opened on the way (TLS inspection)
     What it means  A device between this node and Azure opens the encrypted
                    connection and closes it again with a certificate of its own.
                    Azure Local does not support this, and the registration stops.
     Who            The team for the firewall or the proxy
     What to do     Switch the inspection off for the address of this node, or at
                    least for all names in the list for the network team.
     - graph.microsoft.com:443 the certificate was made by CN=Contoso Firewall CA,
       O=Contoso Ltd, not by a public authority
     - login.microsoftonline.com:443 the certificate was made by CN=Contoso
       Firewall CA, O=Contoso Ltd, not by a public authority

  2. A firewall drops the connection
     What it means  The name is known, but nobody answers on the port: the packets
                    vanish on the way.
     Who            The team for the firewall
     What to do     Allow the names in the list for the network team, from the
                    address of this node.
     - eastus.data.mcr.microsoft.com:443 nobody answers on port 443 (203.0.113.9)
     - ecpacr.azurecr.io:443 nobody answers on port 443 (203.0.113.9)
     - hciarcvmscontainerregistry.azurecr.io:443 nobody answers on port 443
       (203.0.113.9)
     - Test download: the registry sends this node to eastus.data.mcr.microsoft.com
       for its files, and that fails: nobody answers on port 443 (203.0.113.9)

  For the network team, 5 rules: Rules-To-Ask-For.txt is a text for a mail,
  Rules-To-Ask-For.csv is a table.
```

A point that ends with "(only a note)" seldom stops the registration. Look at the notes when no other point is left.

## What the points mean

| What you read | What is behind it | Who solves it |
|---|---|---|
| The network settings of this node are not right | The node has no address, its gateway does not answer, or two network ports have a gateway. Azure Local allows one | You |
| A DNS server does not answer | The registration asks every DNS server of the network ports in use. One dead server is enough to stop it | DNS or firewall team |
| DNS does not know names of Microsoft | The DNS server does not forward to the internet, or a DNS filter hides the names | DNS team |
| DNS gives a private or an empty address | A DNS filter, or private DNS zones for Azure Arc. Azure Local does not support an Azure Arc private link scope | DNS or Azure team |
| The clock of this node is wrong | Sign-ins and certificates are refused | You |
| The proxy is not set in the same way everywhere | Windows keeps the proxy in three places, and the registration wants the same value in all of them | You |
| The proxy asks for a sign-in | Azure Local cannot sign in to a proxy, so a proxy setting with a name and a password does not work either | Proxy team |
| The encryption is opened on the way | TLS inspection (HTTPS inspection). Azure Local does not support it | Firewall or proxy team |
| A root certificate is missing on this node | The certificate is genuine, but Windows does not know the authority that made it. Windows fetches such certificates itself, unless a firewall or a group policy stops it | You, firewall team |
| A firewall drops, or refuses, the connection | The rule for this name is missing | Firewall team |
| The connection opens, but it is cut when the encryption starts | The port is open, but a filter by name or by application cuts the connection | Firewall team |
| A page of a filter comes back instead of the answer | A web filter answers in place of Microsoft | Firewall or proxy team |
| The service of Microsoft itself is not available | The way is open, and the service answers that it is busy or down (503) | Nobody here: wait ten minutes and test again |
| This test did not finish | A part of this script broke. This says nothing about your network | [Tell us](https://github.com/iris-luca/azure-local-connectivity-test/issues), but read the files first: they hold names of your network |

### A registry that nobody can reach: `pipelineagent.azurecr.io`

Microsoft's own check lists this name in some versions and reports it as a warning. The name does not exist in public DNS (checked on 22 December 2026), so no rule in a firewall can help, and it does not stop the registration. If a message names other registries as well, those are the ones to solve.

## For the network team

- **Allow names, not IP addresses.** Azure changes the addresses all the time.
- **No TLS inspection** for these names. Azure Local does not support it.
- **Use the wildcards.** [Microsoft's list for East US](https://github.com/Azure/AzureStack-Tools/blob/master/HCI/EastUSendpoints/eastus-hci-endpoints.md) names some addresses one by one. When we registered nodes in East US, Azure also used the three names below. They are not on that list, so a firewall that follows it word for word blocks them:

| Name | What it is for | Rule that covers it |
|---|---|---|
| `eastus.data.mcr.microsoft.com` | The files of the container images. `mcr.microsoft.com` only tells the node where they are | `*.data.mcr.microsoft.com` |
| `northamerica-ats.his.arc.azure.com` | Identity service of Azure Arc | `*.his.arc.azure.com` |
| `eastus2-gas.guestconfiguration.azure.com` | Extensions of Azure Arc | `*.guestconfiguration.azure.com` |

Every run also writes `All-Rules-East-US.csv`. It holds all rules that a node in East US needs, for a team that wants to set up everything at once. With `-KeyVault <name>` it names your own key vault in place of `*.vault.azure.net`. See also Microsoft's page on the [firewall requirements of Azure Local](https://learn.microsoft.com/azure/azure-local/concepts/firewall-requirements).

## The files of a run

Every run makes a folder of its own in `C:\AzLocal\Connectivity`:

| File | What is in it |
|---|---|
| `Connectivity-Report.html` | The whole result as one web page |
| `Rules-To-Ask-For.txt`, `Rules-To-Ask-For.csv` | What is blocked now, as a text for a mail and as a table. These files exist only when something is blocked |
| `All-Rules-East-US.csv` | All rules that a node in East US needs |
| `Connectivity-Results.csv` | Every address with its result, the times of each step and the certificate |
| `Screen.log` | Everything that was on the screen |

They hold names and addresses of your network and the account that started the script. When the Arc agent is on the node, the report and `Screen.log` also hold lines from its log, and those can hold ids of your Azure subscription. Read the files before you send them to somebody.

The script ends with 0 when it found no fault, with 1 when there are points to solve, and with 2 when it could not run.

## Bring the file to a node without internet

Any way is fine: a USB stick, a virtual CD of the server's management board (iDRAC, iLO), or the network. From a Windows PC in the same network, these lines copy the file to the node, start the test there and bring the report back. Open PowerShell as Administrator in the folder with the file, and put the address of your node in place of `10.0.0.15`:

```powershell
Start-Service WinRM
Set-Item WSMan:\localhost\Client\TrustedHosts 10.0.0.15 -Concatenate -Force
$node = New-PSSession 10.0.0.15 -Credential Administrator
Invoke-Command $node { New-Item C:\AzLocal -ItemType Directory -Force | Out-Null }
Copy-Item .\Test-AzLocalConnectivity.ps1 C:\AzLocal -ToSession $node
Invoke-Command $node { powershell -ExecutionPolicy Bypass -File C:\AzLocal\Test-AzLocalConnectivity.ps1 }
Copy-Item C:\AzLocal\Connectivity . -Recurse -FromSession $node
```

The first two lines change your PC, not the node: they start the service for remote work and let your PC sign in to this address.

## Good to know

- The script is for the region East US. In another region, some names differ.
- Run it on the new node before its deployment. On a node that is already part of a cluster, Application Control restricts PowerShell, and the script says so and stops.
- It tests from the node itself, so it finds what a test from a PC does not show.
- It runs in Windows PowerShell 5.1, which every node has, and in PowerShell 7.

## For developers

`src/` holds the parts of the script, and `python build.py` puts them together. `tests\Run-Checks.ps1` plays good and bad networks on your own PC (name server, firewall, TLS inspection, proxy, registry) and checks in about 80 cases what the script says about them. It needs no Azure.

MIT License. This is not a product of Microsoft, and Microsoft does not support it.
