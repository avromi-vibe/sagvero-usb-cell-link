using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace Sagvero.UsbCellLink {
 public sealed class Broker : ServiceBase {
  public const string ServiceId="SagveroUSBCellLink";
  readonly object gate=new object();
  Thread worker; volatile bool stopping; NamedPipeServerStream listening;
  Process supervisor; string ownerSid,recordPath,logPath; int ownerPid,ownerRelayPort,ownerSocksPort; long ownerTicks;
  readonly string root=Path.GetFullPath(AppDomain.CurrentDomain.BaseDirectory).TrimEnd(Path.DirectorySeparatorChar);
  readonly string state=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"Sagvero","USBCellLink");
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe,out uint pid);
  [DllImport("iphlpapi.dll",SetLastError=true)] static extern uint GetExtendedTcpTable(IntPtr table,ref int size,bool order,int family,int tableClass,uint reserved);
  [StructLayout(LayoutKind.Sequential)] struct TcpRow {public uint state,address,port,remoteAddress,remotePort,pid;}
  public Broker(){ServiceName=ServiceId;CanStop=true;AutoLog=true;}
  public static void Main(){ServiceBase.Run(new Broker());}
  protected override void OnStart(string[] args){
   string expected=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Sagvero","USB Cell Link");
   if(!String.Equals(root,expected,StringComparison.OrdinalIgnoreCase))throw new InvalidOperationException("The broker must run from its protected installation directory.");
   AssertRuntime();AssertProtected(state);
   string sessions=Path.Combine(state,"sessions");
   if(Directory.Exists(sessions)){
    AssertProtected(sessions);
    // Invalidate only our protected relay records after a service restart.
    // Any surviving supervisor notices removal and performs its own cleanup.
    foreach(string file in Directory.GetFiles(sessions,"*.json",SearchOption.TopDirectoryOnly))File.Delete(file);
   }
   stopping=false;worker=new Thread(Serve){IsBackground=true,Name="Sagvero connection broker"};worker.Start();
  }
  static void AssertProtected(string directory){
   if(!Directory.Exists(directory)&&!File.Exists(directory))throw new IOException("Protected installation is incomplete.");
   for(string cursor=Path.GetFullPath(directory);cursor!=null;cursor=Path.GetDirectoryName(cursor)){
    if((File.GetAttributes(cursor)&FileAttributes.ReparsePoint)!=0)throw new IOException("Protected directories must not use links.");
   }
   // Installer applies an explicit protected ACL. Fail closed if ordinary users can write.
   FileSystemSecurity security=Directory.Exists(directory)?(FileSystemSecurity)Directory.GetAccessControl(directory):File.GetAccessControl(directory);
   AuthorizationRuleCollection rules=security.GetAccessRules(true,true,typeof(SecurityIdentifier));
   foreach(FileSystemAccessRule rule in rules){
    string sid=((SecurityIdentifier)rule.IdentityReference).Value;
    if(rule.AccessControlType==AccessControlType.Allow&&sid!="S-1-5-18"&&sid!="S-1-5-32-544"&&sid!="S-1-3-0"){
     FileSystemRights write=FileSystemRights.Write|FileSystemRights.Delete|FileSystemRights.ChangePermissions|FileSystemRights.TakeOwnership|FileSystemRights.DeleteSubdirectoriesAndFiles;
     if((rule.FileSystemRights&write)!=0)throw new IOException("Installation permissions are not protected.");
    }
   }
  }
  void AssertRuntime(){
   AssertProtected(root);
   foreach(string relative in new[]{"adapter","adapter\\bin","adapter\\Start-Adapter.ps1","adapter\\DnsRelay.cs","adapter\\JobGuard.cs","adapter\\bin\\tun2socks.exe","adapter\\bin\\wintun.dll","adapter\\bin\\verified-assets.json"})AssertProtected(Path.Combine(root,relative));
   AssertProtected(typeof(Broker).Assembly.Location);
  }
  static PipeSecurity PipeAcl(){
   PipeSecurity acl=new PipeSecurity();acl.SetAccessRuleProtection(true,false);
   acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid,null),PipeAccessRights.FullControl,AccessControlType.Deny));
   acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid,null),PipeAccessRights.FullControl,AccessControlType.Allow));
   acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid,null),PipeAccessRights.FullControl,AccessControlType.Allow));
   acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.AuthenticatedUserSid,null),PipeAccessRights.ReadWrite,AccessControlType.Allow));
   return acl;
  }
  void Serve(){
   while(!stopping){
    try{
     using(NamedPipeServerStream pipe=new NamedPipeServerStream(ServiceId,PipeDirection.InOut,1,PipeTransmissionMode.Byte,PipeOptions.Asynchronous,1024,1024,PipeAcl())){
      listening=pipe;pipe.WaitForConnection();if(stopping)return;
      string response;
      try{
       uint caller; if(!GetNamedPipeClientProcessId(pipe.SafePipeHandle,out caller)||caller==0||caller>Int32.MaxValue)throw new IOException();
       string sid=null;pipe.RunAsClient(()=>{using(WindowsIdentity id=WindowsIdentity.GetCurrent()){sid=id.User.Value;}});
       using(Process process=Process.GetProcessById((int)caller)){
        if(process.SessionId==0)throw new IOException();
        response=Command(ReadLine(pipe),sid,process);
       }
      }catch{response="ERROR|The connection request was not valid.";}
      byte[] reply=Encoding.UTF8.GetBytes(response+"\n");
      IAsyncResult pending=pipe.BeginWrite(reply,0,reply.Length,null,null);
      if(pending.AsyncWaitHandle.WaitOne(3000))pipe.EndWrite(pending);
     }
    }catch{if(!stopping)Thread.Sleep(250);}finally{listening=null;}
   }
  }
  static string ReadLine(Stream stream){
   StringBuilder line=new StringBuilder();byte[] next=new byte[1];
   DateTime deadline=DateTime.UtcNow.AddSeconds(5);
   while(line.Length<256){
    IAsyncResult pending=stream.BeginRead(next,0,1,null,null);
    int left=(int)Math.Max(0,(deadline-DateTime.UtcNow).TotalMilliseconds);
    if(!pending.AsyncWaitHandle.WaitOne(left))throw new IOException("Request timeout");
    if(stream.EndRead(pending)!=1)throw new EndOfStreamException();
    if(next[0]==10)return line.ToString();
    if(next[0]<32||next[0]>126)throw new IOException("Invalid request encoding");
    line.Append((char)next[0]);
   }throw new IOException("Request too long");
  }
  string Command(string request,string sid,Process caller){
   lock(gate){
    long ticks=caller.StartTime.ToUniversalTime().Ticks;
    if(supervisor!=null&&supervisor.HasExited){supervisor.Dispose();supervisor=null;}
    if(request=="STATUS"||request=="STOP"){
     if(supervisor==null)return "STOPPED";
     if(sid!=ownerSid||caller.Id!=ownerPid||ticks!=ownerTicks)return "BUSY";
     if(request=="STOP"){StopSession(false);return supervisor==null?"STOPPED":"STOPPING";}
     return SessionStatus();
    }
    string[] fields=request.Split('|');int port,socksPort,pid;long suppliedTicks;
    if(fields.Length!=5||fields[0]!="START"||!Int32.TryParse(fields[1],NumberStyles.None,CultureInfo.InvariantCulture,out port)||port<1||port>65535||
       !Int32.TryParse(fields[2],NumberStyles.None,CultureInfo.InvariantCulture,out socksPort)||socksPort<1||socksPort>65535||socksPort==port||
       !Int32.TryParse(fields[3],NumberStyles.None,CultureInfo.InvariantCulture,out pid)||pid!=caller.Id||
       !Int64.TryParse(fields[4],NumberStyles.None,CultureInfo.InvariantCulture,out suppliedTicks)||suppliedTicks!=ticks)return "ERROR|Invalid connection parameters.";
    if(supervisor!=null){
     if(sid!=ownerSid||pid!=ownerPid||ticks!=ownerTicks)return "BUSY";
     if(port!=ownerRelayPort||socksPort!=ownerSocksPort){StopSession(false);return "STOPPING";}
     return SessionStatus();
    }
    if(!OwnsListener(port,pid)||!OwnsListener(socksPort,pid))return "ERROR|The phone relay is not listening in this app.";
    AssertRuntime();AssertProtected(state);
    string sessions=Path.Combine(state,"sessions");Directory.CreateDirectory(sessions);AssertProtected(sessions);
    string id=Guid.NewGuid().ToString("N");
    recordPath=Path.Combine(sessions,id+".json");logPath=Path.Combine(sessions,id+".log");
    string record="{\"Version\":1,\"RelayPort\":"+port+",\"SocksPort\":"+socksPort+",\"OwnerPid\":"+pid+",\"OwnerStartUtc\":\""+new DateTime(ticks,DateTimeKind.Utc).ToString("o",CultureInfo.InvariantCulture)+"\"}";
    File.WriteAllText(recordPath,record,new UTF8Encoding(false));
    string executable=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),"System32","WindowsPowerShell","v1.0","powershell.exe");
    string script=Path.Combine(root,"adapter","Start-Adapter.ps1");
    string arguments="-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \""+script+"\" -RelayPort "+port+" -SocksPort "+socksPort+" -RelayRecord \""+recordPath+"\" -StartupLogPath \""+logPath+"\" -StateDirectory \""+Path.Combine(state,"adapter")+"\"";
    ownerSid=sid;ownerPid=pid;ownerTicks=ticks;ownerRelayPort=port;ownerSocksPort=socksPort;
    try{supervisor=Process.Start(new ProcessStartInfo(executable,arguments){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=root});}
    catch{File.Delete(recordPath);return "ERROR|The network adapter could not start.";}
    return "STARTING";
   }
  }
  static bool OwnsListener(int port,int pid){
   int size=0;GetExtendedTcpTable(IntPtr.Zero,ref size,false,2,3,0);
   IntPtr buffer=Marshal.AllocHGlobal(size);
   try{
    if(GetExtendedTcpTable(buffer,ref size,false,2,3,0)!=0)return false;
    int count=Marshal.ReadInt32(buffer);int rowSize=Marshal.SizeOf(typeof(TcpRow));
    for(int i=0;i<count;i++){
     TcpRow row=(TcpRow)Marshal.PtrToStructure(IntPtr.Add(buffer,4+i*rowSize),typeof(TcpRow));
     int localPort=(int)(((row.port&255)<<8)|((row.port>>8)&255));
     if(row.pid==pid&&localPort==port&&row.state==2&&row.address==0x0100007f)return true;
    }return false;
   }finally{Marshal.FreeHGlobal(buffer);}
  }
  string SessionStatus(){
   if(supervisor==null||supervisor.HasExited)return "ERROR|The Windows adapter stopped. Reconnect to retry.";
   if(recordPath==null||!File.Exists(recordPath))return "STOPPING";
   try{
    string log=File.Exists(logPath)?File.ReadAllText(logPath):"";
    if(log.Contains("[SUPERVISOR_ERROR]"))return "ERROR|The Windows adapter could not stay active. Disconnect and retry.";
    if(log.Contains("[ADAPTER_ACTIVE]"))return "ACTIVE";
   }catch(IOException){}
   return "STARTING";
  }
  void StopSession(bool wait){
   if(recordPath!=null&&File.Exists(recordPath))File.Delete(recordPath);
   if(supervisor!=null){
    if(wait&&!supervisor.WaitForExit(25000))throw new IOException("The adapter is still cleaning up. Retry stopping the service before updating or removing its files.");
    if(supervisor.HasExited){supervisor.Dispose();supervisor=null;}
   }
  }
  protected override void OnStop(){
   stopping=true;try{if(listening!=null)listening.Dispose();}catch{}
   if(worker!=null)worker.Join(1000);
   RequestAdditionalTime(30000);
   try{lock(gate){StopSession(true);}}
   catch{
    // Do not report STOPPED while an elevated child still uses the installation.
    // Keep IPC usable so the user can retry cleanup without unsafe file updates.
    stopping=false;worker=new Thread(Serve){IsBackground=true,Name="Sagvero connection broker"};worker.Start();throw;
   }
  }
 }
}
