using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Simple Live Web")]
[assembly: AssemblyProduct("Simple Live Web")]

internal static class WindowsLauncher
{
    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            string root = AppDomain.CurrentDomain.BaseDirectory;
            bool portable = true;
            bool noBrowser = false;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--root" && i + 1 < args.Length)
                    root = Path.GetFullPath(args[++i]);
                else if (args[i] == "--development")
                    portable = false;
                else if (args[i] == "--no-browser")
                    noBrowser = true;
                else
                    throw new ArgumentException("无法识别的启动参数：" + args[i]);
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            using (var window = new LauncherWindow(root, portable, noBrowser))
                Application.Run(window);
            return 0;
        }
        catch (Exception error)
        {
            MessageBox.Show("启动失败：" + error.Message, "Simple Live Web",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}

internal sealed class LauncherWindow : Form
{
    private readonly string root;
    private readonly bool portable;
    private readonly bool noBrowser;
    private readonly RichTextBox output = new RichTextBox();
    private readonly TextBox input = new TextBox();
    private readonly Button send = new Button();
    private readonly ConcurrentQueue<string> pending = new ConcurrentQueue<string>();
    private readonly NotifyIcon tray = new NotifyIcon();
    private readonly ContextMenuStrip menu = new ContextMenuStrip();
    private readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
    private readonly ToolStripItem openItem;
    private SimpleLiveProcessGroup group;
    private EventWaitHandle gate;
    private Process child;
    private string readyFile;
    private string webUrl;
    private bool stopping;
    private bool ended;
    private bool disposed;
    private bool childOwned;

    internal LauncherWindow(string root, bool portable, bool noBrowser)
    {
        this.root = root;
        this.portable = portable;
        this.noBrowser = noBrowser;
        Text = portable ? "Simple Live Web - 运行日志" : "Simple Live Web 开发版 - 运行日志";
        MinimumSize = new Size(640, 360);
        Size = new Size(920, 540);
        StartPosition = FormStartPosition.CenterScreen;
        KeyPreview = true;
        input.Enabled = send.Enabled = false;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        output.Dock = DockStyle.Fill;
        output.ReadOnly = true;
        output.BackColor = Color.FromArgb(25, 25, 25);
        output.ForeColor = Color.Gainsboro;
        output.Font = new Font("Consolas", 10);
        output.WordWrap = false;
        output.DetectUrls = false;
        Controls.Add(output);
        if (!portable)
        {
            var panel = new Panel { Dock = DockStyle.Bottom, Height = 66 };
            var hint = new Label {
                Text = "仅在日志要求输入时使用；直接回车可确认环境准备，输入其他内容可取消。",
                Dock = DockStyle.Top, Height = 28, AutoEllipsis = true
            };
            send.Text = "发送";
            send.Dock = DockStyle.Right;
            send.Width = 72;
            input.Dock = DockStyle.Fill;
            var row = new Panel { Dock = DockStyle.Fill };
            row.Controls.Add(input);
            row.Controls.Add(send);
            panel.Controls.Add(row);
            panel.Controls.Add(hint);
            Controls.Add(panel);
            send.Click += delegate { SendInput(); };
            input.KeyDown += delegate(object sender, KeyEventArgs e) {
                if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; SendInput(); }
            };
        }
        openItem = menu.Items.Add("打开网页");
        openItem.Enabled = false;
        openItem.Click += delegate { OpenPage(); };
        menu.Items.Add("显示运行日志").Click += delegate { ShowOutput(); };
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("退出 Simple Live Web").Click += delegate { StopAndClose(); };
        tray.Icon = Icon;
        tray.Text = portable ? "Simple Live Web" : "Simple Live Web 开发版";
        tray.ContextMenuStrip = menu;
        tray.DoubleClick += delegate { OpenPage(); };
        // A foreground window has no tray icon. Only an explicit background choice creates one.
        tray.Visible = false;
        Shown += delegate { StartServer(); };
        FormClosing += OnWindowClosing;
        KeyDown += delegate(object sender, KeyEventArgs e) {
            if (e.Control && e.KeyCode == Keys.C &&
                    (ActiveControl != output || output.SelectionLength == 0))
            {
                e.SuppressKeyPress = true;
                StopAndClose();
            }
        };
        timer.Interval = 250;
        timer.Tick += delegate { ReadServerState(); };
    }

    private void StartServer()
    {
        try
        {
            string script = Path.Combine(root, "scripts", "start-windows.ps1");
            if (!File.Exists(script)) throw new FileNotFoundException("缺少启动脚本，请保留完整目录。", script);
            readyFile = Path.GetTempFileName();
            string gateName = "Local\\SimpleLiveWeb-" + Guid.NewGuid().ToString("N");
            gate = new EventWaitHandle(false, EventResetMode.ManualReset, gateName);
            group = new SimpleLiveProcessGroup();
            var info = new ProcessStartInfo {
                FileName = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"),
                Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File \"" + script +
                    "\" -Worker -NoTray" + (portable ? " -Portable" : "") + (noBrowser ? " -NoBrowser" : ""),
                WorkingDirectory = root,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            info.EnvironmentVariables["SIMPLE_LIVE_LAUNCHER_READY_FILE"] = readyFile;
            info.EnvironmentVariables["SIMPLE_LIVE_LAUNCHER_GATE"] = gateName;
            child = new Process { StartInfo = info };
            child.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e) {
                if (e.Data != null) pending.Enqueue(e.Data);
            };
            child.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e) {
                if (e.Data != null) pending.Enqueue(e.Data);
            };
            child.Start();
            // The worker waits for this gate before spawning anything; no child escapes the job.
            group.Attach(child);
            childOwned = true;
            child.BeginOutputReadLine();
            child.BeginErrorReadLine();
            gate.Set();
            pending.Enqueue("关闭此窗口时会询问是否后台运行；选择“否”或按 Ctrl+C 将退出服务。");
            timer.Start();
        }
        catch (Exception error)
        {
            ended = true;
            StopServer();
            pending.Enqueue("启动失败：" + error.Message);
            FlushOutput();
            input.Enabled = send.Enabled = false;
        }
    }

    private void FlushOutput()
    {
        string line;
        var text = new StringBuilder();
        for (int i = 0; i < 300 && pending.TryDequeue(out line); i++) text.AppendLine(line);
        if (text.Length == 0) return;
        if (output.TextLength > 250000) {
            output.Select(0, output.TextLength - 125000);
            output.SelectedText = "";
        }
        output.AppendText(text.ToString());
        output.SelectionStart = output.TextLength;
        output.ScrollToCaret();
    }

    private void ReadServerState()
    {
        FlushOutput();
        if (webUrl == null && readyFile != null)
        {
            try {
                string request = readyFile + ".prompt";
                if (File.Exists(request)) {
                    string prompt = File.ReadAllText(request);
                    if (prompt.EndsWith("\n", StringComparison.Ordinal)) {
                        File.Delete(request);
                        pending.Enqueue(prompt.TrimEnd());
                        input.Enabled = send.Enabled = true;
                        if (Visible) input.Focus();
                    }
                }
                string text = File.ReadAllText(readyFile);
                Uri url;
                if (text.EndsWith("\n", StringComparison.Ordinal) &&
                        Uri.TryCreate(text.Trim(), UriKind.Absolute, out url) &&
                        url.Scheme == "http" && url.Host == "127.0.0.1") {
                    webUrl = url.AbsoluteUri;
                    openItem.Enabled = true;
                    input.Enabled = send.Enabled = false;
                }
            } catch (IOException) { }
        }
        if (!ended && child != null && child.HasExited)
        {
            ended = true;
            int code = child.ExitCode;
            StopServer();
            pending.Enqueue(code == 0 ? "服务已结束，可以关闭窗口。" :
                "服务已退出（退出码 " + code + "），本次子进程已清理，请查看上方日志。");
            FlushOutput();
            input.Enabled = send.Enabled = false;
            openItem.Enabled = false;
            ShowOutput();
        }
    }

    private void SendInput()
    {
        if (!input.Enabled || ended || child == null || child.HasExited) return;
        try {
            File.WriteAllText(readyFile + ".answer", input.Text + "\n", new UTF8Encoding(false));
            input.Clear();
            input.Enabled = send.Enabled = false;
        } catch (IOException error) { pending.Enqueue("输入失败：" + error.Message); }
    }

    private void OpenPage()
    {
        if (webUrl == null) { ShowOutput(); return; }
        try { Process.Start(new ProcessStartInfo(webUrl) { UseShellExecute = true }); }
        catch (Exception error) {
            ShowOutput();
            MessageBox.Show(this, "无法打开浏览器，请手动访问：" + webUrl + "\r\n" + error.Message,
                "Simple Live Web", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    private void ShowOutput()
    {
        tray.Visible = false;
        Show();
        WindowState = FormWindowState.Normal;
        Activate();
    }

    private void OnWindowClosing(object sender, FormClosingEventArgs e)
    {
        if (!stopping && e.CloseReason == CloseReason.UserClosing &&
                !ended && child != null && !child.HasExited)
        {
            var result = MessageBox.Show(this,
                "是否转到后台运行？\r\n\r\n选择“是”：隐藏窗口，保留服务和右下角托盘图标。\r\n选择“否”：正常退出并停止本次服务。",
                "Simple Live Web", MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                MessageBoxDefaultButton.Button2);
            if (result == DialogResult.Yes && !ended && !child.HasExited)
            {
                e.Cancel = true;
                tray.Visible = true;
                Hide();
                return;
            }
        }
        stopping = true;
    }

    private void StopAndClose()
    {
        stopping = true;
        Close();
    }

    private void StopServer()
    {
        if (group != null) { group.Dispose(); group = null; }
        if (child != null) {
            try {
                if (!child.HasExited) {
                    // Closing an owning job already terminates the worker; avoid a racing second Kill.
                    if (!childOwned) child.Kill();
                    child.WaitForExit(5000);
                }
            } catch (InvalidOperationException) { }
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing && !disposed)
        {
            disposed = true;
            timer.Stop();
            StopServer();
            tray.Visible = false;
            tray.Dispose();
            menu.Dispose();
            timer.Dispose();
            if (child != null) child.Dispose();
            if (gate != null) gate.Dispose();
            if (readyFile != null) {
                foreach (string path in new[] { readyFile, readyFile + ".prompt", readyFile + ".answer" }) {
                    try { File.Delete(path); } catch (IOException) { }
                }
            }
        }
        base.Dispose(disposing);
    }
}
