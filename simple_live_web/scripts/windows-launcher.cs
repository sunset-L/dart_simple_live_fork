using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.IO.Pipes;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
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
            using (var instance = new LauncherInstance(portable)) {
                if (!instance.IsPrimary) {
                    instance.ActivateExisting();
                    return 0;
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                using (var window = new LauncherWindow(root, portable, noBrowser)) {
                    instance.Listen(window);
                    Application.Run(window);
                }
            }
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

// One GUI per user/session and mode, independent of the executable's folder.
internal sealed class LauncherInstance : IDisposable
{
    private readonly string pipeName;
    private readonly Mutex mutex;
    private readonly object lifetime = new object();
    private NamedPipeServerStream activationPipe;
    private volatile bool disposed;
    internal bool IsPrimary { get; private set; }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetNamedPipeServerProcessId(
        Microsoft.Win32.SafeHandles.SafePipeHandle pipe, out uint processId);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool AllowSetForegroundWindow(uint processId);

    internal LauncherInstance(bool portable)
    {
        using (var identity = WindowsIdentity.GetCurrent())
        using (var process = Process.GetCurrentProcess())
            pipeName = "SimpleLiveWeb-" + identity.User.Value + "-" + process.SessionId +
                (portable ? "-portable" : "-development");
        mutex = new Mutex(false, "Local\\" + pipeName);
        try { IsPrimary = mutex.WaitOne(0); }
        catch (AbandonedMutexException) { IsPrimary = true; }
    }

    internal void ActivateExisting()
    {
        try {
            using (var client = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut)) {
                // Wait for the first launcher to finish creating its hidden UI shell.
                client.Connect(5000);
                uint processId;
                if (GetNamedPipeServerProcessId(client.SafePipeHandle, out processId))
                    AllowSetForegroundWindow(processId);
                client.WriteByte(1);
            }
        } catch (Exception error) {
            throw new InvalidOperationException(
                "应用已在运行，但暂时无法唤醒面板；请稍后重试，或从托盘打开面板。", error);
        }
    }

    internal void Listen(LauncherWindow window)
    {
        // Create only the lightweight shell; panel controls remain lazy in silent mode.
        if (window.Handle == IntPtr.Zero) throw new InvalidOperationException("无法创建面板窗口");
        ReceiveActivations(window, CreateActivationPipe());
    }

    private NamedPipeServerStream CreateActivationPipe()
    {
        lock (lifetime) {
            if (disposed) return null;
            // A previous client's closing handle must not block the next request.
            activationPipe = new NamedPipeServerStream(pipeName, PipeDirection.InOut,
                NamedPipeServerStream.MaxAllowedServerInstances,
                PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
            return activationPipe;
        }
    }

    private async void ReceiveActivations(LauncherWindow window, NamedPipeServerStream pipe)
    {
        try {
            while (pipe != null) {
                try {
                    await pipe.WaitForConnectionAsync().ConfigureAwait(false);
                    using (var timeout = new CancellationTokenSource(5000)) {
                        var request = new byte[1];
                        int count = await pipe.ReadAsync(request, 0, request.Length,
                            timeout.Token).ConfigureAwait(false);
                        if (count == 1 && request[0] == 1 && !disposed)
                            window.ActivateExistingInstance();
                    }
                } catch (IOException) { }
                catch (OperationCanceledException) { }
                finally {
                    lock (lifetime) {
                        if (Object.ReferenceEquals(activationPipe, pipe)) activationPipe = null;
                        pipe.Dispose();
                    }
                }
                // A disconnected/timed-out second launcher never stops future activations.
                pipe = CreateActivationPipe();
            }
        } catch (Exception error) {
            if (!disposed) window.ReportActivationFailure(error.Message);
        }
    }

    public void Dispose()
    {
        lock (lifetime) {
            disposed = true;
            if (activationPipe != null) activationPipe.Dispose();
            activationPipe = null;
        }
        if (IsPrimary) mutex.ReleaseMutex();
        mutex.Dispose();
    }
}

internal sealed class LauncherWindow : Form
{
    private readonly string root;
    private readonly bool portable;
    private readonly bool noBrowser;
    private readonly LauncherPreferences preferences;
    private CheckBox silentStartOption;
    private CheckBox openBrowserOption;
    private CheckBox skipCloseConfirmationOption;
    private RichTextBox output;
    private Button copyButton;
    private Label logSummary;
    private TableLayoutPanel logColumns;
    private Font logTimeFont;
    private Font logLevelFont;
    private readonly List<Font> panelFonts = new List<Font>();
    private static readonly Lazy<Regex> terminalCodes = new Lazy<Regex>(delegate { return new Regex(
        @"\x1B(?:\][^\x07\x1B]*(?:\x07|\x1B\\)|\[[0-?]*[ -/]*[@-~]|[@-_])",
        RegexOptions.Compiled); });
    private Button openButton;
    private Label status;
    private Label address;
    private ComboBox lanAddresses;
    private Button copyLanButton;
    private Button openLanButton;
    private string statusText = "正在启动";
    private Color statusColor = Color.FromArgb(50, 132, 217);
    private readonly ConcurrentQueue<string> pending = new ConcurrentQueue<string>();
    private readonly NotifyIcon tray = new NotifyIcon();
    private readonly ContextMenuStrip menu = new ContextMenuStrip();
    private readonly object outputLock = new object();
    private volatile bool captureOutput;
    private int outputScheduled;
    private bool startScheduled;
    private readonly string eventPrefix = "SimpleLiveWeb:" + Guid.NewGuid().ToString("N") + ":";
    private readonly ToolStripItem openItem;
    private SimpleLiveProcessGroup group;
    private EventWaitHandle gate;
    private EventWaitHandle answerEvent;
    private Process child;
    private WindowsPortableHost portableHost;
    private string readyFile;
    private string webUrl;
    private bool stopping;
    private bool ended;
    private bool disposed;
    private bool childOwned;
    private bool confirmingSetup;
    private bool confirmingClose;
    private int logCount;

    internal LauncherWindow(string root, bool portable, bool noBrowser)
    {
        this.root = root;
        this.portable = portable;
        this.noBrowser = noBrowser;
        preferences = LauncherPreferences.Load(portable);
        Text = portable ? "Simple Live Web - 运行日志" : "Simple Live Web 开发版 - 运行日志";
        AutoScaleDimensions = new SizeF(96F, 96F);
        AutoScaleMode = AutoScaleMode.Dpi;
        BackColor = Color.FromArgb(247, 248, 250);
        ForeColor = Color.FromArgb(37, 42, 52);
        MinimumSize = new Size(740, 540);
        ClientSize = new Size(936, 640);
        StartPosition = FormStartPosition.CenterScreen;
        KeyPreview = true;
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);

        openItem = menu.Items.Add("打开网页");
        openItem.Enabled = false;
        openItem.Click += delegate { OpenPage(); };
        menu.Items.Add("打开应用面板").Click += delegate { ShowOutput(); };
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(portable ? "退出 Simple Live Web" : "退出 Simple Live Dev").Click += delegate { StopAndClose(); };
        tray.Icon = Icon;
        tray.Text = portable ? "Simple Live Web" : "Simple Live Web 开发版";
        tray.ContextMenuStrip = menu;
        tray.DoubleClick += delegate { ShowOutput(); };
        FormClosing += OnWindowClosing;
        NetworkChange.NetworkAddressChanged += OnNetworkAddressChanged;
        KeyDown += delegate(object sender, KeyEventArgs e) {
            if (e.Control && e.KeyCode == Keys.C &&
                    (output == null || !output.Focused || output.SelectionLength == 0))
            {
                e.SuppressKeyPress = true;
                StopAndClose();
            }
        };
    }

    private Font OwnPanelFont(Font font)
    {
        panelFonts.Add(font);
        return font;
    }

    private void EnsurePanel()
    {
        if (output != null) return;
        SuspendLayout();
        silentStartOption = new CheckBox();
        openBrowserOption = new CheckBox();
        skipCloseConfirmationOption = new CheckBox();
        output = new RichTextBox();
        copyButton = new Button();
        logSummary = new Label();
        logColumns = new TableLayoutPanel();
        openButton = new Button();
        status = new Label();
        address = new Label();
        lanAddresses = new ComboBox();
        copyLanButton = new Button();
        openLanButton = new Button();
        logTimeFont = OwnPanelFont(new Font("Consolas", 9F));
        logLevelFont = OwnPanelFont(new Font("Microsoft YaHei UI", 9F, FontStyle.Bold));
        Font = OwnPanelFont(new Font("Microsoft YaHei UI", 9F));

        // Each rebuilt panel owns its DPI baseline; the hidden shell may already be scaled.
        var panel = new UserControl();
        panel.SuspendLayout();
        panel.AutoScaleDimensions = new SizeF(96F, 96F);
        panel.AutoScaleMode = AutoScaleMode.Dpi;
        panel.Dock = DockStyle.Fill;

        var layout = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 6,
            Padding = new Padding(24, 16, 24, 8)
        };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 72));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 108));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 32));
        panel.Controls.Add(layout);

        var heading = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2, Margin = Padding.Empty
        };
        heading.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        heading.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 128));
        heading.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
        heading.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        heading.Controls.Add(new Label {
            Text = "Simple Live Web", Dock = DockStyle.Fill, Margin = Padding.Empty,
            Font = OwnPanelFont(new Font(Font.FontFamily, 19F, FontStyle.Bold)),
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
        status.Font = OwnPanelFont(new Font(Font, FontStyle.Bold));
        heading.Controls.Add(status, 1, 0);
        SetStatus(statusText, statusColor);
        layout.Controls.Add(heading, 0, 0);

        var connectionCard = new LauncherCard {
            Dock = DockStyle.Fill, Margin = Padding.Empty, Padding = new Padding(16, 10, 10, 10)
        };
        var connection = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 2,
            BackColor = Color.White, Margin = Padding.Empty, Padding = Padding.Empty
        };
        connection.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 68));
        connection.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        connection.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 96));
        connection.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 96));
        // Explicit row sizing keeps centered text and buttons within the card at high DPI.
        connection.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        connection.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        address.Text = "等待服务就绪后显示访问地址";
        address.Dock = DockStyle.Fill;
        address.TextAlign = ContentAlignment.MiddleLeft;
        address.AutoEllipsis = true;
        address.Margin = Padding.Empty;
        address.ForeColor = Color.FromArgb(123, 132, 145);
        address.AccessibleName = "服务访问地址";
        StyleButton(openButton, "打开网页", true);
        openButton.Dock = DockStyle.Fill;
        openButton.Margin = new Padding(6, 3, 0, 3);
        openButton.Enabled = false;
        openButton.Click += delegate { OpenPage(); };
        connection.Controls.Add(address, 0, 0);
        connection.SetColumnSpan(address, 3);
        connection.Controls.Add(openButton, 3, 0);
        connection.Controls.Add(new Label {
            Text = "局域网", Dock = DockStyle.Fill, Margin = Padding.Empty,
            TextAlign = ContentAlignment.MiddleLeft, ForeColor = Color.FromArgb(123, 132, 145)
        }, 0, 1);
        lanAddresses.Dock = DockStyle.None;
        lanAddresses.Anchor = AnchorStyles.Left | AnchorStyles.Right;
        lanAddresses.Margin = new Padding(0, 3, 0, 3);
        lanAddresses.DropDownStyle = ComboBoxStyle.DropDownList;
        lanAddresses.DropDownWidth = 440;
        lanAddresses.AccessibleName = "局域网访问地址";
        connection.Controls.Add(lanAddresses, 1, 1);
        StyleButton(copyLanButton, "复制地址", false);
        copyLanButton.Dock = DockStyle.Fill;
        copyLanButton.Margin = new Padding(6, 3, 0, 3);
        copyLanButton.Click += delegate { CopyLanAddress(); };
        connection.Controls.Add(copyLanButton, 2, 1);
        StyleButton(openLanButton, "打开", false);
        openLanButton.Dock = DockStyle.Fill;
        openLanButton.Margin = new Padding(6, 3, 0, 3);
        openLanButton.Click += delegate { OpenPage(lanAddresses.SelectedItem as string); };
        connection.Controls.Add(openLanButton, 3, 1);
        connectionCard.Controls.Add(connection);
        layout.Controls.Add(connectionCard, 0, 1);

        var options = new FlowLayoutPanel {
            Dock = DockStyle.Fill, WrapContents = false,
            Margin = Padding.Empty, Padding = new Padding(0, 8, 0, 0)
        };
        silentStartOption.Text = "静默启动";
        silentStartOption.AutoSize = true;
        silentStartOption.Margin = new Padding(0, 2, 24, 0);
        silentStartOption.Checked = preferences.SilentStart;
        silentStartOption.AccessibleDescription = "下次启动直接进入托盘，不显示日志窗口";
        openBrowserOption.Text = "自动打开浏览器";
        openBrowserOption.AutoSize = true;
        openBrowserOption.Margin = new Padding(0, 2, 24, 0);
        openBrowserOption.Checked = preferences.OpenBrowser;
        skipCloseConfirmationOption.Text = "关闭时自动托盘";
        skipCloseConfirmationOption.AutoSize = true;
        skipCloseConfirmationOption.Margin = new Padding(0, 2, 24, 0);
        skipCloseConfirmationOption.Checked = preferences.SkipCloseConfirmation;
        skipCloseConfirmationOption.AccessibleDescription =
            "关闭应用面板时不再询问，按上次确认的选择执行；尚未选择时默认保留托盘";
        silentStartOption.CheckedChanged += delegate { SaveOptions(); };
        openBrowserOption.CheckedChanged += delegate { SaveOptions(); };
        skipCloseConfirmationOption.CheckedChanged += delegate { SaveOptions(); };
        options.Controls.Add(silentStartOption);
        options.Controls.Add(openBrowserOption);
        options.Controls.Add(skipCloseConfirmationOption);
        options.Controls.Add(new Label {
            Text = "自动保存 · 静默启动下次生效", AutoSize = true,
            Margin = new Padding(0, 3, 0, 0), ForeColor = Color.FromArgb(123, 132, 145)
        });
        layout.Controls.Add(options, 0, 2);

        var logHeading = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 3, RowCount = 1, Margin = Padding.Empty
        };
        logHeading.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        logHeading.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 210));
        logHeading.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 92));
        logHeading.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        logHeading.Controls.Add(new Label {
            Text = "运行日志", Dock = DockStyle.Fill, Margin = Padding.Empty,
            Font = OwnPanelFont(new Font(Font, FontStyle.Bold)), TextAlign = ContentAlignment.MiddleLeft
        }, 0, 0);
        logSummary.Text = "等待服务输出";
        logSummary.Dock = DockStyle.Fill;
        logSummary.Margin = new Padding(0, 0, 12, 0);
        logSummary.ForeColor = Color.FromArgb(123, 132, 145);
        logSummary.TextAlign = ContentAlignment.MiddleRight;
        logHeading.Controls.Add(logSummary, 1, 0);
        StyleButton(copyButton, "复制日志", false);
        copyButton.Dock = DockStyle.Fill;
        copyButton.Margin = new Padding(0, 7, 0, 7);
        copyButton.Enabled = false;
        copyButton.Click += delegate {
            if (output.TextLength == 0) return;
            try { Clipboard.SetText(output.Text); }
            catch (System.Runtime.InteropServices.ExternalException) {
                MessageBox.Show(this, "剪贴板正被占用，请稍后重试。", "复制日志",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
        };
        logHeading.Controls.Add(copyButton, 2, 0);
        layout.Controls.Add(logHeading, 0, 3);

        var logCard = new LauncherCard {
            Dock = DockStyle.Fill, Margin = Padding.Empty, Padding = new Padding(18, 10, 14, 14)
        };
        var logLayout = new TableLayoutPanel {
            Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2,
            BackColor = Color.White, Margin = Padding.Empty
        };
        logLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        logLayout.RowStyles.Add(new RowStyle(SizeType.Absolute, 32));
        logLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        logColumns.Dock = DockStyle.Fill;
        logColumns.BackColor = Color.White;
        logColumns.ColumnCount = 3;
        logColumns.RowCount = 1;
        logColumns.Margin = Padding.Empty;
        logColumns.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 88));
        logColumns.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 64));
        logColumns.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        logColumns.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        string[] columnNames = { "接收时间", "类型", "内容" };
        for (int i = 0; i < columnNames.Length; i++) {
            logColumns.Controls.Add(new Label {
                Text = columnNames[i], Dock = DockStyle.Fill, Margin = Padding.Empty,
                ForeColor = Color.FromArgb(148, 158, 173), TextAlign = ContentAlignment.MiddleLeft
            }, i, 0);
        }
        logLayout.Controls.Add(logColumns, 0, 0);
        output.Dock = DockStyle.Fill;
        output.Margin = Padding.Empty;
        output.ReadOnly = true;
        output.BorderStyle = BorderStyle.None;
        output.BackColor = Color.White;
        output.ForeColor = Color.FromArgb(51, 65, 85);
        output.Font = OwnPanelFont(new Font("Microsoft YaHei UI", 9.5F));
        output.WordWrap = true;
        output.ScrollBars = RichTextBoxScrollBars.Vertical;
        output.DetectUrls = false;
        output.HideSelection = false;
        output.AccessibleName = "运行日志";
        logLayout.Controls.Add(output, 0, 1);
        logCard.Controls.Add(logLayout);
        layout.Controls.Add(logCard, 0, 4);
        layout.Controls.Add(new Label {
            Text = "关闭窗口可选择保留托盘   ·   Ctrl+C 立即退出   ·   日志可选中复制",
            Dock = DockStyle.Fill, Margin = Padding.Empty, AutoEllipsis = true,
            ForeColor = Color.FromArgb(123, 132, 145), TextAlign = ContentAlignment.MiddleLeft
        }, 0, 5);
        Controls.Add(panel);
        UpdateConnection();
        panel.ResumeLayout(true);
        ResumeLayout(true);
        captureOutput = true;
    }

    protected override void SetVisibleCore(bool value)
    {
        bool start = value && !startScheduled;
        if (start) {
            startScheduled = true;
            if (preferences.SilentStart) {
                value = false;
                EnterTray();
            }
        }
        if (value) EnsurePanel();
        // The empty shell dispatches service/tray events without retaining panel controls.
        if (start && !IsHandleCreated) CreateHandle();
        base.SetVisibleCore(value);
        if (start) PostToUi(StartServer);
    }

    private void SaveOptions()
    {
        if (silentStartOption == null || openBrowserOption == null ||
                skipCloseConfirmationOption == null) return;
        bool changed = preferences.SilentStart != silentStartOption.Checked ||
            preferences.OpenBrowser != openBrowserOption.Checked ||
            preferences.SkipCloseConfirmation != skipCloseConfirmationOption.Checked;
        preferences.SilentStart = silentStartOption.Checked;
        preferences.OpenBrowser = openBrowserOption.Checked;
        preferences.SkipCloseConfirmation = skipCloseConfirmationOption.Checked;
        if (changed) SavePreferences();
    }

    private void SavePreferences()
    {
        try { preferences.Save(); }
        catch (Exception error) {
            if (!(error is IOException) && !(error is UnauthorizedAccessException)) throw;
            MessageBox.Show(this, "无法保存启动选项，下次启动可能恢复默认值：\r\n" + error.Message,
                "启动选项", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    private bool PostToUi(MethodInvoker action)
    {
        if (disposed || IsDisposed || Disposing || !IsHandleCreated) return false;
        try {
            BeginInvoke(new MethodInvoker(delegate {
                if (!disposed && !IsDisposed && !Disposing) action();
            }));
            return true;
        } catch (InvalidOperationException) { return false; }
    }

    private void ScheduleOutput()
    {
        if (Interlocked.CompareExchange(ref outputScheduled, 1, 0) != 0) return;
        if (!PostToUi(DrainOutput)) Interlocked.Exchange(ref outputScheduled, 0);
    }

    private void QueueOutput(string text)
    {
        if (text == null || !captureOutput) return;
        lock (outputLock) {
            if (!captureOutput || pending.Count >= 2048) return;
            pending.Enqueue(text);
        }
        ScheduleOutput();
    }

    private void DrainOutput()
    {
        if (captureOutput) FlushOutput();
        Interlocked.Exchange(ref outputScheduled, 0);
        if (captureOutput && !pending.IsEmpty) ScheduleOutput();
    }

    private void ReceiveOutput(string text)
    {
        if (text == null) return;
        if (!text.StartsWith(eventPrefix, StringComparison.Ordinal)) {
            QueueOutput(text);
            return;
        }
        string message = text.Substring(eventPrefix.Length);
        int separator = message.IndexOf(':');
        if (separator < 0) return;
        string kind = message.Substring(0, separator);
        string payload;
        try { payload = Encoding.UTF8.GetString(Convert.FromBase64String(message.Substring(separator + 1))); }
        catch (FormatException) { return; }
        PostToUi(delegate {
            if (stopping || ended) return;
            if (kind == "ready") ServerReady(payload);
            else if (kind == "prompt" && !confirmingSetup) ConfirmSetup(payload);
        });
    }

    private void EnterTray()
    {
        Hide();
        ReleasePanel();
    }

    private void ReleasePanel()
    {
        lock (outputLock) {
            captureOutput = false;
            string ignored;
            while (pending.TryDequeue(out ignored)) { }
        }
        if (output == null) return;
        SuspendLayout();
        ActiveControl = null;
        while (Controls.Count > 0) Controls[0].Dispose();
        Font = Control.DefaultFont;
        foreach (Font font in panelFonts) font.Dispose();
        panelFonts.Clear();
        silentStartOption = null;
        openBrowserOption = null;
        skipCloseConfirmationOption = null;
        output = null;
        copyButton = null;
        logSummary = null;
        logColumns = null;
        openButton = null;
        status = null;
        address = null;
        lanAddresses = null;
        copyLanButton = null;
        openLanButton = null;
        logTimeFont = null;
        logLevelFont = null;
        logCount = 0;
        ResumeLayout(false);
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
        button.FlatAppearance.MouseOverBackColor = primary ?
            Color.FromArgb(43, 117, 194) : Color.FromArgb(242, 246, 251);
        button.Cursor = Cursors.Hand;
    }

    private void SetStatus(string text, Color color)
    {
        statusText = text;
        statusColor = color;
        if (status == null) return;
        status.Text = "●  " + text;
        status.ForeColor = color;
        status.BackColor = Color.FromArgb((color.R + 2295) / 10,
            (color.G + 2295) / 10, (color.B + 2295) / 10);
    }

    private void StartServer()
    {
        try
        {
            tray.Visible = true;
            if (!String.IsNullOrEmpty(preferences.LoadError)) {
                ShowOutput();
                QueueOutput("无法读取启动选项，已使用默认值：" + preferences.LoadError);
            }
            if (portable) { StartPortableServer(); return; }
            string script = Path.Combine(root, "scripts", "start-windows.ps1");
            if (!File.Exists(script)) throw new FileNotFoundException("缺少启动脚本，请保留完整目录。", script);
            readyFile = Path.GetTempFileName();
            string gateName = "Local\\SimpleLiveWeb-" + Guid.NewGuid().ToString("N");
            gate = new EventWaitHandle(false, EventResetMode.ManualReset, gateName);
            string answerName = gateName + "-answer";
            answerEvent = new EventWaitHandle(false, EventResetMode.AutoReset, answerName);
            group = new SimpleLiveProcessGroup();
            var info = new ProcessStartInfo {
                FileName = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"),
                Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File \"" + script +
                    "\" -Worker -NoTray -NoBrowser" + (portable ? " -Portable" : ""),
                WorkingDirectory = root,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            info.EnvironmentVariables.Remove("FORCE_COLOR");
            info.EnvironmentVariables["NO_COLOR"] = "1";
            info.EnvironmentVariables["SIMPLE_LIVE_LAUNCHER_READY_FILE"] = readyFile;
            info.EnvironmentVariables["SIMPLE_LIVE_LAUNCHER_GATE"] = gateName;
            info.EnvironmentVariables["SIMPLE_LIVE_LAUNCHER_EVENT_PREFIX"] = eventPrefix;
            info.EnvironmentVariables["SIMPLE_LIVE_LAUNCHER_ANSWER_EVENT"] = answerName;
            child = new Process { StartInfo = info, EnableRaisingEvents = true };
            child.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e) { ReceiveOutput(e.Data); };
            child.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e) { QueueOutput(e.Data); };
            child.Exited += delegate { PostToUi(ServerExited); };
            child.Start();
            // The worker waits for this gate before spawning anything; no child escapes the job.
            group.Attach(child);
            childOwned = true;
            child.BeginOutputReadLine();
            child.BeginErrorReadLine();
            gate.Set();
            QueueOutput("服务启动后可关闭窗口选择“保留托盘”；选择“立即关闭”或按 Ctrl+C 退出。");
        }
        catch (Exception error)
        {
            ended = true;
            StopServer();
            ShowOutput();
            SetStatus("启动失败", Color.FromArgb(207, 79, 91));
            QueueOutput("启动失败：" + error.Message);
            FlushOutput();
        }
    }

    private async void StartPortableServer()
    {
        try {
            await Task.Run((Action)ValidatePortableBundle);
            if (stopping || disposed) return;
            portableHost = new WindowsPortableHost(root, QueueOutput,
                delegate(string text) { PostToUi(delegate {
                    if (!stopping && !ended) SetStatus(text, Color.FromArgb(37, 137, 99));
                }); },
                delegate(string error) { PostToUi(delegate {
                    if (stopping || ended) return;
                    ended = true;
                    StopServer();
                    ShowOutput();
                    SetStatus("访问入口已停止", Color.FromArgb(207, 79, 91));
                    QueueOutput(error);
                    FlushOutput();
                }); });
            ServerReady(portableHost.Start());
            SetStatus("休眠待命", Color.FromArgb(37, 137, 99));
            QueueOutput("本机访问入口已就绪；首次访问自动启动后端，空闲 60 秒后自动休眠。");
        } catch (Exception error) {
            if (stopping || disposed) return;
            ended = true;
            StopServer();
            ShowOutput();
            SetStatus("启动失败", Color.FromArgb(207, 79, 91));
            QueueOutput("便携版启动失败：" + error.Message);
            FlushOutput();
        }
    }

    private void ValidatePortableBundle()
    {
        if (!Environment.Is64BitOperatingSystem ||
                Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") == "ARM64" ||
                Environment.GetEnvironmentVariable("PROCESSOR_ARCHITEW6432") == "ARM64")
            throw new InvalidOperationException("便携版仅支持 Windows 10/11 x64");
        var manifest = new JavaScriptSerializer().Deserialize<PortableManifest>(
            File.ReadAllText(Path.Combine(root, "portable.json"), Encoding.UTF8));
        if (manifest == null || manifest.format != 1 || manifest.architecture != "windows_x64" || manifest.files == null)
            throw new InvalidDataException("便携包清单无效，请重新完整解压 ZIP");
        foreach (string required in new[] { "runtime/dartvm.exe", "server/server.dill", "native/dart_quickjs.dll", "dist/index.html" }) {
            PortableFile entry = manifest.files.Find(delegate(PortableFile value) { return value.path == required; });
            string path = Path.Combine(root, required.Replace('/', Path.DirectorySeparatorChar));
            if (entry == null || !File.Exists(path)) throw new FileNotFoundException("随包文件缺失：" + required);
            using (var input = File.OpenRead(path))
            using (var hash = SHA256.Create()) {
                string actual = BitConverter.ToString(hash.ComputeHash(input)).Replace("-", "");
                if (!String.Equals(actual, entry.sha256, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("随包文件校验失败：" + required);
            }
        }
    }

    public sealed class PortableManifest
    {
        public int format { get; set; }
        public string architecture { get; set; }
        public List<PortableFile> files { get; set; }
    }

    public sealed class PortableFile
    {
        public string path { get; set; }
        public string sha256 { get; set; }
    }

    private void FlushOutput()
    {
        if (!captureOutput || output == null) return;
        string raw;
        bool changed = false;
        int[] widths = logColumns.GetColumnWidths();
        if (widths.Length < 2 || widths[0] == 0 || widths[1] == 0) return;
        for (int i = 0; i < 300 && pending.TryDequeue(out raw); i++) {
            string line = terminalCodes.Value.Replace(raw, "").Replace("\r", "").Replace("\t", "    ");
            line = Regex.Replace(line, @"[\x00-\x08\x0B-\x1F\x7F]", "").TrimEnd();
            if (String.IsNullOrWhiteSpace(line)) continue;
            if (output.TextLength > 250000) {
                int cut = output.Text.IndexOf('\n', output.TextLength - 125000);
                output.Select(0, cut < 0 ? output.TextLength : cut + 1);
                output.SelectedText = "";
            }
            string kind = "信息";
            Color color = Color.FromArgb(100, 116, 139);
            if (line.IndexOf("error", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    line.Contains("失败") || line.Contains("异常")) {
                kind = "错误"; color = Color.FromArgb(195, 66, 83);
            } else if (line.IndexOf("warn", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    line.Contains("警告") || line.Contains("取消")) {
                kind = "提示"; color = Color.FromArgb(161, 110, 27);
            } else if (line.IndexOf("ready in", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    line.Contains("已就绪") || line.Contains("Simple Live Web:")) {
                kind = "就绪"; color = Color.FromArgb(37, 137, 99);
            } else if (line.Contains("正在") || line.Contains("启动")) {
                kind = "启动"; color = Color.FromArgb(50, 132, 217);
            }
            output.Select(output.TextLength, 0);
            output.SelectionIndent = 0;
            output.SelectionHangingIndent = widths[0] + widths[1];
            output.SelectionTabs = new[] { widths[0], widths[0] + widths[1] };
            output.SelectionFont = logTimeFont;
            output.SelectionColor = Color.FromArgb(148, 158, 173);
            output.AppendText(DateTime.Now.ToString("HH:mm:ss") + "\t");
            output.SelectionFont = logLevelFont;
            output.SelectionColor = color;
            output.AppendText(kind + "\t");
            output.SelectionFont = output.Font;
            output.SelectionColor = kind == "错误" ? color : output.ForeColor;
            output.AppendText(line + Environment.NewLine);
            logCount++;
            changed = true;
        }
        if (!changed) return;
        logSummary.Text = "累计 " + logCount + " 条 · 本机接收时间";
        copyButton.Enabled = true;
        output.SelectionStart = output.TextLength;
        output.ScrollToCaret();
    }

    private void ServerReady(string text)
    {
        Uri url;
        if (webUrl != null || !Uri.TryCreate(text.Trim(), UriKind.Absolute, out url) ||
                url.Scheme != "http" || url.Host != "127.0.0.1") return;
        webUrl = url.AbsoluteUri;
        UpdateConnection();
        SetStatus("运行中", Color.FromArgb(37, 137, 99));
        if (!noBrowser && preferences.OpenBrowser) OpenPage();
    }

    private void UpdateConnection()
    {
        openItem.Enabled = webUrl != null && !ended;
        if (openButton == null) return;
        openButton.Enabled = openItem.Enabled;
        address.Text = webUrl == null ? "等待服务就绪后显示访问地址" : "本机访问  ·  " + webUrl;
        address.ForeColor = webUrl == null ? Color.FromArgb(123, 132, 145) : ForeColor;
        string selected = lanAddresses.SelectedItem as string;
        var urls = new List<string>();
        string unavailable = ended ? "服务已停止" : "等待服务就绪后显示局域网地址";
        if (openItem.Enabled) {
            try {
                urls = FindLanUrls(new Uri(webUrl));
                unavailable = "未检测到局域网地址，请连接 Wi-Fi 或网线";
            } catch (NetworkInformationException) {
                unavailable = "无法读取局域网地址，请检查网络连接";
            }
        }
        lanAddresses.BeginUpdate();
        try {
            lanAddresses.Items.Clear();
            if (urls.Count == 0) {
                lanAddresses.Items.Add(unavailable);
                lanAddresses.SelectedIndex = 0;
            } else {
                foreach (string url in urls) lanAddresses.Items.Add(url);
                lanAddresses.SelectedIndex = Math.Max(0, urls.IndexOf(selected));
            }
        } finally { lanAddresses.EndUpdate(); }
        lanAddresses.Enabled = urls.Count > 0;
        copyLanButton.Enabled = lanAddresses.Enabled;
        openLanButton.Enabled = lanAddresses.Enabled;
        lanAddresses.AccessibleDescription = urls.Count == 0 ? unavailable :
            "同一局域网内的设备可使用此地址访问；多网卡时可切换地址";
    }

    private static List<string> FindLanUrls(Uri localUrl)
    {
        var candidates = new List<KeyValuePair<int, string>>();
        foreach (NetworkInterface adapter in NetworkInterface.GetAllNetworkInterfaces()) {
            if (adapter.OperationalStatus != OperationalStatus.Up) continue;
            NetworkInterfaceType type = adapter.NetworkInterfaceType;
            if (type != NetworkInterfaceType.Ethernet && type != NetworkInterfaceType.Wireless80211 &&
                    type != NetworkInterfaceType.GigabitEthernet && type != NetworkInterfaceType.FastEthernetFx &&
                    type != NetworkInterfaceType.FastEthernetT) continue;
            if (Regex.IsMatch(adapter.Name + " " + adapter.Description,
                    @"virtual|vmware|vbox|hyper-v|vethernet|wsl|docker|vpn|wireguard|tailscale|zerotier|loopback|pseudo|tunnel|tap-windows|tun[0-9 ]",
                    RegexOptions.IgnoreCase)) continue;
            try {
                IPInterfaceProperties properties = adapter.GetIPProperties();
                bool gateway = false;
                foreach (GatewayIPAddressInformation item in properties.GatewayAddresses) {
                    if (item.Address.AddressFamily == AddressFamily.InterNetwork &&
                            !item.Address.Equals(IPAddress.Any)) gateway = true;
                }
                foreach (UnicastIPAddressInformation item in properties.UnicastAddresses) {
                    if (item.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    byte[] bytes = item.Address.GetAddressBytes();
                    bool privateAddress = bytes[0] == 10 ||
                        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
                        (bytes[0] == 192 && bytes[1] == 168);
                    if (!privateAddress || item.DuplicateAddressDetectionState != DuplicateAddressDetectionState.Preferred)
                        continue;
                    var url = new UriBuilder(localUrl) { Host = item.Address.ToString() };
                    // Default-gateway interfaces take priority over disconnected local segments.
                    int priority = (gateway ? 0 : 10) + (bytes[0] == 192 ? 0 : 1);
                    candidates.Add(new KeyValuePair<int, string>(priority, url.Uri.AbsoluteUri));
                }
            } catch (NetworkInformationException) { }
        }
        candidates.Sort(delegate(KeyValuePair<int, string> left, KeyValuePair<int, string> right) {
            int priority = left.Key.CompareTo(right.Key);
            return priority != 0 ? priority : String.CompareOrdinal(left.Value, right.Value);
        });
        var result = new List<string>();
        foreach (var candidate in candidates)
            if (!result.Contains(candidate.Value)) result.Add(candidate.Value);
        return result;
    }

    private void OnNetworkAddressChanged(object sender, EventArgs e)
    {
        PostToUi(UpdateConnection);
    }

    private void CopyLanAddress()
    {
        if (lanAddresses == null || !lanAddresses.Enabled) return;
        string url = lanAddresses.SelectedItem as string;
        if (String.IsNullOrEmpty(url)) return;
        try { Clipboard.SetText(url); }
        catch (ExternalException) {
            MessageBox.Show(this, "剪贴板正被占用，请稍后重试。", "复制地址",
                MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    private void ServerExited()
    {
        if (ended || stopping || child == null) return;
        ended = true;
        int code = child.ExitCode;
        StopServer();
        bool wasBackground = !captureOutput;
        ShowOutput();
        QueueOutput(code == 0 ? "服务已结束，可以关闭窗口。" :
            "服务已退出（退出码 " + code + "），本次子进程已清理。" +
            (wasBackground ? "托盘期间未记录日志，可取消静默启动后重新启动查看。" : "请查看上方日志。"));
        FlushOutput();
        UpdateConnection();
        SetStatus(code == 0 ? "已停止" : "服务异常",
            code == 0 ? Color.FromArgb(123, 132, 145) : Color.FromArgb(207, 79, 91));
    }

    private void ConfirmSetup(string prompt)
    {
        confirmingSetup = true;
        try {
            string question = prompt.Replace("按 Enter 同意", "是否").Replace("，输入其他内容取消", "？");
            ShowOutput();
            SetStatus("等待确认", Color.FromArgb(164, 112, 30));
            QueueOutput(question);
            FlushOutput();
            var result = MessageBox.Show(this, question + "\r\n\r\n请先查看日志中的操作说明；选择“否”将取消。",
                "准备运行环境", MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                MessageBoxDefaultButton.Button2);
            if (ended || child == null || child.HasExited) return;
            File.WriteAllText(readyFile + ".answer", result == DialogResult.Yes ? "\n" : "取消\n",
                new UTF8Encoding(false));
            answerEvent.Set();
            SetStatus(result == DialogResult.Yes ? "正在准备" : "正在取消", Color.FromArgb(50, 132, 217));
        } catch (IOException error) {
            QueueOutput("无法提交环境确认，已停止本次服务：" + error.Message);
            ended = true;
            StopServer();
            SetStatus("确认失败", Color.FromArgb(207, 79, 91));
            FlushOutput();
        } finally { confirmingSetup = false; }
    }

    private void OpenPage()
    {
        if (webUrl == null) { ShowOutput(); return; }
        OpenPage(webUrl);
    }

    private void OpenPage(string url)
    {
        if (String.IsNullOrEmpty(url) || ended) return;
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch (Exception error) {
            ShowOutput();
            MessageBox.Show(this, "无法打开浏览器，请手动访问：" + url + "\r\n" + error.Message,
                "Simple Live Web", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    internal void ActivateExistingInstance()
    {
        PostToUi(ShowOutput);
    }

    internal void ReportActivationFailure(string message)
    {
        PostToUi(delegate {
            ShowOutput();
            QueueOutput("重复启动唤醒监听已停止，请退出应用后重新启动：" + message);
        });
    }

    private void ShowOutput()
    {
        if (stopping || disposed || IsDisposed || Disposing) return;
        bool wasBackground = !captureOutput;
        EnsurePanel();
        UpdateConnection();
        Show();
        WindowState = FormWindowState.Normal;
        Activate();
        if (wasBackground) QueueOutput("托盘期间未记录日志，现已恢复日志显示；仅记录恢复后的输出。");
    }

    private bool IsServerRunning
    {
        get { return portable ? portableHost != null && portableHost.IsListening : child != null && !child.HasExited; }
    }

    private void OnWindowClosing(object sender, FormClosingEventArgs e)
    {
        if (!stopping && e.CloseReason == CloseReason.UserClosing &&
                !ended && IsServerRunning)
        {
            e.Cancel = true;
            if (confirmingClose) return;
            DialogResult decision;
            confirmingClose = true;
            try {
                decision = preferences.SkipCloseConfirmation ?
                    (preferences.KeepInTrayOnClose ? DialogResult.Yes : DialogResult.No) :
                    AskToKeepRunning();
            } finally { confirmingClose = false; }
            if (stopping) { e.Cancel = false; return; }
            if (decision != DialogResult.Yes && decision != DialogResult.No) return;
            if (decision == DialogResult.Yes && !ended && IsServerRunning)
            {
                EnterTray();
                return;
            }
            e.Cancel = false;
        }
        stopping = true;
    }

    private DialogResult AskToKeepRunning()
    {
        using (var headingFont = new Font(Font.FontFamily, 12F, FontStyle.Bold))
        using (var dialog = new Form()) {
            dialog.SuspendLayout();
            dialog.Text = "关闭 Simple Live Web";
            dialog.AutoScaleDimensions = new SizeF(96F, 96F);
            dialog.AutoScaleMode = AutoScaleMode.Dpi;
            dialog.Font = Font;
            dialog.BackColor = BackColor;
            dialog.ForeColor = ForeColor;
            dialog.ClientSize = new Size(460, 226);
            dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
            dialog.ControlBox = true;
            dialog.MinimizeBox = false;
            dialog.MaximizeBox = false;
            dialog.ShowIcon = false;
            dialog.KeyPreview = true;
            dialog.ShowInTaskbar = false;
            dialog.StartPosition = FormStartPosition.CenterParent;
            var content = new TableLayoutPanel {
                Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 4,
                Padding = new Padding(24, 18, 24, 18)
            };
            content.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            content.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));
            content.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            content.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
            content.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
            content.Controls.Add(new Label {
                Text = "关闭窗口后继续在后台运行吗？", Dock = DockStyle.Fill,
                Margin = Padding.Empty, TextAlign = ContentAlignment.MiddleLeft,
                Font = headingFont
            }, 0, 0);
            content.Controls.Add(new Label {
                Text = "保留托盘：服务继续运行，可从右下角打开或退出。\r\n立即关闭：停止本次服务并退出。",
                Dock = DockStyle.Fill, Margin = new Padding(0, 6, 0, 0),
                ForeColor = Color.FromArgb(100, 116, 139)
            }, 0, 1);
            var skipReminder = new CheckBox {
                Text = "不再提醒", AutoSize = true,
                Checked = preferences.SkipCloseConfirmation,
                Margin = new Padding(0, 2, 0, 0)
            };
            content.Controls.Add(skipReminder, 0, 2);
            var buttons = new FlowLayoutPanel {
                Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft,
                WrapContents = false, Margin = Padding.Empty
            };
            var closeButton = new Button { Size = new Size(116, 36), Margin = Padding.Empty,
                DialogResult = DialogResult.No };
            var keepButton = new Button { Size = new Size(116, 36), Margin = new Padding(0, 0, 10, 0),
                DialogResult = DialogResult.Yes };
            StyleButton(closeButton, "立即关闭", false);
            StyleButton(keepButton, "保留托盘", true);
            buttons.Controls.Add(closeButton);
            buttons.Controls.Add(keepButton);
            content.Controls.Add(buttons, 0, 3);
            dialog.Controls.Add(content);
            dialog.AcceptButton = keepButton;
            // Closing the dialog or pressing Escape cancels; only the two buttons choose an action.
            dialog.FormClosing += delegate {
                if (dialog.DialogResult != DialogResult.Yes && dialog.DialogResult != DialogResult.No)
                    dialog.DialogResult = DialogResult.Cancel;
            };
            dialog.KeyDown += delegate(object sender, KeyEventArgs e) {
                if (e.KeyCode != Keys.Escape) return;
                e.Handled = true;
                e.SuppressKeyPress = true;
                dialog.DialogResult = DialogResult.Cancel;
            };
            dialog.ActiveControl = keepButton;
            dialog.Shown += delegate {
                keepButton.Focus();
                Cursor.Position = keepButton.PointToScreen(new Point(keepButton.Width / 2, keepButton.Height / 2));
            };
            dialog.ResumeLayout(true);
            DialogResult result = dialog.ShowDialog(this);
            if (result == DialogResult.Yes || result == DialogResult.No) {
                preferences.SkipCloseConfirmation = skipReminder.Checked;
                preferences.KeepInTrayOnClose = result == DialogResult.Yes;
                if (skipCloseConfirmationOption != null)
                    skipCloseConfirmationOption.Checked = preferences.SkipCloseConfirmation;
                SavePreferences();
            }
            return result;
        }
    }

    private void StopAndClose()
    {
        stopping = true;
        Close();
    }

    private void StopServer()
    {
        tray.Visible = false;
        if (portableHost != null) { portableHost.Dispose(); portableHost = null; }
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
            NetworkChange.NetworkAddressChanged -= OnNetworkAddressChanged;
            captureOutput = false;
            StopServer();
            tray.Dispose();
            menu.Dispose();
            ReleasePanel();
            if (child != null) child.Dispose();
            if (gate != null) gate.Dispose();
            if (answerEvent != null) answerEvent.Dispose();
            if (readyFile != null) {
                foreach (string path in new[] { readyFile, readyFile + ".prompt", readyFile + ".answer" }) {
                    try { File.Delete(path); } catch (IOException) { }
                }
            }
        }
        base.Dispose(disposing);
    }
}

internal sealed class LauncherPreferences
{
    internal bool SilentStart;
    internal bool OpenBrowser = true;
    internal bool SkipCloseConfirmation;
    internal bool KeepInTrayOnClose = true;
    internal string LoadError;
    private string path;

    internal static LauncherPreferences Load(bool portable)
    {
        var settings = new LauncherPreferences();
        string data = Environment.GetEnvironmentVariable("SIMPLE_LIVE_DATA_DIR");
        if (String.IsNullOrEmpty(data)) data = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "simple-live-web");
        settings.path = Path.Combine(data, portable ? "launcher-portable.ini" : "launcher-development.ini");
        try {
            if (File.Exists(settings.path)) {
                foreach (string line in File.ReadAllLines(settings.path, Encoding.UTF8)) {
                    string[] pair = line.Split(new[] { '=' }, 2);
                    bool value;
                    if (pair.Length != 2 || !Boolean.TryParse(pair[1].Trim(), out value)) continue;
                    if (pair[0].Trim() == "silentStart") settings.SilentStart = value;
                    else if (pair[0].Trim() == "openBrowser") settings.OpenBrowser = value;
                    else if (pair[0].Trim() == "skipCloseConfirmation") settings.SkipCloseConfirmation = value;
                    else if (pair[0].Trim() == "keepInTrayOnClose") settings.KeepInTrayOnClose = value;
                }
            }
        } catch (Exception error) {
            if (!(error is IOException) && !(error is UnauthorizedAccessException)) throw;
            settings.SilentStart = false;
            settings.OpenBrowser = true;
            settings.SkipCloseConfirmation = false;
            settings.KeepInTrayOnClose = true;
            settings.LoadError = error.Message;
        }
        return settings;
    }

    internal void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path));
        string temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try {
            File.WriteAllText(temporary, "silentStart=" + SilentStart + "\nopenBrowser=" + OpenBrowser +
                "\nskipCloseConfirmation=" + SkipCloseConfirmation +
                "\nkeepInTrayOnClose=" + KeepInTrayOnClose + "\n",
                new UTF8Encoding(false));
            if (File.Exists(path)) File.Replace(temporary, path, null);
            else File.Move(temporary, path);
        } finally {
            try { File.Delete(temporary); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}

internal sealed class LauncherCard : Panel
{
    internal LauncherCard()
    {
        DoubleBuffered = true;
        BackColor = Color.White;
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        e.Graphics.Clear(Parent == null ? SystemColors.Control : Parent.BackColor);
        if (Width < 2 || Height < 2) return;
        float diameter = Math.Min(24F * e.Graphics.DpiX / 96F, Math.Min(Width - 1, Height - 1));
        var bounds = new RectangleF(0.5F, 0.5F, Width - 1F, Height - 1F);
        using (var shape = new GraphicsPath()) {
            shape.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
            shape.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
            shape.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
            shape.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
            shape.CloseFigure();
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (var fill = new SolidBrush(BackColor)) e.Graphics.FillPath(fill, shape);
            using (var border = new Pen(Color.FromArgb(230, 235, 242))) e.Graphics.DrawPath(border, shape);
        }
    }
}
