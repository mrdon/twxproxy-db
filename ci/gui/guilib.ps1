# GUI screenshot helpers on top of twxlib.ps1 (window enumeration, dialogs, logging).
# Windows PowerShell 5.1 (C# 5 only in Add-Type).
. (Join-Path $PSScriptRoot 'twxlib.ps1')
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System;
using System.Text;
using System.Drawing;
using System.Drawing.Imaging;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class MenuItemInfo2 {
  public int Index; public string Text; public bool Sep; public bool Sub; public bool OwnerDraw;
  public int L, T, R, B;
  public override string ToString() {
    return string.Format("#{0} '{1}' sep={2} sub={3} od={4} rect=({5},{6},{7},{8})", Index, Text, Sep, Sub, OwnerDraw, L, T, R, B);
  }
}

public static class G {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct NII { public int cbSize; public IntPtr hWnd; public uint uID; public Guid guidItem; }
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int n);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint to, out IntPtr r);
  [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr m);
  [DllImport("user32.dll")] static extern bool GetMenuItemRect(IntPtr w, IntPtr m, uint i, out RECT r);
  [DllImport("user32.dll")] static extern uint GetMenuState(IntPtr m, uint i, uint f);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetMenuString(IntPtr m, uint i, StringBuilder s, int n, uint f);
  [DllImport("user32.dll")] static extern IntPtr GetSubMenu(IntPtr m, int i);
  [DllImport("user32.dll")] static extern IntPtr GetMenu(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("shell32.dll")] static extern int Shell_NotifyIconGetRect(ref NII id, out RECT r);
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint a, bool i, uint pid);
  [DllImport("kernel32.dll")] static extern IntPtr VirtualAllocEx(IntPtr p, IntPtr a, UIntPtr n, uint t, uint pr);
  [DllImport("kernel32.dll")] static extern bool VirtualFreeEx(IntPtr p, IntPtr a, UIntPtr n, uint t);
  [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr p, IntPtr a, byte[] b, UIntPtr n, out UIntPtr r);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);

  static int[] R(RECT r) { return new int[] { r.L, r.T, r.R, r.B }; }

  // visible frame (no invisible resize borders), falls back to GetWindowRect
  public static int[] Frame(long h) {
    RECT r;
    if (DwmGetWindowAttribute((IntPtr)h, 9, out r, 16) == 0 && r.R > r.L) return R(r);
    GetWindowRect((IntPtr)h, out r); return R(r);
  }
  public static int[] WinRect(long h) { RECT r; GetWindowRect((IntPtr)h, out r); return R(r); }

  public static void Click(int x, int y, bool right) {
    SetCursorPos(x, y); System.Threading.Thread.Sleep(120);
    mouse_event(right ? 8u : 2u, 0, 0, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(60);
    mouse_event(right ? 16u : 4u, 0, 0, 0, UIntPtr.Zero);
  }

  public static long MenuOf(long menuWnd) { // MN_GETHMENU
    IntPtr r; SendMessageTimeout((IntPtr)menuWnd, 0x01E1, IntPtr.Zero, IntPtr.Zero, 2, 2000, out r); return r.ToInt64();
  }
  public static long BarMenu(long h) { return GetMenu((IntPtr)h).ToInt64(); }
  public static List<MenuItemInfo2> Items(long hmenu, long wnd) {
    List<MenuItemInfo2> l = new List<MenuItemInfo2>();
    IntPtr m = (IntPtr)hmenu; int n = GetMenuItemCount(m);
    for (int i = 0; i < n; i++) {
      MenuItemInfo2 it = new MenuItemInfo2(); it.Index = i;
      uint st = GetMenuState(m, (uint)i, 0x400);
      it.Sub = GetSubMenu(m, i) != IntPtr.Zero;
      // for a submenu the high byte of the state is its item count, so MF_SEPARATOR is only valid without one
      it.Sep = !it.Sub && (st & 0x800) != 0; it.OwnerDraw = (st & 0x100) != 0;
      StringBuilder sb = new StringBuilder(256); GetMenuString(m, (uint)i, sb, 256, 0x400); it.Text = sb.ToString();
      RECT r; if (GetMenuItemRect((IntPtr)wnd, m, (uint)i, out r)) { it.L = r.L; it.T = r.T; it.R = r.R; it.B = r.B; }
      l.Add(it);
    }
    return l;
  }

  // tray icon: which (hwnd, uID) of this process owns a notification icon, and where it is
  public static string TrayFind(List<long> hwnds) {
    foreach (long h in hwnds) {
      List<uint> ids = new List<uint>(); ids.Add((uint)h); for (uint i = 0; i <= 40; i++) ids.Add(i);
      foreach (uint id in ids) {
        NII n = new NII(); n.cbSize = Marshal.SizeOf(typeof(NII)); n.hWnd = (IntPtr)h; n.uID = id; n.guidItem = Guid.Empty;
        RECT r;
        if (Shell_NotifyIconGetRect(ref n, out r) == 0) return string.Format("{0} {1} {2} {3} {4} {5}", h, id, r.L, r.T, r.R, r.B);
      }
    }
    return "";
  }

  // TCM_GETITEMRECT through the target's memory, returned in screen coordinates
  public static int[] TabRect(long tab, int i) {
    uint pid; GetWindowThreadProcessId((IntPtr)tab, out pid);
    IntPtr p = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, pid);
    if (p == IntPtr.Zero) return null;
    IntPtr mem = VirtualAllocEx(p, IntPtr.Zero, (UIntPtr)64, 0x3000, 4);
    IntPtr res; SendMessageTimeout((IntPtr)tab, 0x130A, (IntPtr)i, mem, 2, 2000, out res);
    byte[] b = new byte[16]; UIntPtr got; ReadProcessMemory(p, mem, b, (UIntPtr)16, out got);
    VirtualFreeEx(p, mem, UIntPtr.Zero, 0x8000); CloseHandle(p);
    if (res == IntPtr.Zero) return null;
    POINT a; a.X = BitConverter.ToInt32(b, 0); a.Y = BitConverter.ToInt32(b, 4);
    POINT z; z.X = BitConverter.ToInt32(b, 8); z.Y = BitConverter.ToInt32(b, 12);
    ClientToScreen((IntPtr)tab, ref a); ClientToScreen((IntPtr)tab, ref z);
    return new int[] { a.X, a.Y, z.X, z.Y };
  }
  public static int TabCount(long tab) { IntPtr r; SendMessageTimeout((IntPtr)tab, 0x1304, IntPtr.Zero, IntPtr.Zero, 2, 2000, out r); return r.ToInt32(); }

  public static int[] TaskbarRect() {
    IntPtr h = FindWindow("Shell_TrayWnd", null); if (h == IntPtr.Zero) return null;
    RECT r; GetWindowRect(h, out r); return R(r);
  }

  [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);

  public static void Capture(string path, int x, int y, int w, int h) {
    using (Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
      using (Graphics g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, h));
      bmp.Save(path, ImageFormat.Png);
    }
  }
  public static void Crop(string full, string outp, int x, int y, int w, int h) {
    using (Bitmap s = new Bitmap(full)) {
      Rectangle r = Rectangle.Intersect(new Rectangle(x, y, w, h), new Rectangle(0, 0, s.Width, s.Height));
      if (r.Width <= 0 || r.Height <= 0) return;
      using (Bitmap c = s.Clone(r, s.PixelFormat)) c.Save(outp, ImageFormat.Png);
    }
  }
  // bounding box (x y w h) of the pixels that differ between two screenshots, inside the rectangle `limit` (l t r b)
  public static int[] DiffBox(string a, string b, int[] limit) {
    using (Bitmap x = new Bitmap(a)) using (Bitmap y = new Bitmap(b)) {
      int w = Math.Min(x.Width, y.Width), h = Math.Min(x.Height, y.Height);
      BitmapData dx = x.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
      BitmapData dy = y.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
      int[] px = new int[dx.Stride / 4 * h], py = new int[dy.Stride / 4 * h];
      Marshal.Copy(dx.Scan0, px, 0, px.Length); Marshal.Copy(dy.Scan0, py, 0, py.Length);
      x.UnlockBits(dx); y.UnlockBits(dy);
      int sx = dx.Stride / 4, sy = dy.Stride / 4;
      int x0 = w, y0 = h, x1 = -1, y1 = -1;
      for (int j = 0; j < h; j++) for (int i = 0; i < w; i++) {
        if (limit != null && (i < limit[0] || i >= limit[2] || j < limit[1] || j >= limit[3])) continue;
        if (px[j * sx + i] != py[j * sy + i]) { if (i < x0) x0 = i; if (j < y0) y0 = j; if (i > x1) x1 = i; if (j > y1) y1 = j; }
      }
      if (x1 < 0) return null;
      return new int[] { x0, y0, x1 - x0 + 1, y1 - y0 + 1 };
    }
  }
}
"@ -IgnoreWarnings

