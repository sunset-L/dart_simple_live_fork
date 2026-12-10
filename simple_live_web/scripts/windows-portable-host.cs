using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

// Keeps local and LAN entry addresses alive while the Dart backend is asleep.
internal sealed class WindowsPortableHost : IDisposable
{
    private const int IdleMilliseconds = 60000;
    private static readonly Encoding HeaderEncoding = Encoding.GetEncoding(28591);
    private readonly string root;
    private readonly Action<string> log;
    private readonly Action<string> state;
    private readonly Action<string> failure;
    private readonly object lifetime = new object();
    private readonly SemaphoreSlim gate = new SemaphoreSlim(1, 1);
    private readonly HashSet<TcpClient> clients = new HashSet<TcpClient>();
    private readonly CancellationTokenSource shutdown = new CancellationTokenSource();
    private readonly System.Threading.Timer idle;
    private TcpListener listener;
    private Backend backend;
    private int active;
    private long idleSince;
    private volatile bool disposed;

    private sealed class Backend : IDisposable
    {
        internal readonly SimpleLiveProcessGroup Group = new SimpleLiveProcessGroup();
        internal readonly TaskCompletionSource<int> Ready = new TaskCompletionSource<int>(
            TaskCreationOptions.RunContinuationsAsynchronously);
        internal Process Process;
        internal volatile bool Exited;
        internal volatile bool Stopping;
        internal int Port;
        public void Dispose()
        {
            Stopping = true;
            Ready.TrySetCanceled();
            Group.Dispose();
            if (Process != null) { Process.Dispose(); Process = null; }
        }
    }

    internal WindowsPortableHost(string root, Action<string> log,
            Action<string> state, Action<string> failure)
    {
        this.root = root;
        this.log = log;
        this.state = state;
        this.failure = failure;
        idle = new System.Threading.Timer(delegate { TrySleep(); }, null,
            Timeout.Infinite, Timeout.Infinite);
    }

    internal bool IsListening { get { return !disposed && listener != null; } }

    internal string Start()
    {
        int preferred = 23236;
        string configured = Environment.GetEnvironmentVariable("SIMPLE_LIVE_WEB_PORT");
        if (String.IsNullOrEmpty(configured)) configured = Environment.GetEnvironmentVariable("PORT");
        if (!String.IsNullOrEmpty(configured) &&
                (!Int32.TryParse(configured, out preferred) || preferred < 1024 || preferred > 65535))
            throw new InvalidOperationException("端口必须是 1024 至 65535 之间的整数");
        for (int port = preferred; port <= Math.Min(65535, preferred + 100); port++) {
            var candidate = new TcpListener(IPAddress.Any, port);
            candidate.ExclusiveAddressUse = true;
            try { candidate.Start(64); listener = candidate; break; }
            catch (SocketException) { candidate.Stop(); }
        }
        if (listener == null) throw new IOException("未找到空闲端口，请设置 SIMPLE_LIVE_WEB_PORT 后重试");
        string url = "http://127.0.0.1:" + ((IPEndPoint)listener.LocalEndpoint).Port + "/";
        AcceptClients();
        return url;
    }

