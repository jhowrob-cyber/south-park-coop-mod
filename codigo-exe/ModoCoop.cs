using System; using System.Diagnostics; using System.IO; using System.Windows.Forms;
[assembly: System.Reflection.AssemblyTitle("South Park - Modo COOP")]
static class ModoCoop { [STAThread] static void Main() {
  string d = AppDomain.CurrentDomain.BaseDirectory, s = Path.Combine(d, "Launcher.ps1");
  if (!File.Exists(s)) { MessageBox.Show("Copie a pasta inteira: falta o arquivo Launcher.ps1.", "Modo COOP"); return; }
  ProcessStartInfo p = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"), "-NoProfile -STA -ExecutionPolicy Bypass -File \"" + s + "\"");
  p.UseShellExecute = false; p.CreateNoWindow = true; p.WorkingDirectory = d;
  try { Process.Start(p); } catch (Exception e) { MessageBox.Show("Nao consegui abrir: " + e.Message, "Modo COOP"); }
} }