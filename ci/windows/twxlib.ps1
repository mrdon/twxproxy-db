# Helpers for driving the ORIGINAL TWX Proxy GUI on a hosted Windows runner.
# Windows PowerShell 5.1 (C# 5 only in Add-Type).
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Threading;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.IO;
using System.IO.MemoryMappedFiles;

public class WinInfo {
  public long H; public string Cls; public string Text; public bool Vis; public bool En;
  public int L, T, R, B; public long Parent; public uint Pid; public int Id;
  public override string ToString() {
    return string.Format("0x{0:X} cls={1} text='{2}' vis={3} en={4} rect=({5},{6},{7},{8}) parent=0x{9:X} id={10} pid={11}",
      H, Cls, Text, Vis, En, L, T, R, B, Parent, Id, Pid);
  }
}

public static class Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr h);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr h);
  [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr h);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool PostThreadMessage(uint tid, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)]
  static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, string l, uint flags, uint to, out IntPtr res);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)]
  static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, StringBuilder l, uint flags, uint to, out IntPtr res);

  static string GetText(IntPtr h) {
    StringBuilder sb = new StringBuilder(512); IntPtr r;
    SendMessageTimeout(h, 0x000D, (IntPtr)512, sb, 2, 1500, out r); // WM_GETTEXT
    return sb.ToString();
  }
  static WinInfo Info(IntPtr h) {
    WinInfo w = new WinInfo(); w.H = h.ToInt64();
    StringBuilder c = new StringBuilder(256); GetClassName(h, c, 256); w.Cls = c.ToString();
    w.Text = GetText(h);
    w.Vis = IsWindowVisible(h); w.En = IsWindowEnabled(h);
    RECT r; GetWindowRect(h, out r); w.L = r.L; w.T = r.T; w.R = r.R; w.B = r.B;
    w.Parent = GetParent(h).ToInt64(); w.Id = GetDlgCtrlID(h);
    uint pid; GetWindowThreadProcessId(h, out pid); w.Pid = pid;
    return w;
  }
  public static List<WinInfo> Top() {
    List<WinInfo> l = new List<WinInfo>();
    EnumWindows(delegate(IntPtr h, IntPtr x) { l.Add(Info(h)); return true; }, IntPtr.Zero);
    return l;
  }
  public static List<WinInfo> Children(long h) {
    List<WinInfo> l = new List<WinInfo>();
    EnumChildWindows((IntPtr)h, delegate(IntPtr c, IntPtr x) { l.Add(Info(c)); return true; }, IntPtr.Zero);
    return l;
  }
  public static void SetText(long h, string s) {
    IntPtr r; SendMessageTimeout((IntPtr)h, 0x000C, IntPtr.Zero, s, 2, 3000, out r); // WM_SETTEXT
  }
  public static void BtnClick(long h) { PostMessage((IntPtr)h, 0x00F5, IntPtr.Zero, IntPtr.Zero); }  // BM_CLICK
  public static void Close(long h) { PostMessage((IntPtr)h, 0x0010, IntPtr.Zero, IntPtr.Zero); }     // WM_CLOSE
  public static void Click(int x, int y) {
    SetCursorPos(x, y); Thread.Sleep(100);
    mouse_event(2, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(60); mouse_event(4, 0, 0, 0, UIntPtr.Zero);
  }
}

// OutputDebugString capture (DBWIN protocol): TWX's persistence code calls OutputDebugString
// ("Saving Module #n", "Module size:n"), which shows how far a save gets.
public class DbgCapture {
  Thread t; volatile bool stop; string path; EventWaitHandle ready, data; MemoryMappedFile mm;
  public DbgCapture(string p) { path = p; }
  public void Start() {
    bool c1, c2;
    ready = new EventWaitHandle(false, EventResetMode.AutoReset, "DBWIN_BUFFER_READY", out c1);
    data  = new EventWaitHandle(false, EventResetMode.AutoReset, "DBWIN_DATA_READY", out c2);
    mm = MemoryMappedFile.CreateOrOpen("DBWIN_BUFFER", 4096);
    t = new Thread(Run); t.IsBackground = true; t.Start();
  }
  void Run() {
    using (StreamWriter w = new StreamWriter(path, true)) {
      w.WriteLine("dbgcapture started");
      w.Flush();
      using (MemoryMappedViewAccessor v = mm.CreateViewAccessor()) {
        while (!stop) {
          ready.Set();
          if (!data.WaitOne(500)) continue;
          int pid = v.ReadInt32(0);
          byte[] b = new byte[4092]; v.ReadArray(4, b, 0, 4092);
          int n = Array.IndexOf(b, (byte)0); if (n < 0) n = b.Length;
          w.WriteLine(string.Format("{0:HH:mm:ss.fff} pid={1} {2}", DateTime.Now, pid, Encoding.Default.GetString(b, 0, n).TrimEnd()));
          w.Flush();
        }
      }
    }
  }
  public void Stop() { stop = true; if (t != null) t.Join(2000); }
}

