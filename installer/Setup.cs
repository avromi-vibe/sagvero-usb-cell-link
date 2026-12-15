using System;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Diagnostics;
using System.Windows.Forms;
using Microsoft.Win32;
class Setup {
 const string ServiceId="SagveroUSBCellLink";
 static void NoLinks(string path){for(string p=Path.GetFullPath(path);p!=null;p=Path.GetDirectoryName(p))if((File.Exists(p)||Directory.Exists(p))&&(File.GetAttributes(p)&FileAttributes.ReparsePoint)!=0)throw new IOException("Installation folders cannot contain links.");}
 static void Protect(string path){
  NoLinks(path);Directory.CreateDirectory(path);
  DirectorySecurity acl=new DirectorySecurity();acl.SetAccessRuleProtection(true,false);
  acl.SetOwner(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid,null));
  foreach(WellKnownSidType id in new[]{WellKnownSidType.LocalSystemSid,WellKnownSidType.BuiltinAdministratorsSid,WellKnownSidType.BuiltinUsersSid})
   acl.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(id,null),id==WellKnownSidType.BuiltinUsersSid?FileSystemRights.ReadAndExecute:FileSystemRights.FullControl,InheritanceFlags.ContainerInherit|InheritanceFlags.ObjectInherit,PropagationFlags.None,AccessControlType.Allow));
  Directory.SetAccessControl(path,acl);
 }
 static void Sc(string args){using(Process p=Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory,"sc.exe"),args){UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true})){string output=p.StandardOutput.ReadToEnd()+p.StandardError.ReadToEnd();p.WaitForExit();if(p.ExitCode!=0)throw new IOException("Windows service setup failed: "+output);}}
 static ServiceController Existing(){foreach(ServiceController s in ServiceController.GetServices()){if(s.ServiceName==ServiceId)return s;s.Dispose();}return null;}
 [STAThread] static void Main(){
  Application.EnableVisualStyles();
  string parent=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Sagvero"),target=Path.Combine(parent,"USB Cell Link");
  if(MessageBox.Show("Install Sagvero USB Cell Link and its background connection service?\n\nAdministrator approval is needed for installation and updates. Connecting afterward does not ask again.\n\nClose USB Cell Link before continuing.","Sagvero USB Cell Link setup",MessageBoxButtons.OKCancel)!=DialogResult.OK)return;
  try{
   using(ServiceController existing=Existing()){if(existing!=null&&existing.Status!=ServiceControllerStatus.Stopped){existing.Stop();existing.WaitForStatus(ServiceControllerStatus.Stopped,TimeSpan.FromSeconds(40));}}
   Protect(parent);Protect(target);
   foreach(string item in Directory.GetFileSystemEntries(target,"*",SearchOption.AllDirectories))NoLinks(item);
   string dataParent=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"Sagvero"),data=Path.Combine(dataParent,"USBCellLink");
   Protect(dataParent);Protect(data);Protect(Path.Combine(data,"sessions"));Protect(Path.Combine(data,"adapter"));
   using(Stream source=Assembly.GetExecutingAssembly().GetManifestResourceStream("payload.zip"))using(ZipArchive zip=new ZipArchive(source,ZipArchiveMode.Read)){
    string prefix=Path.GetFullPath(target)+Path.DirectorySeparatorChar;
    foreach(ZipArchiveEntry entry in zip.Entries){
     string destination=Path.GetFullPath(Path.Combine(target,entry.FullName));if(!destination.StartsWith(prefix,StringComparison.OrdinalIgnoreCase))throw new IOException("Invalid installer path.");
     NoLinks(destination);
     if(entry.FullName.EndsWith("/")){Protect(destination);continue;}
     Protect(Path.GetDirectoryName(destination));
     if(File.Exists(destination))File.Delete(destination);
     using(Stream input=entry.Open())using(FileStream output=new FileStream(destination,FileMode.CreateNew,FileAccess.Write,FileShare.None))input.CopyTo(output);
    }
   }
   string serviceExe=Path.Combine(target,"SagveroUSBCellLinkService.exe");
   using(ServiceController existing=Existing()){
    if(existing==null)Sc("create "+ServiceId+" binPath= \"\\\""+serviceExe+"\\\"\" start= auto obj= LocalSystem DisplayName= \"Sagvero USB Cell Link\"");
    else Sc("config "+ServiceId+" binPath= \"\\\""+serviceExe+"\\\"\" start= auto obj= LocalSystem");
   }
   using(ServiceController service=new ServiceController(ServiceId)){service.Start();service.WaitForStatus(ServiceControllerStatus.Running,TimeSpan.FromSeconds(30));}
   string shortcut=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms),"Sagvero USB Cell Link.lnk");
   dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));dynamic link=shell.CreateShortcut(shortcut);link.TargetPath=Path.Combine(target,"USBCellLink.exe");link.WorkingDirectory=target;link.IconLocation=link.TargetPath+",0";link.Description="USB Cell Link - Created by Sagvero";link.Save();
   UsbCellLink.TaskbarIdentity.SetShortcutIdentity(shortcut);
   using(RegistryKey key=Registry.LocalMachine.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Uninstall\SagveroUSBCellLink")){
    key.SetValue("DisplayName","Sagvero USB Cell Link");key.SetValue("DisplayVersion","0.6.7");key.SetValue("InstallLocation",target);key.SetValue("Publisher","Sagvero");key.SetValue("DisplayIcon",Path.Combine(target,"USBCellLink.exe"));
    key.SetValue("UninstallString","\""+Path.Combine(target,"SagveroUSBCellLinkUninstall.exe")+"\"");
   }
   MessageBox.Show("Installed. Open Sagvero USB Cell Link from the Start menu.\n\nThe background service starts with Windows; Connect no longer needs an administrator prompt. Update the Android app too.","Sagvero USB Cell Link");
  }catch(Exception e){MessageBox.Show("Installation could not finish: "+e.Message,"Sagvero USB Cell Link setup");}
 }
}