    // The gate serializes cold starts, new active requests and the sleep decision.
    private async Task<int> EnsureBackend()
    {
        if (backend != null && !backend.Exited) return backend.Port;
        state("正在唤醒后端");
        Backend current;
        lock (lifetime) {
            shutdown.Token.ThrowIfCancellationRequested();
            if (backend != null) backend.Dispose();
            current = backend = new Backend();
        }
        try {
            StreamReader stdout, stderr;
            lock (lifetime) {
                shutdown.Token.ThrowIfCancellationRequested();
                var info = new ProcessStartInfo {
                    FileName = Path.Combine(root, "runtime", "dartvm.exe"),
                    Arguments = "\"" + Path.Combine(root, "server", "server.dill") + "\"",
                    WorkingDirectory = root, UseShellExecute = false, CreateNoWindow = true
                };
                info.EnvironmentVariables["PORT"] = "0";
                info.EnvironmentVariables["SIMPLE_LIVE_SERVE_STATIC"] = "1";
                info.EnvironmentVariables["SIMPLE_LIVE_LISTEN_LAN"] = "0";
                info.EnvironmentVariables["NO_COLOR"] = "1";
                info.EnvironmentVariables.Remove("FORCE_COLOR");
                current.Process = current.Group.StartRedirected(info, out stdout, out stderr);
                current.Process.Exited += delegate {
                    current.Exited = true;
                    current.Ready.TrySetException(new IOException("后端在就绪前退出"));
                    if (!disposed && !current.Stopping) {
                        log("后端已退出，下一次访问将重新启动。");
                        state("后端已退出，等待访问");
                    }
                };
                current.Process.EnableRaisingEvents = true;
            }
            ReadOutput(current, stdout, true);
            ReadOutput(current, stderr, false);
            using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token)) {
                Task expired = Task.Delay(120000, timeout.Token);
                Task first = await Task.WhenAny(current.Ready.Task, expired).ConfigureAwait(false);
                timeout.Cancel();
                shutdown.Token.ThrowIfCancellationRequested();
                if (first != current.Ready.Task) throw new TimeoutException("后端启动超过 120 秒");
                current.Port = await current.Ready.Task.ConfigureAwait(false);
            }
            state("运行中");
            log("后端已唤醒；无活动连接 60 秒后自动休眠。");
            return current.Port;
        } catch (Exception error) {
            lock (lifetime) {
                if (Object.ReferenceEquals(backend, current)) backend = null;
                current.Dispose();
            }
            if (!disposed) {
                state("唤醒失败，可重新访问");
                log("后端唤醒失败：" + error.Message);
            }
            throw;
        }
    }

    private async void ReadOutput(Backend current, StreamReader reader, bool stdout)
    {
        try {
            using (reader) {
                string line;
                while ((line = await reader.ReadLineAsync().ConfigureAwait(false)) != null) {
                    const string prefix = "Simple Live Web: ";
                    Uri url;
                    if (stdout && line.StartsWith(prefix, StringComparison.Ordinal) &&
                            Uri.TryCreate(line.Substring(prefix.Length), UriKind.Absolute, out url) &&
                            url.Scheme == "http" && url.Host == "127.0.0.1" && url.Port > 0)
                        current.Ready.TrySetResult(url.Port);
                    else log(line);
                }
            }
        } catch (ObjectDisposedException) { }
        catch (IOException) { }
        catch (Exception error) { if (!disposed && !current.Stopping) log("读取后端日志失败：" + error.Message); }
    }

    private sealed class RequestPacket
    {
        internal byte[] Header;
        internal byte[] Buffer;
        internal int BodyOffset;
        internal int BodyCount;
    }

    private static bool IsPrivateIPv4(IPAddress address)
    {
        if (address.AddressFamily != AddressFamily.InterNetwork) return false;
        byte[] bytes = address.GetAddressBytes();
        return bytes[0] == 10 || (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
            (bytes[0] == 192 && bytes[1] == 168);
    }

    private static bool IsLocalHost(string host)
    {
        if (host == "127.0.0.1" || host.Equals("localhost", StringComparison.OrdinalIgnoreCase))
            return true;
        foreach (NetworkInterface adapter in NetworkInterface.GetAllNetworkInterfaces()) {
            if (adapter.OperationalStatus != OperationalStatus.Up) continue;
            foreach (UnicastIPAddressInformation entry in adapter.GetIPProperties().UnicastAddresses)
                if (IsPrivateIPv4(entry.Address) && entry.Address.ToString() == host) return true;
        }
        return false;
    }

    private static void ValidateRequest(TcpClient client, string[] lines)
    {
        string host = null, origin = null;
        foreach (string line in lines) {
            if (line.StartsWith("Host:", StringComparison.OrdinalIgnoreCase)) {
                if (host != null) throw new UnauthorizedAccessException();
                host = line.Substring(5).Trim();
            }
            if (line.StartsWith("Origin:", StringComparison.OrdinalIgnoreCase)) {
                if (origin != null) throw new UnauthorizedAccessException();
                origin = line.Substring(7).Trim();
            }
        }
        Uri target;
        if (String.IsNullOrEmpty(host) || !Uri.TryCreate("http://" + host, UriKind.Absolute, out target) ||
                !IsLocalHost(target.Host) || target.UserInfo.Length != 0 || target.AbsolutePath != "/" ||
                target.Query.Length != 0 || target.Fragment.Length != 0 ||
                target.Port != ((IPEndPoint)client.Client.LocalEndPoint).Port)
            throw new UnauthorizedAccessException();
        if (origin == null) return;
        Uri source;
        if (!Uri.TryCreate(origin, UriKind.Absolute, out source) || source.Scheme != "http" ||
                source.UserInfo.Length != 0 || source.AbsolutePath != "/" ||
                source.Query.Length != 0 || source.Fragment.Length != 0 ||
                !source.Host.Equals(target.Host, StringComparison.OrdinalIgnoreCase) || source.Port != target.Port)
            throw new UnauthorizedAccessException();
    }

    private async Task<RequestPacket> ReadRequest(TcpClient client)
    {
        byte[] buffer = new byte[32768];
        int count = 0, end = -1;
        NetworkStream input = client.GetStream();
        // Empty browser preconnections neither start the backend nor prevent sleep.
        using (var timeout = new System.Threading.Timer(delegate { client.Close(); },
                null, 15000, Timeout.Infinite)) {
            while (end < 0) {
                int received = await input.ReadAsync(buffer, count, buffer.Length - count,
                    shutdown.Token).ConfigureAwait(false);
                if (received == 0) return null;
                int previous = count;
                count += received;
                for (int i = Math.Max(3, previous); i < count; i++) {
                    if (buffer[i - 3] == 13 && buffer[i - 2] == 10 &&
                            buffer[i - 1] == 13 && buffer[i] == 10) { end = i + 1; break; }
                }
                if (end < 0 && count == buffer.Length) throw new InvalidDataException("请求头过大");
            }
        }
        string[] lines = HeaderEncoding.GetString(buffer, 0, end).Split(
            new[] { "\r\n" }, StringSplitOptions.None);
        string[] request = lines[0].Split(' ');
        if (request.Length != 3 || !request[1].StartsWith("/", StringComparison.Ordinal) ||
                (request[2] != "HTTP/1.1" && request[2] != "HTTP/1.0"))
            throw new InvalidDataException("无效的 HTTP 请求");
        ValidateRequest(client, lines);
        bool websocket = false;
        foreach (string line in lines)
            if (line.StartsWith("Upgrade:", StringComparison.OrdinalIgnoreCase) &&
                    line.Substring(8).Trim().Equals("websocket", StringComparison.OrdinalIgnoreCase))
                websocket = true;
        var forwarded = new StringBuilder();
        foreach (string line in lines) {
            if (line.Length == 0 || line.StartsWith("Connection:", StringComparison.OrdinalIgnoreCase) ||
                    line.StartsWith("Proxy-Connection:", StringComparison.OrdinalIgnoreCase)) continue;
            forwarded.Append(line).Append("\r\n");
        }
        // Preserve Host/Origin and all bodies; release idle HTTP keep-alive sockets.
        forwarded.Append(websocket ? "Connection: Upgrade\r\n\r\n" : "Connection: close\r\n\r\n");
        return new RequestPacket { Header = HeaderEncoding.GetBytes(forwarded.ToString()),
            Buffer = buffer, BodyOffset = end, BodyCount = count - end };
    }

    private async void ServeClient(TcpClient client)
    {
        TcpClient upstream = null;
        Task upload = null, download = null;
        Exception failure = null;
        bool counted = false, forwarding = false;
        try {
            var peer = ((IPEndPoint)client.Client.RemoteEndPoint).Address;
            if (!IPAddress.IsLoopback(peer) && !IsPrivateIPv4(peer))
                throw new UnauthorizedAccessException();
            client.NoDelay = true;
            RequestPacket packet = await ReadRequest(client).ConfigureAwait(false);
            if (packet != null) {
                int port;
                await gate.WaitAsync(shutdown.Token).ConfigureAwait(false);
                try {
                    shutdown.Token.ThrowIfCancellationRequested();
                    lock (lifetime) {
                        shutdown.Token.ThrowIfCancellationRequested();
                        idle.Change(Timeout.Infinite, Timeout.Infinite);
                    }
                    active++;
                    counted = true;
                    port = await EnsureBackend().ConfigureAwait(false);
                } finally { gate.Release(); }
                upstream = new TcpClient { NoDelay = true };
                lock (lifetime) {
                    shutdown.Token.ThrowIfCancellationRequested();
                    clients.Add(upstream);
                }
                await upstream.ConnectAsync(IPAddress.Loopback, port).ConfigureAwait(false);
                NetworkStream input = client.GetStream(), output = upstream.GetStream();
                await output.WriteAsync(packet.Header, 0, packet.Header.Length, shutdown.Token).ConfigureAwait(false);
                if (packet.BodyCount > 0)
                    await output.WriteAsync(packet.Buffer, packet.BodyOffset, packet.BodyCount, shutdown.Token).ConfigureAwait(false);
                packet = null;
                forwarding = true;
                upload = input.CopyToAsync(output, 16384, shutdown.Token);
                download = output.CopyToAsync(input, 16384, shutdown.Token);
                Task first = await Task.WhenAny(upload, download).ConfigureAwait(false);
                await first.ConfigureAwait(false);
                if (first == upload) {
                    // A write-half-close still permits the complete response.
                    upstream.Client.Shutdown(SocketShutdown.Send);
                    await download.ConfigureAwait(false);
                }
            }
        } catch (Exception error) { failure = error; }
        // Keep awaits outside catch/finally for the system C# 5 compiler.
        if (failure != null && !disposed) {
            if (!(failure is IOException) && !(failure is SocketException) &&
                    !(failure is ObjectDisposedException) && !(failure is OperationCanceledException) &&
                    !(failure is UnauthorizedAccessException))
                log("请求未完成：" + failure.Message);
            if (!forwarding) {
                try {
                    string status = failure is UnauthorizedAccessException ? "403 Forbidden" : "503 Service Unavailable";
                    byte[] response = Encoding.ASCII.GetBytes("HTTP/1.1 " + status + "\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
                    await client.GetStream().WriteAsync(response, 0, response.Length, shutdown.Token).ConfigureAwait(false);
                } catch (Exception) { }
            }
        }
        client.Close();
        if (upstream != null) upstream.Close();
        // Observe each direction even if creating the other copy failed.
        if (upload != null) { try { await upload.ConfigureAwait(false); } catch (Exception) { } }
        if (download != null) { try { await download.ConfigureAwait(false); } catch (Exception) { } }
        lock (lifetime) { clients.Remove(client); if (upstream != null) clients.Remove(upstream); }
        if (counted) {
            await gate.WaitAsync().ConfigureAwait(false);
            try {
                active--;
                if (active == 0) {
                    idleSince = Stopwatch.GetTimestamp();
                    lock (lifetime) { if (!disposed) idle.Change(IdleMilliseconds, Timeout.Infinite); }
                }
            } finally { gate.Release(); }
        }
    }

    private async void TrySleep()
    {
        try {
            await gate.WaitAsync(shutdown.Token).ConfigureAwait(false);
            try {
                if (disposed || active != 0 || backend == null) return;
                double elapsed = (Stopwatch.GetTimestamp() - idleSince) * 1000.0 / Stopwatch.Frequency;
                if (elapsed < IdleMilliseconds) {
                    lock (lifetime) {
                        if (!disposed) idle.Change(Math.Max(1, (int)Math.Ceiling(IdleMilliseconds - elapsed)), Timeout.Infinite);
                    }
                    return;
                }
                Backend current = backend;
                if (!current.Exited && !await CanSleep(current.Port).ConfigureAwait(false)) {
                    lock (lifetime) { if (!disposed) idle.Change(IdleMilliseconds, Timeout.Infinite); }
                    return;
                }
                lock (lifetime) {
                    if (disposed) return;
                    backend = null;
                    current.Dispose();
                }
                state("休眠待命");
                log("后端已休眠并释放进程；再次访问原地址可自动唤醒。");
            } finally { gate.Release(); }
        } catch (OperationCanceledException) { }
        catch (ObjectDisposedException) { }
        catch (Exception error) {
            if (!disposed) {
                log("未能确认后端可休眠，继续保留服务：" + error.Message);
                lock (lifetime) { if (!disposed) idle.Change(IdleMilliseconds, Timeout.Infinite); }
            }
        }
    }

    private async Task<bool> CanSleep(int port)
    {
        var request = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:" + port + "/api/health");
        request.Proxy = null;
        request.KeepAlive = false;
        request.Headers["X-Simple-Live"] = "web";
        using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token))
        using (timeout.Token.Register(request.Abort)) {
            timeout.CancelAfter(3000);
            using (var response = await request.GetResponseAsync().ConfigureAwait(false))
            using (var reader = new StreamReader(response.GetResponseStream(), Encoding.UTF8)) {
                string json = await reader.ReadToEndAsync().ConfigureAwait(false);
                var health = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(json);
                object allowed;
                return health != null && health.TryGetValue("canSleep", out allowed) &&
                    allowed is bool && (bool)allowed;
            }
        }
    }

    public void Dispose()
    {
        lock (lifetime) {
            if (disposed) return;
            disposed = true;
            idle.Dispose();
            shutdown.Cancel();
            if (listener != null) listener.Stop();
            foreach (TcpClient client in clients) client.Close();
            clients.Clear();
            if (backend != null) { backend.Dispose(); backend = null; }
        }
    }

    private async void AcceptClients()
    {
        try {
            while (!disposed) {
                TcpClient client = await listener.AcceptTcpClientAsync().ConfigureAwait(false);
                lock (lifetime) {
                    if (disposed || clients.Count >= 128) { client.Close(); continue; }
                    clients.Add(client);
                }
                ServeClient(client);
            }
        } catch (Exception error) {
            if (!disposed) { failure("本机访问入口已停止：" + error.Message); Dispose(); }
        }
    }
}