# ---------------------------------------------------------------- windows of the program
function Find-Title([int]$procId, [string]$title) {
  Get-TwxTop $procId | Where-Object { $_.Vis -and $_.Text -eq $title } | Select-Object -Last 1
}
function Wait-Title([int]$procId, [string]$title, [int]$seconds = 10) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $seconds) {
    $w = Find-Title $procId $title
    if ($w) { return $w }
    Start-Sleep -Milliseconds 200
  }
  return $null
}
function Child-Button([long]$h, [string]$text, [long]$parent = 0) {
  [Win]::Children($h) | Where-Object { $_.Vis -and ($_.Text -replace '&', '') -eq ($text -replace '&', '') -and
    (($parent -eq 0) -or ($_.Parent -eq $parent)) } | Select-Object -First 1
}
function Click-Button([long]$h, [string]$text, [string]$why) {
  $b = Child-Button $h $text
  if ($b) { [Win]::BtnClick($b.H); Log "clicked '$text' ($why)"; Start-Sleep -Milliseconds 600; return $true }
  Fail "$why : no button '$text'"; return $false
}
function Menu-Windows([int]$procId) {
  # popup menus are top-level windows of class #32768 owned by the thread that tracks the menu
  @([Win]::Top() | Where-Object { $_.Vis -and $_.Cls -eq '#32768' -and $_.Pid -eq $procId })
}
