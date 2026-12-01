using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public sealed class SimpleLiveProcessGroup : IDisposable {
    [StructLayout(LayoutKind.Sequential)]
    struct BasicLimits {
        public long PerProcessTime, PerJobTime;
        public uint Flags;
        public UIntPtr MinWorkingSet, MaxWorkingSet;
        public uint ActiveProcesses;
        public UIntPtr Affinity;
        public uint Priority, Scheduling;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct IoCounters {
        public ulong ReadOperations, WriteOperations, OtherOperations;
        public ulong ReadBytes, WriteBytes, OtherBytes;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct ExtendedLimits {
        public BasicLimits Basic;
        public IoCounters Io;
        public UIntPtr ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct StartupInfo {
        public int Size;
        public string Reserved, Desktop, Title;
        public uint X, Y, Width, Height, XChars, YChars, Fill, Flags;
        public ushort ShowWindow, ReservedBytes;
        public IntPtr ReservedPointer, Input, Output, Error;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct ProcessInfo {
        public IntPtr Process, Thread;
        public uint ProcessId, ThreadId;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateJobObject(IntPtr attributes, string name);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetInformationJobObject(IntPtr job, int infoClass,
        ref ExtendedLimits info, uint size);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcess(string application, StringBuilder command,
        IntPtr processAttributes, IntPtr threadAttributes, bool inheritHandles,
        uint flags, IntPtr environment, string directory,
        ref StartupInfo startup, out ProcessInfo process);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll")]
    static extern bool TerminateProcess(IntPtr process, uint code);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);
    IntPtr job;

    public SimpleLiveProcessGroup() {
        job = CreateJobObject(IntPtr.Zero, null);
        if (job == IntPtr.Zero) throw new Win32Exception();
        var limits = new ExtendedLimits();
        limits.Basic.Flags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if (!SetInformationJobObject(job, 9, ref limits,
                (uint)Marshal.SizeOf(typeof(ExtendedLimits)))) {
            int error = Marshal.GetLastWin32Error();
            Dispose();
            throw new Win32Exception(error);
        }
    }
    public void Attach(Process process) {
        if (!AssignProcessToJobObject(job, process.Handle))
            throw new Win32Exception();
    }
    [DllImport("kernel32.dll")]
    static extern IntPtr GetStdHandle(int kind);
    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DuplicateHandle(IntPtr sourceProcess, IntPtr source,
        IntPtr targetProcess, out IntPtr target, uint access, bool inherit, uint options);
    static IntPtr CopyStandardHandle(int kind) {
        IntPtr handle;
        if (!DuplicateHandle(GetCurrentProcess(), GetStdHandle(kind),
                GetCurrentProcess(), out handle, 0, true, 2))
            throw new Win32Exception();
        return handle;
    }
    public Process Start(string executable, string arguments, string directory) {
        var startup = new StartupInfo();
        startup.Size = Marshal.SizeOf(typeof(StartupInfo));
        ProcessInfo info;
        var command = new StringBuilder("\"" + executable + "\" " + arguments);
        bool redirected = !String.IsNullOrEmpty(
            Environment.GetEnvironmentVariable("SIMPLE_LIVE_LAUNCHER_READY_FILE"));
        try {
            if (redirected) {
                startup.Flags = 0x100; // STARTF_USESTDHANDLES
                startup.Input = CopyStandardHandle(-10);
                startup.Output = CopyStandardHandle(-11);
                startup.Error = CopyStandardHandle(-12);
            }
            if (!CreateProcess(executable, command, IntPtr.Zero, IntPtr.Zero, redirected,
                    4u | (redirected ? 0x08000000u : 0u), // suspended; no console for GUI-owned services
                    IntPtr.Zero, directory, ref startup, out info))
                throw new Win32Exception();
        } finally {
            if (redirected) {
                if (startup.Input != IntPtr.Zero) CloseHandle(startup.Input);
                if (startup.Output != IntPtr.Zero) CloseHandle(startup.Output);
                if (startup.Error != IntPtr.Zero) CloseHandle(startup.Error);
            }
        }
        try {
            if (!AssignProcessToJobObject(job, info.Process))
                throw new Win32Exception();
            var process = Process.GetProcessById((int)info.ProcessId);
            var processHandle = process.Handle;
            if (ResumeThread(info.Thread) == uint.MaxValue)
                throw new Win32Exception();
            return process;
        } catch {
            TerminateProcess(info.Process, 1);
            throw;
        } finally {
            CloseHandle(info.Thread);
            CloseHandle(info.Process);
        }
    }
    // Create redirected portable workers suspended, attach the owning job, then resume.
    // This avoids a resident PowerShell and prevents children escaping during startup.
    public Process StartRedirected(ProcessStartInfo settings,
            out StreamReader output, out StreamReader error) {
        output = error = null;
        AnonymousPipeServerStream stdout = null, stderr = null, stdin = null;
        IntPtr environment = IntPtr.Zero;
        var info = new ProcessInfo();
        Process process = null;
        bool started = false;
        try {
            stdout = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
            stderr = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
            stdin = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
            var keys = new List<string>();
            foreach (DictionaryEntry entry in settings.EnvironmentVariables) keys.Add((string)entry.Key);
            keys.Sort(StringComparer.OrdinalIgnoreCase);
            var block = new StringBuilder();
            foreach (string key in keys)
                block.Append(key).Append('=').Append(settings.EnvironmentVariables[key]).Append('\0');
            block.Append('\0');
            environment = Marshal.StringToHGlobalUni(block.ToString());
            var startup = new StartupInfo {
                Size = Marshal.SizeOf(typeof(StartupInfo)), Flags = 0x100,
                Input = stdin.ClientSafePipeHandle.DangerousGetHandle(),
                Output = stdout.ClientSafePipeHandle.DangerousGetHandle(),
                Error = stderr.ClientSafePipeHandle.DangerousGetHandle()
            };
            var command = new StringBuilder("\"" + settings.FileName + "\" " + settings.Arguments);
            if (!CreateProcess(settings.FileName, command, IntPtr.Zero, IntPtr.Zero, true,
                    0x08000404u, // CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | CREATE_SUSPENDED
                    environment, settings.WorkingDirectory, ref startup, out info))
                throw new Win32Exception();
            started = true;
            if (!AssignProcessToJobObject(job, info.Process)) throw new Win32Exception();
            process = Process.GetProcessById((int)info.ProcessId);
            var processHandle = process.Handle;
            stdout.DisposeLocalCopyOfClientHandle();
            stderr.DisposeLocalCopyOfClientHandle();
            stdin.DisposeLocalCopyOfClientHandle();
            output = new StreamReader(stdout, new UTF8Encoding(false), false, 4096);
            error = new StreamReader(stderr, new UTF8Encoding(false), false, 4096);
            if (ResumeThread(info.Thread) == uint.MaxValue) throw new Win32Exception();
            return process;
        } catch {
            if (started) TerminateProcess(info.Process, 1);
            if (process != null) process.Dispose();
            if (stdout != null) stdout.Dispose();
            if (stderr != null) stderr.Dispose();
            throw;
        } finally {
            if (stdin != null) stdin.Dispose();
            if (environment != IntPtr.Zero) Marshal.FreeHGlobal(environment);
            if (started) { CloseHandle(info.Thread); CloseHandle(info.Process); }
        }
    }
    sealed class ProcessExitWaitHandle : WaitHandle {
        public ProcessExitWaitHandle(Process process) {
            // The Process owns this handle; disposing the wait wrapper must not close it.
            SafeWaitHandle = new Microsoft.Win32.SafeHandles.SafeWaitHandle(process.Handle, false);
        }
    }
    public static int WaitForAnyExit(Process[] processes) {
        if (processes == null || processes.Length == 0 || processes.Length > 64)
            throw new ArgumentException("需要等待 1 到 64 个服务进程", "processes");
        var handles = new WaitHandle[processes.Length];
        try {
            for (int i = 0; i < processes.Length; i++)
                handles[i] = new ProcessExitWaitHandle(processes[i]);
            return WaitHandle.WaitAny(handles);
        } finally {
            foreach (var handle in handles) if (handle != null) handle.Dispose();
        }
    }
    public void Dispose() {
        if (job != IntPtr.Zero) {
            CloseHandle(job);
            job = IntPtr.Zero;
        }
    }
}
