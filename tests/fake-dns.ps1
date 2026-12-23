# A DNS server for the checks. It listens on an address 127.x.x.x, over UDP and TCP on the same free port, and answers from a table:
#   'A 20.1.2.3 20.1.2.4'       addresses                     'CNAME other.name'      an alias
#   'NX zone holder'            no such name, says this zone  'EMPTY zone holder'     the name is there, without an address
#   'SRV dc1.x dc2.x'           servers of a domain           'SERVFAIL', 'REFUSED'   the server cannot, or does not want to
#   'SILENT'                    no answer at all              'GARBAGE'               an answer that nobody can read
#   'SIGNED A 20.1.2.3'         SERVFAIL, unless the question says: do not check signatures
#   'CUT A 20.1.2.3'            too long for UDP, whole over TCP
#   'TURN x | y'                one time x, the next time y
#   'SOA zone' as the name      this server holds the zone: its value is the holder
#   'A? name' as the name       holds only for the question for the address, not for the one for the alias
#   'SLOW 500 x'                x, but only after so many milliseconds
# Own is the table of one server. What is not in there comes from Public, the internet. '*.zone' stands for everything below.
$FakeDnsCode = @'
public class FakeNames : IDisposable {
    public static Dictionary<string, string> Public = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    public Dictionary<string, string> Own = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    public bool NoWay;           // says no without the aliases that led there
    public bool OneStep;         // gives one alias in an answer, not the whole way
    public bool NoLook;          // does not look up names for others (recursion is off)
    public bool Mute;            // gives no answer at all
    public string List = "";     // the list of a DNS filter, named in the additions of a no
    public List<string> Seen = new List<string>();
    public readonly int Port;
    readonly UdpClient udp; readonly TcpListener tcp; volatile bool stop;
    readonly Dictionary<string, int> turn = new Dictionary<string, int>();

    public FakeNames(string ip, bool useUdp, bool useTcp) {
        var at = IPAddress.Parse(ip);
        for (int i = 0; ; i++) {
            try {
                var t = new TcpListener(at, 0); t.Start(50); Port = ((IPEndPoint)t.LocalEndpoint).Port;
                if (useTcp) tcp = t; else t.Stop();
                if (useUdp) udp = new UdpClient(new IPEndPoint(at, Port));
                break;
            } catch (SocketException) { if (tcp != null) tcp.Stop(); if (i > 20) throw; }
        }
        if (udp != null) new Thread(UdpLoop) { IsBackground = true }.Start();
        if (tcp != null) new Thread(TcpLoop) { IsBackground = true }.Start();
    }
    public FakeNames() { }       // only the table, for DNS over HTTPS
    void UdpLoop() {
        while (!stop) {
            try {
                var from = new IPEndPoint(IPAddress.Any, 0); var ask = udp.Receive(ref from); var to = from;
                new Thread(() => { try { var said = Reply(ask, false); if (said != null) udp.Send(said, said.Length, to); } catch { } }) { IsBackground = true }.Start();
            } catch (ObjectDisposedException) { return; } catch (SocketException) { }
        }
    }
    void TcpLoop() {
        while (!stop) {
            TcpClient c; try { c = tcp.AcceptTcpClient(); } catch { return; }
            new Thread(() => {
                try {
                    var s = c.GetStream(); int n = 256 * s.ReadByte() + s.ReadByte(); var ask = new byte[n]; int have = 0;
                    while (have < n) have += s.Read(ask, have, n - have);
                    var said = Reply(ask, true); if (said == null) return;
                    s.WriteByte((byte)(said.Length >> 8)); s.WriteByte((byte)said.Length); s.Write(said, 0, said.Length);
                } catch { } finally { c.Close(); }
            }) { IsBackground = true }.Start();
        }
    }
    string Find(string name) {
        foreach (var table in new[] { Own, Public }) {
            string to; if (table.TryGetValue(name, out to)) return to;
            for (int i = name.IndexOf('.'); i > 0; i = name.IndexOf('.', i + 1)) if (table.TryGetValue("*" + name.Substring(i), out to)) return to;
        }
        return "NX . a.root-servers.net";
    }
    static void Name(List<byte> b, string name) {
        if (name != "." && name != "") foreach (var l in name.Split('.')) { var u = Encoding.UTF8.GetBytes(l); b.Add((byte)u.Length); b.AddRange(u); }
        b.Add(0);
    }
    static void Row(List<byte> b, string name, int type, Action<List<byte>> data) {
        Name(b, name); b.AddRange(new byte[] { 0, (byte)type, 0, 1, 0, 0, 1, 44 });            // remembered for 300 seconds
        var d = new List<byte>(); data(d); b.Add((byte)(d.Count >> 8)); b.Add((byte)d.Count); b.AddRange(d);
    }
    static void Soa(List<byte> b, string zone, string holder) { Row(b, zone, 6, d => { Name(d, holder); Name(d, "admin.test"); d.AddRange(new byte[20]); }); }