public class FsWatch {
  FileSystemWatcher f; StreamWriter w; object lk = new object();
  public FsWatch(string dir, string log) {
    w = new StreamWriter(log, true); w.AutoFlush = true;
    f = new FileSystemWatcher(dir); f.IncludeSubdirectories = true; f.NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size;
    f.Created += delegate(object s, FileSystemEventArgs e) { L("created", e.FullPath); };
    f.Changed += delegate(object s, FileSystemEventArgs e) { L("changed", e.FullPath); };
    f.Deleted += delegate(object s, FileSystemEventArgs e) { L("deleted", e.FullPath); };
    f.Renamed += delegate(object s, RenamedEventArgs e) { L("renamed", e.OldFullPath + " -> " + e.FullPath); };
    f.EnableRaisingEvents = true;
  }
  void L(string k, string p) { lock (lk) { w.WriteLine(string.Format("{0:HH:mm:ss.fff} {1} {2}", DateTime.Now, k, p)); } }
}
"@

$script:OutDir = $null
function Log([string]$m) {
  $line = ('{0:HH:mm:ss.fff} {1}' -f (Get-Date), $m)
  Write-Host $line
  if ($script:OutDir) { Add-Content -Path (Join-Path $script:OutDir 'log.txt') -Value $line }
}

$script:ShotN = 0
function Shot([string]$name) {
  try {
    $script:ShotN++
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $f = Join-Path $script:OutDir ('shot-{0:D2}-{1}.png' -f $script:ShotN, $name)
    $bmp.Save($f, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Log "screenshot $f ($($b.Width)x$($b.Height))"
  } catch { Log "screenshot failed: $_" }
}

function Get-TwxTop([int]$procId) {
  [Win]::Top() | Where-Object { $_.Pid -eq $procId }
}

function Dump-Windows([string]$label, [int]$procId) {
  $f = Join-Path $script:OutDir "windows-$label.txt"
  $lines = @()
  foreach ($w in (Get-TwxTop $procId)) {
    $lines += "TOP  $w"
    foreach ($c in [Win]::Children($w.H)) { $lines += "  CHILD $c" }
  }
  $lines | Set-Content $f
  Log "window dump ($label): $((Get-TwxTop $procId).Count) top-level windows -> $f"
  foreach ($w in (Get-TwxTop $procId)) { if ($w.Vis) { Log "  visible: $($w.Cls) '$($w.Text)'" } }
}

function Dump-Uia([string]$label, [long]$h) {
  try {
    $root = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$h)
    $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    $lines = @("ROOT name='$($root.Current.Name)' class='$($root.Current.ClassName)'")
    foreach ($e in $all) {
      $lines += ("  {0} name='{1}' class='{2}' autoid='{3}'" -f $e.Current.ControlType.ProgrammaticName, $e.Current.Name, $e.Current.ClassName, $e.Current.AutomationId)
    }
    $lines | Set-Content (Join-Path $script:OutDir "uia-$label.txt")
    Log "uia dump ($label): $($all.Count) elements"
  } catch { Log "uia dump failed ($label): $_" }
}

# Dismiss unexpected modal dialogs (Delphi MessageDlg = TMessageForm, Win32 = #32770); record each one.
$script:DlgN = 0
function Dismiss-Dialogs([int]$procId, [string]$why) {
  $n = 0
  foreach ($w in (Get-TwxTop $procId)) {
    if ($w.Vis -and ($w.Cls -eq 'TMessageForm' -or $w.Cls -eq '#32770')) {
      $script:DlgN++; $n++
      Log "DIALOG ($why): cls=$($w.Cls) title='$($w.Text)'"
      Shot "dialog$($script:DlgN)"
      Dump-Uia "dialog$($script:DlgN)" $w.H
      $kids = [Win]::Children($w.H)
      foreach ($k in $kids) { Log "    child: $k" }
      $btn = $kids | Where-Object { $_.Cls -match 'Button' } | Select-Object -First 1
      if ($btn) { [Win]::BtnClick($btn.H); Log "    clicked '$($btn.Text)'" } else { [Win]::Close($w.H) }
      Start-Sleep -Milliseconds 600
    }
  }
  return $n
}

