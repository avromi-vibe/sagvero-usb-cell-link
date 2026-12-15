using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;
class Launcher {
 [STAThread] static void Main() {
  try {
   string root=AppDomain.CurrentDomain.BaseDirectory;
   Process.Start(new ProcessStartInfo("powershell.exe","-NoProfile -ExecutionPolicy Bypass -STA -File \""+Path.Combine(root,"windows","USB Cell Link Installed.ps1")+"\"") {UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=root});
  }catch(Exception e){MessageBox.Show(e.Message,"USB Cell Link");}
 }
}
