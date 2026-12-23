# A small network inside this computer, for the checks: servers that behave like Azure, like a firewall that cuts, like a
# device that opens the encryption, and like a proxy. Everything listens on addresses 127.x.x.x only.
. (Join-Path (Split-Path -Parent $PSCommandPath) 'fake-dns.ps1')
$more = @{}
if ($PSVersionTable.PSVersion.Major -ge 6) { $more.CompilerOptions = '-nowarn:SYSLIB0057' }
Add-Type @more -TypeDefinition (@'
using System; using System.Collections.Generic; using System.IO; using System.Net; using System.Net.Security; using System.Net.Sockets;
using System.Security.Authentication; using System.Security.Cryptography; using System.Security.Cryptography.X509Certificates;
using System.Text; using System.Text.RegularExpressions; using System.Threading; using System.Threading.Tasks;

public static class FakeDns {
    public static Dictionary<string, string> Map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    public static string Default = "";
    // A server here listens on any free port, because 80 and 443 can be taken. This says which one stands for the real port.
    public static Dictionary<string, int> Ports = new Dictionary<string, int>();
    public static int Port(string ip, int port) { int to; return Ports.TryGetValue(ip + ":" + port, out to) ? to : port; }
    public static Task<IPAddress[]> Ask(string name) {
        string to;
        if (!Map.TryGetValue(name, out to)) to = Default;
        return Task.Run(() => {
            if (to == "none" || to == "") throw new SocketException(11001);
            if (to == "dead") { Thread.Sleep(300); throw new SocketException(11002); }
            var list = new List<IPAddress>();
            foreach (var one in to.Split(' ')) list.Add(IPAddress.Parse(one));
            return list.ToArray();
        });
    }
}

public class FakeServer : IDisposable {
    readonly TcpListener listener; readonly string mode; readonly X509Certificate2 cert; volatile bool stop;
    public readonly int Port; public string Answer = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n";
    public string Refuse = ""; public string SignIn = ""; public string Goal = "";
    public List<string> Seen = new List<string>();
    public static Dictionary<string, string> Pages = new Dictionary<string, string>();

    public FakeServer(string ip, int port, string mode, X509Certificate2 cert) {
        this.mode = mode; this.cert = cert;
        listener = new TcpListener(IPAddress.Parse(ip), port); listener.Start(100);
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        new Thread(Loop) { IsBackground = true }.Start();
    }
    void Loop() {
        while (!stop) { try { var c = listener.AcceptTcpClient(); new Thread(() => One(c)) { IsBackground = true }.Start(); } catch { return; } }
    }
    static readonly Encoding Latin = Encoding.GetEncoding(28591);
    static string ReadHead(Stream s) {
        var sb = new StringBuilder(); var b = new byte[1];
        while (sb.Length < 16384 && s.Read(b, 0, 1) == 1) { sb.Append((char)b[0]); if (sb.Length > 3 && sb.ToString(sb.Length - 4, 4) == "\r\n\r\n") break; }
        return sb.ToString();
    }
    static void Write(Stream s, string text) { var b = Latin.GetBytes(text); s.Write(b, 0, b.Length); s.Flush(); }
    void One(TcpClient c) {
        try {
            c.ReceiveTimeout = 20000; Stream s = c.GetStream(); var b = new byte[8192];
            if (mode == "silent") { while (s.Read(b, 0, b.Length) > 0) { } return; }
            if (mode == "reset") { s.Read(b, 0, b.Length); c.Client.LingerState = new LingerOption(true, 0); return; }
            if (mode == "close") { s.Read(b, 0, b.Length); return; }
            if (mode == "proxy") { s = Proxy(s); if (s == null) return; }
            if (mode == "tls" || mode == "mute") { var t = new SslStream(s); t.AuthenticateAsServer(cert, false, SslProtocols.Tls12, false); s = t; }
            if (mode == "proxy" && cert != null) { var t = new SslStream(s); t.AuthenticateAsServer(cert, false, SslProtocols.Tls12, false); s = t; }
            string head = ReadHead(s);
            lock (Seen) Seen.Add(head.Split('\r')[0]);
            if (mode == "mute") { while (s.Read(b, 0, b.Length) > 0) { } return; }
            string page = Answer; var host = Regex.Match(head, "(?im)^Host: ([^\r:]+)").Groups[1].Value;
            var dns = Regex.Match(head, "^GET /dns-query\\?dns=([A-Za-z0-9_-]+)");
            if (dns.Success) {                                       // a public DNS server, asked over HTTPS
                var q = dns.Groups[1].Value.Replace('-', '+').Replace('_', '/'); while (q.Length % 4 != 0) q += "=";
                var said = Latin.GetString(new FakeNames().Reply(Convert.FromBase64String(q), true));
                Write(s, "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: " + said.Length + "\r\n\r\n" + said); return;
            }
            foreach (var p in Pages) if (Regex.IsMatch(host + head.Split(' ')[1], p.Key)) { page = p.Value; break; }
            Write(s, page);
            if (mode == "stay") { while (s.Read(b, 0, b.Length) > 0) { } }
        } catch { } finally { c.Close(); }
    }
    // Answers CONNECT and then plays the server itself. Refuse and SignIn are patterns for names.
    Stream Proxy(Stream s) {
        string head = ReadHead(s); string first = head.Split('\r')[0]; lock (Seen) Seen.Add(first);
        if (SignIn != "" && Regex.IsMatch(first, SignIn)) { Write(s, "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic\r\nContent-Length: 0\r\n\r\n"); return null; }
        if (Refuse != "" && Regex.IsMatch(first, Refuse)) { Write(s, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"); return null; }
        if (first.StartsWith("CONNECT")) { Write(s, "HTTP/1.1 200 Connection established\r\n\r\n"); return s; }
        var host = Regex.Match(first, "http://([^ ]+)").Groups[1].Value.Replace(":80/", "/"); string page = Answer;
        foreach (var p in Pages) if (Regex.IsMatch(host, p.Key)) { page = p.Value; break; }
        Write(s, page); return null;
    }
    public void Dispose() { stop = true; listener.Stop(); }
}

public static class FakeCert {
    // One certificate for all the names, made by an authority with this name.
    public static X509Certificate2 Make(string authority, string subject, string[] names, DateTimeOffset from, DateTimeOffset to) {
        using (var caKey = RSA.Create()) using (var key = RSA.Create()) {
            caKey.KeySize = 2048; key.KeySize = 2048;
            var ca = new CertificateRequest(authority, caKey, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            ca.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
            using (var root = ca.CreateSelfSigned(DateTimeOffset.UtcNow.AddYears(-3), DateTimeOffset.UtcNow.AddYears(5))) {
                var r = new CertificateRequest(subject, key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                var alt = new SubjectAlternativeNameBuilder(); foreach (var n in names) alt.AddDnsName(n);
                r.CertificateExtensions.Add(alt.Build());
                var serial = new byte[8]; using (var g = RandomNumberGenerator.Create()) g.GetBytes(serial); serial[0] &= 0x7F;
                using (var leaf = r.Create(root, from, to, serial)) using (var full = RSACertificateExtensions.CopyWithPrivateKey(leaf, key))
                    return new X509Certificate2(full.Export(X509ContentType.Pfx, "x"), "x", X509KeyStorageFlags.Exportable);
            }
        }
    }
}
'@ + "`n" + $FakeDnsCode) -ReferencedAssemblies $(if ($PSVersionTable.PSVersion.Major -ge 6) {
        'System.Net.Sockets', 'System.Net.Security', 'System.Net.Primitives', 'System.Net.NameResolution', 'System.Security.Cryptography.X509Certificates', 'System.Security.Cryptography.Algorithms',
        'System.Security.Cryptography.Primitives', 'System.Security.Cryptography', 'System.Collections', 'System.Threading', 'System.Threading.Thread', 'System.Threading.Tasks', 'System.Text.RegularExpressions',
        'System.Linq', 'System.Runtime', 'System.ComponentModel.Primitives', 'System.Private.CoreLib', 'Microsoft.Win32.Primitives', 'netstandard'
    } else { 'System', 'System.Core' })