function Wait-Until([scriptblock]$cond, [int]$seconds, [int]$procId = 0, [string]$why = '') {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $seconds) {
    if (& $cond) { return $true }
    if ($procId) { [void](Dismiss-Dialogs $procId $why) }
    Start-Sleep -Milliseconds 300
  }
  return $false
}

function Test-Listening([int]$port) {
  [bool](Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
}

function Find-Win([int]$procId, [string]$cls) {
  Get-TwxTop $procId | Where-Object { $_.Vis -and $_.Cls -eq $cls } | Select-Object -First 1
}

function Hex([byte[]]$b) { ($b | ForEach-Object { $_.ToString('x2') }) -join ' ' }

# Plain TCP session to the proxy's listener. $send = list of strings to send, each followed by a quiet read.
function Invoke-Telnet([int]$port, [string[]]$send, [string]$name, [int]$quietMs = 1200) {
  $report = Join-Path $script:OutDir "telnet-$name.txt"
  $o = New-Object System.Text.StringBuilder
  try {
    $c = New-Object Net.Sockets.TcpClient
    $c.Connect('127.0.0.1', $port)
    $s = $c.GetStream()
    $read = {
      $buf = New-Object byte[] 8192
      $ms = New-Object IO.MemoryStream
      $sw = [Diagnostics.Stopwatch]::StartNew(); $last = 0
      while ($sw.ElapsedMilliseconds -lt 8000) {
        if ($s.DataAvailable) { $n = $s.Read($buf, 0, 8192); $ms.Write($buf, 0, $n); $last = $sw.ElapsedMilliseconds }
        else { Start-Sleep -Milliseconds 50; if ($sw.ElapsedMilliseconds - $last -gt $quietMs -and ($ms.Length -gt 0 -or $sw.ElapsedMilliseconds -gt $quietMs)) { break } }
      }
      ,$ms.ToArray()
    }
    $b = & $read
    [void]$o.AppendLine("== banner ($($b.Length) bytes) ==")
    [void]$o.AppendLine((Hex $b)); [void]$o.AppendLine(([Text.Encoding]::GetEncoding(28591).GetString($b)))
    foreach ($m in $send) {
      $bytes = [Text.Encoding]::ASCII.GetBytes($m)
      $s.Write($bytes, 0, $bytes.Length); $s.Flush()
      [void]$o.AppendLine("== sent '$m' ==")
      try { $b = & $read } catch { $b = @(); [void]$o.AppendLine("read failed: $_") }
      [void]$o.AppendLine("== reply ($($b.Length) bytes) ==")
      [void]$o.AppendLine((Hex $b)); [void]$o.AppendLine(([Text.Encoding]::GetEncoding(28591).GetString($b)))
    }
    $c.Close()
  } catch { [void]$o.AppendLine("telnet error: $_") }
  $o.ToString() | Set-Content $report
  Log "telnet session '$name' -> $report"
  return $o.ToString()
}

function List-Files([string]$dir, [string]$label) {
  $f = Join-Path $script:OutDir "listing-$label.txt"
  Get-ChildItem -Path $dir -Recurse -Force -ErrorAction SilentlyContinue |
    Select-Object @{n='Path';e={$_.FullName.Substring($dir.Length)}}, Length, LastWriteTimeUtc, PSIsContainer |
    Format-Table -AutoSize | Out-String -Width 300 | Set-Content $f
  Log "listing ($label): top-level of $dir"
  Get-ChildItem -Path $dir -Force | ForEach-Object { Log ("   {0,10} {1:HH:mm:ss} {2}" -f $_.Length, $_.LastWriteTime, $_.Name) }
}

function Save-EventLog([string]$label, [datetime]$since) {
  try {
    $ev = Get-WinEvent -FilterHashtable @{LogName='Application'; StartTime=$since} -ErrorAction SilentlyContinue |
      Where-Object { $_.Message -match 'twxp|TWX' }
    $txt = if ($ev) { $ev | Format-List TimeCreated, ProviderName, Id, Message | Out-String } else { '(no Application event log entries mentioning twxp)' }
    $txt | Set-Content (Join-Path $script:OutDir "eventlog-$label.txt")
    Log "event log ($label): $(@($ev).Count) entries"
  } catch { Log "event log failed: $_" }
}
