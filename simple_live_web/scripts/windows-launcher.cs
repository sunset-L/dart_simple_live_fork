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
    private readonly Button openButton = new Button();
    private readonly Label status = new Label();
    private readonly Label address = new Label();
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
        SuspendLayout();
        AutoScaleDimensions = new SizeF(96F, 96F);
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font("Microsoft YaHei UI", 9F);
        BackColor = Color.FromArgb(247, 248, 250);
        ForeColor = Color.FromArgb(37, 42, 52);
        MinimumSize = new Size(740, 500);
        ClientSize = new Size(936, 600);
        StartPosition = FormStartPosition.CenterScreen;
        KeyPreview = true;
        input.Enabled = send.Enabled = false;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);

        var layout = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 6,
            Padding = new Padding(24, 16, 24, 8)
        };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 72));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, portable ? 0 : 86));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 32));
        Controls.Add(layout);

        var heading = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2, Margin = Padding.Empty
        };
        heading.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        heading.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 128));
        heading.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
        heading.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        heading.Controls.Add(new Label {
            Text = "Simple Live Web", Dock = DockStyle.Fill, Margin = Padding.Empty,
            Font = new Font(Font.FontFamily, 19F, FontStyle.Bold),
            TextAlign = ContentAlignment.MiddleLeft
        }, 0, 0);
        heading.Controls.Add(new Label {
            Text = portable ? "便携版  /  服务控制台" : "开发版  /  服务控制台",
            Dock = DockStyle.Fill, Margin = Padding.Empty,
            ForeColor = Color.FromArgb(123, 132, 145), TextAlign = ContentAlignment.TopLeft
        }, 0, 1);
        status.Dock = DockStyle.Fill;
        status.Margin = new Padding(8, 4, 0, 4);
        status.TextAlign = ContentAlignment.MiddleCenter;
        status.Font = new Font(Font, FontStyle.Bold);
        heading.Controls.Add(status, 1, 0);
        SetStatus("正在启动", Color.FromArgb(50, 132, 217));
        layout.Controls.Add(heading, 0, 0);

        var connection = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1,
            BackColor = Color.White, Padding = new Padding(12, 6, 6, 6), Margin = Padding.Empty
        };
        connection.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        connection.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 112));
        address.Text = "服务就绪后将在这里显示访问地址";
        address.Dock = DockStyle.Fill;
        address.TextAlign = ContentAlignment.MiddleLeft;
        address.AutoEllipsis = true;
        address.Margin = Padding.Empty;
        address.ForeColor = Color.FromArgb(123, 132, 145);
        address.AccessibleName = "服务访问地址";
        StyleButton(openButton, "打开网页", true);
        openButton.Dock = DockStyle.Fill;
        openButton.Margin = Padding.Empty;
        openButton.Enabled = false;
        openButton.Click += delegate { OpenPage(); };
        connection.Controls.Add(address, 0, 0);
        connection.Controls.Add(openButton, 1, 0);
        layout.Controls.Add(connection, 0, 1);

        var logHeading = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, Margin = Padding.Empty
        };
        logHeading.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
        logHeading.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
        logHeading.Controls.Add(new Label {
            Text = "运行日志", Dock = DockStyle.Fill, Margin = Padding.Empty,
            Font = new Font(Font, FontStyle.Bold), TextAlign = ContentAlignment.MiddleLeft
        }, 0, 0);
        logHeading.Controls.Add(new Label {
            Text = "实时输出 · 可选中复制", Dock = DockStyle.Fill, Margin = Padding.Empty,
            ForeColor = Color.FromArgb(123, 132, 145), TextAlign = ContentAlignment.MiddleRight
        }, 1, 0);
        layout.Controls.Add(logHeading, 0, 2);

        var logPanel = new Panel {
            Dock = DockStyle.Fill, Margin = Padding.Empty, Padding = new Padding(16, 12, 12, 12),
            BackColor = Color.FromArgb(24, 27, 33)
        };
        output.Dock = DockStyle.Fill;
        output.ReadOnly = true;
        output.BorderStyle = BorderStyle.None;
        output.BackColor = logPanel.BackColor;
        output.ForeColor = Color.FromArgb(237, 240, 244);
        output.Font = new Font("Consolas", 10F);
        output.WordWrap = false;
        output.DetectUrls = false;
        output.AccessibleName = "运行日志";
        logPanel.Controls.Add(output);
        layout.Controls.Add(logPanel, 0, 3);
        if (!portable)
        {
            var prompt = new TableLayoutPanel {
                Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2,
                Margin = new Padding(0, 12, 0, 0), Padding = new Padding(12, 0, 12, 10),
                BackColor = Color.White
            };
            prompt.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            prompt.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
            prompt.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            prompt.Controls.Add(new Label {
                Text = "环境确认  ·  仅在日志要求时启用，回车确认准备，输入其他内容取消。",
                Dock = DockStyle.Fill, Margin = Padding.Empty, AutoEllipsis = true,
                ForeColor = Color.FromArgb(123, 132, 145), TextAlign = ContentAlignment.MiddleLeft
            }, 0, 0);
            var row = new TableLayoutPanel {
                Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, Margin = Padding.Empty
            };
            row.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            row.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 88));
            input.Dock = DockStyle.Fill;
            input.Margin = new Padding(0, 2, 10, 0);
            input.BorderStyle = BorderStyle.FixedSingle;
            input.AccessibleName = "环境准备确认输入";
            StyleButton(send, "发送", false);
            send.Dock = DockStyle.Fill;
            send.Margin = Padding.Empty;
            row.Controls.Add(input, 0, 0);
            row.Controls.Add(send, 1, 0);
            prompt.Controls.Add(row, 0, 1);
            layout.Controls.Add(prompt, 0, 4);
            send.Click += delegate { SendInput(); };
            input.KeyDown += delegate(object sender, KeyEventArgs e) {
                if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; SendInput(); }
            };
        }
        layout.Controls.Add(new Label {
            Text = "关闭窗口时可选择后台运行   ·   Ctrl+C 退出服务   ·   关闭网页不影响服务",
            Dock = DockStyle.Fill, Margin = Padding.Empty, AutoEllipsis = true,
            ForeColor = Color.FromArgb(123, 132, 145), TextAlign = ContentAlignment.MiddleLeft
        }, 0, 5);
        ResumeLayout(true);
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
                    (!output.Focused || output.SelectionLength == 0))
            {
                e.SuppressKeyPress = true;
                StopAndClose();
            }
        };
        timer.Interval = 250;
        timer.Tick += delegate { ReadServerState(); };
    }

    private static void StyleButton(Button button, string text, bool primary)
    {
        button.Text = text;
        button.FlatStyle = FlatStyle.Flat;
        button.FlatAppearance.BorderSize = primary ? 0 : 1;
        button.FlatAppearance.BorderColor = Color.FromArgb(230, 233, 238);
        button.BackColor = primary ? Color.FromArgb(50, 132, 217) : Color.White;
        button.ForeColor = primary ? Color.White : Color.FromArgb(37, 42, 52);
        button.UseVisualStyleBackColor = false;
        button.Cursor = Cursors.Hand;
    }

    private void SetStatus(string text, Color color)
    {
        status.Text = "●  " + text;
        status.ForeColor = color;
        status.BackColor = Color.FromArgb((color.R + 2295) / 10,
            (color.G + 2295) / 10, (color.B + 2295) / 10);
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
            SetStatus("启动失败", Color.FromArgb(207, 79, 91));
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
                        SetStatus("等待确认", Color.FromArgb(164, 112, 30));
                        if (Visible) input.Focus();
                    }
                }
                string text = File.ReadAllText(readyFile);
                Uri url;
                if (text.EndsWith("\n", StringComparison.Ordinal) &&
                        Uri.TryCreate(text.Trim(), UriKind.Absolute, out url) &&
                        url.Scheme == "http" && url.Host == "127.0.0.1") {
                    webUrl = url.AbsoluteUri;
                    openItem.Enabled = openButton.Enabled = true;
                    address.Text = "访问地址  ·  " + webUrl;
                    address.ForeColor = ForeColor;
                    SetStatus("运行中", Color.FromArgb(37, 137, 99));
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
            openItem.Enabled = openButton.Enabled = false;
            SetStatus(code == 0 ? "已停止" : "服务异常",
                code == 0 ? Color.FromArgb(123, 132, 145) : Color.FromArgb(207, 79, 91));
            ShowOutput();
        }
    }

    private void SendInput()
    {
        if (!input.Enabled || ended || child == null || child.HasExited) return;
        try {
            File.WriteAllText(readyFile + ".answer", input.Text + "\n", new UTF8Encoding(false));
            input.Clear();
            SetStatus("正在准备", Color.FromArgb(50, 132, 217));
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