    public byte[] Reply(byte[] ask, bool whole) {
        if (Mute) return null;
        var labels = new List<string>(); int at = 12;
        while (ask[at] != 0) { labels.Add(Encoding.UTF8.GetString(ask, at + 1, ask[at])); at += ask[at] + 1; }
        int type = 256 * ask[at + 1] + ask[at + 2]; var asked = string.Join(".", labels); lock (Seen) Seen.Add(asked + " " + type);
        bool plain = (ask[3] & 16) != 0; var rows = new List<byte>(); var says = new List<byte>(); var more = new List<byte>();
        int code = 0, nRows = 0, nSays = 0, nMore = 0; bool cut = false, own = false; var name = asked;
        if (type == 6) {
            string holder; if (Own.TryGetValue("SOA " + asked, out holder)) { Soa(rows, asked, holder); nRows = 1; own = true; } else { Soa(says, "azure.test", "ns1.azure-dns.com"); nSays = 1; }
        }
        else for (int hop = 0; hop < 30; hop++) {
            var to = Find(name); own = own || Own.ContainsKey(name);
            string only; if (type == 1 && hop == 0 && Own.TryGetValue("A? " + name, out only)) to = only;
            if (to.StartsWith("SLOW ")) { var p = to.Split(new[] { ' ' }, 3); Thread.Sleep(int.Parse(p[1])); to = p[2]; }
            if (to.StartsWith("TURN ")) { int n; lock (turn) { turn.TryGetValue(name, out n); turn[name] = n + 1; } var p = to.Substring(5).Split('|'); to = p[n % p.Length].Trim(); }
            if (to.StartsWith("SIGNED ")) { if (plain) to = to.Substring(7); else to = "SERVFAIL"; }
            if (to.StartsWith("CUT ")) { to = to.Substring(4); cut = !whole; }
            var w = to.Split(' ');
            if (w[0] == "SILENT") return null;
            if (w[0] == "GARBAGE") return new byte[] { ask[0], ask[1], 129, 128, 0, 1, 0, 9, 0, 0, 0, 0, 3, 97 };
            if (w[0] == "SERVFAIL") { code = 2; break; }
            if (w[0] == "REFUSED") { code = 5; break; }
            if (w[0] == "CNAME") {
                if (type != 5 || hop == 0) { var goal = w[1]; Row(rows, name, 5, d => Name(d, goal)); nRows++; name = goal; }
                if (type == 5 || OneStep) break; continue;
            }
            if (w[0] == "A" && type == 1) { for (int i = 1; i < w.Length; i++) { var ip = IPAddress.Parse(w[i]).GetAddressBytes(); Row(rows, name, 1, d => d.AddRange(ip)); nRows++; } break; }
            if (w[0] == "SRV" && type == 33) { for (int i = 1; i < w.Length; i++) { var host = w[i]; Row(rows, name, 33, d => { d.AddRange(new byte[] { 0, 0, 0, 100, 1, 133 }); Name(d, host); }); nRows++; } break; }
            if (w[0] == "NX") code = 3;
            if (w.Length > 2 && (w[0] == "NX" || w[0] == "EMPTY")) { Soa(says, w[1], w[2]); nSays++; }
            if (code == 3 && List != "") { Soa(more, List, "localhost"); nMore++; }
            break;
        }
        if (NoWay && code != 0) { rows.Clear(); nRows = 0; }
        if (cut) { rows.Clear(); says.Clear(); more.Clear(); nRows = nSays = nMore = 0; }
        var b = new List<byte> { ask[0], ask[1], (byte)(129 | (own ? 4 : 0) | (cut ? 2 : 0)), (byte)((NoLook ? 0 : 128) | code), 0, 1, 0, (byte)nRows, 0, (byte)nSays, 0, (byte)nMore };
        for (int i = 12; i < at + 5; i++) b.Add(ask[i]);
        b.AddRange(rows); b.AddRange(says); b.AddRange(more);
        return b.ToArray();
    }
    public void Dispose() { stop = true; if (udp != null) udp.Close(); if (tcp != null) tcp.Stop(); }
}
'@
