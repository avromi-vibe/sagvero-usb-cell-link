using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
namespace UsbCellLink {
 // SOCKS5 is exposed only on loopback. The phone remains the network egress.
 public sealed class SocksGateway : IDisposable {
  readonly int relayPort,clientLimit,admissionWaitMs,halfCloseIdleMs,udpIdleMs;readonly TcpListener listener;readonly SemaphoreSlim clients,associations=new SemaphoreSlim(32);
  int activeClients,queuedClients,activeUdp;long rejectedClients,halfClosedReaped,udpRejected,udpIdleReaped,udpPacketsSent,udpPacketsReceived;
  public string GetDiagnosticSummary(){return "GatewayActive="+Volatile.Read(ref activeClients)+";GatewayLimit="+clientLimit+";UDPActive="+Volatile.Read(ref activeUdp)+";Queued="+Volatile.Read(ref queuedClients)+";GatewayRejected="+Interlocked.Read(ref rejectedClients)+";HalfClosedReaped="+Interlocked.Read(ref halfClosedReaped)+";UDPRejected="+Interlocked.Read(ref udpRejected)+";UDPIdleReaped="+Interlocked.Read(ref udpIdleReaped)+";UDPPacketsSent="+Interlocked.Read(ref udpPacketsSent)+";UDPPacketsReceived="+Interlocked.Read(ref udpPacketsReceived);}
  readonly ConcurrentDictionary<IDisposable,byte> resources=new ConcurrentDictionary<IDisposable,byte>();
  int stopped;public int Port{get;private set;} public bool IsConnected{get{return stopped==0;}}
  public SocksGateway(int relayPort):this(relayPort,224,10000,30000){}
  // Bounded lower limits permit focused local overload tests without hundreds of sockets.
  public SocksGateway(int relayPort,int clientLimit,int admissionWaitMs,int halfCloseIdleMs):this(relayPort,clientLimit,admissionWaitMs,halfCloseIdleMs,60000){}
  public SocksGateway(int relayPort,int clientLimit,int admissionWaitMs,int halfCloseIdleMs,int udpIdleMs){
   if(relayPort<1||relayPort>65535)throw new ArgumentOutOfRangeException("relayPort");
   if(clientLimit<1||clientLimit>224||admissionWaitMs<1||admissionWaitMs>10000||halfCloseIdleMs<1||halfCloseIdleMs>30000)throw new ArgumentOutOfRangeException("clientLimit");
   if(udpIdleMs<50||udpIdleMs>60000)throw new ArgumentOutOfRangeException("udpIdleMs");
   this.relayPort=relayPort;this.clientLimit=clientLimit;this.admissionWaitMs=admissionWaitMs;this.halfCloseIdleMs=halfCloseIdleMs;this.udpIdleMs=udpIdleMs;clients=new SemaphoreSlim(clientLimit);
   listener=new TcpListener(IPAddress.Loopback,0);listener.Start(128);Port=((IPEndPoint)listener.LocalEndpoint).Port;new Thread(Accept){IsBackground=true,Name="Sagvero SOCKS gateway"}.Start();
  }
  T Track<T>(T item) where T:IDisposable{resources.TryAdd(item,0);if(stopped!=0){item.Dispose();throw new ObjectDisposedException("SocksGateway");}return item;}
  void Release(IDisposable item){if(item==null)return;byte ignored;resources.TryRemove(item,out ignored);try{item.Dispose();}catch{}}
  void Accept(){while(stopped==0){TcpClient c=null;bool admitted=false;try{
   c=Track(listener.AcceptTcpClient());Interlocked.Increment(ref queuedClients);
   try{admitted=clients.Wait(admissionWaitMs);}finally{Interlocked.Decrement(ref queuedClients);}
   if(!admitted||stopped!=0){if(!admitted)Interlocked.Increment(ref rejectedClients);Release(c);if(admitted)clients.Release();continue;}
   Interlocked.Increment(ref activeClients);TcpClient accepted=c;
   try{new Thread(()=>{try{Handle(accepted);}catch{}finally{Release(accepted);Interlocked.Decrement(ref activeClients);clients.Release();}}){IsBackground=true}.Start();}
   catch{Interlocked.Decrement(ref activeClients);clients.Release();throw;}
   c=null;
  }catch{Release(c);if(stopped==0)Thread.Sleep(50);}}}
  static byte[] Exact(Stream s,int length){byte[] b=new byte[length];int p=0;while(p<length){int n=s.Read(b,p,length-p);if(n<=0)throw new EndOfStreamException();p+=n;}return b;}
  static void Reply(Stream s,byte result,int port){byte[] b={5,result,0,1,127,0,0,1,(byte)(port>>8),(byte)port};s.Write(b,0,b.Length);s.Flush();}
  static string Address(Stream s,int type){if(type==1)return new IPAddress(Exact(s,4)).ToString();if(type==4)return "["+new IPAddress(Exact(s,16)).ToString()+"]";if(type==3){int n=s.ReadByte();if(n<=0||n>253)throw new IOException("Invalid domain");byte[] bytes=Exact(s,n);foreach(byte c in bytes)if(!((c>=48&&c<=57)||(c>=65&&c<=90)||(c>=97&&c<=122)||c==45||c==46||c==95))throw new IOException("Invalid domain");return Encoding.ASCII.GetString(bytes);}throw new IOException("Unsupported address");}
  TcpClient Tunnel(string host,int port){
   TcpClient remote=Track(new TcpClient());try{
    if(!remote.ConnectAsync(IPAddress.Loopback,relayPort).Wait(10000))throw new IOException("Phone relay timeout");remote.NoDelay=true;remote.ReceiveTimeout=10000;remote.SendTimeout=10000;
    NetworkStream s=remote.GetStream();byte[] request=Encoding.ASCII.GetBytes("CONNECT "+host+":"+port+" HTTP/1.1\r\nHost: "+host+":"+port+"\r\n\r\n");s.Write(request,0,request.Length);
    MemoryStream header=new MemoryStream();int matched=0;byte[] end={13,10,13,10};while(header.Length<16384){int b=s.ReadByte();if(b<0)throw new IOException("Phone relay closed the tunnel");header.WriteByte((byte)b);matched=b==end[matched]?matched+1:(b==13?1:0);if(matched==4)break;}
    string first=Encoding.ASCII.GetString(header.ToArray()).Split('\r')[0];if(matched!=4||!(first.StartsWith("HTTP/1.1 200 ")||first=="HTTP/1.1 200"||first.StartsWith("HTTP/1.0 200 ")))throw new IOException("Phone app does not support this connection. Update both Sagvero apps.");
    remote.ReceiveTimeout=0;remote.SendTimeout=15000;return remote;
   }catch{Release(remote);throw;}
  }
  public void VerifyUdp(){TcpClient test=Tunnel("udp-relay.usbcelllink.invalid",1);Release(test);}
  void Handle(TcpClient client){
   if(!IPAddress.IsLoopback(((IPEndPoint)client.Client.RemoteEndPoint).Address))return;
   client.NoDelay=true;client.ReceiveTimeout=10000;client.SendTimeout=15000;NetworkStream s=client.GetStream();byte[] hello=Exact(s,2);if(hello[0]!=5||hello[1]==0)return;byte[] methods=Exact(s,hello[1]);bool anonymous=Array.IndexOf(methods,(byte)0)>=0;s.Write(new byte[]{5,anonymous?(byte)0:(byte)255},0,2);if(!anonymous)return;
   byte[] head=Exact(s,4);if(head[0]!=5||head[2]!=0)return;string host;try{host=Address(s,head[3]);}catch{Reply(s,8,0);return;}byte[] pb=Exact(s,2);int port=pb[0]*256+pb[1];
   if(head[1]==1){if(port==0){Reply(s,1,0);return;}TcpClient remote=null;try{remote=Tunnel(host,port);}catch{Reply(s,5,0);return;}try{Reply(s,0,0);client.ReceiveTimeout=0;Duplex(client,remote);}finally{Release(remote);}return;}
   if(head[1]!=3){Reply(s,7,0);return;}
   // A UDP association's source is a local endpoint, never a destination hostname.
   IPAddress requested;if(!IPAddress.TryParse(host.Trim('[',']'),out requested)||(!IPAddress.IsLoopback(requested)&&!requested.Equals(IPAddress.Any)&&!requested.Equals(IPAddress.IPv6Any))){Reply(s,2,0);return;}
   if(!associations.Wait(0)){Interlocked.Increment(ref udpRejected);Reply(s,1,0);return;}Interlocked.Increment(ref activeUdp);try{UdpAssociation(client,s,port);}finally{Interlocked.Decrement(ref activeUdp);associations.Release();}
  }
  void Duplex(TcpClient local,TcpClient remote){
   NetworkStream localStream=local.GetStream(),remoteStream=remote.GetStream();Exception failed=null;long lastUpload=Stopwatch.GetTimestamp();
   Thread upload=new Thread(()=>{try{CopyUpload(localStream,remoteStream,()=>Interlocked.Exchange(ref lastUpload,Stopwatch.GetTimestamp()));remote.Client.Shutdown(SocketShutdown.Send);}catch(Exception e){failed=e;try{remote.Close();}catch{}}}){IsBackground=true};upload.Start();
   try{
    Copy(remoteStream,localStream);local.Client.Shutdown(SocketShutdown.Send);Interlocked.Exchange(ref lastUpload,Stopwatch.GetTimestamp());
    // Remote EOF still permits uploads. Release this slot only after upload finishes
    // or remains idle; payload activity extends the drain window.
    if(!WaitForUploadDrain(upload,()=>Interlocked.Read(ref lastUpload),halfCloseIdleMs)){
     Interlocked.Increment(ref halfClosedReaped);local.Close();remote.Close();upload.Join(1000);
    }
    if(failed!=null)throw failed;
   }catch{local.Close();remote.Close();upload.Join(1000);throw;}
  }
  static bool WaitForUploadDrain(Thread upload,Func<long> lastProgress,int idleMs){
   while(!upload.Join(Math.Min(1000,idleMs))){
    if((Stopwatch.GetTimestamp()-lastProgress())*1000/Stopwatch.Frequency>=idleMs)return false;
   }
   return true;
  }
  static void CopyUpload(Stream input,Stream output,Action progress){byte[] b=new byte[32768];int n;while((n=input.Read(b,0,b.Length))>0){output.Write(b,0,n);progress();}}
  static void Copy(Stream input,Stream output){byte[] b=new byte[32768];int n;while((n=input.Read(b,0,b.Length))>0)output.Write(b,0,n);}
  internal static bool ValidPacket(byte[] b){
   if(b==null||b.Length<4||b[0]!=0||b[1]!=0||b[2]!=0)return false;int h;
   if(b[3]==1)h=10;else if(b[3]==4)h=22;else if(b[3]==3){if(b.Length<5||b[4]==0||b[4]>253)return false;h=7+b[4];if(b.Length<h)return false;for(int i=5;i<5+b[4];i++){byte c=b[i];if(!((c>=48&&c<=57)||(c>=65&&c<=90)||(c>=97&&c<=122)||c==45||c==46||c==95))return false;}}else return false;
   return b.Length>=h&&b.Length-h<=65507&&b.Length<=65535&&(b[h-2]!=0||b[h-1]!=0);
  }
  void UdpAssociation(TcpClient control,NetworkStream command,int requestedPort){
   TcpClient remote=null;UdpClient udp=null;Thread sender=null,receiver=null;Timer idle=null;int ended=0;object pinGate=new object(),activityGate=new object();long lastActivity=Stopwatch.GetTimestamp();IPEndPoint pinned=requestedPort==0?null:new IPEndPoint(IPAddress.Loopback,requestedPort);
   try{
    try{remote=Tunnel("udp-relay.usbcelllink.invalid",1);udp=Track(new UdpClient(new IPEndPoint(IPAddress.Loopback,0)));}catch{Reply(command,1,0);return;}
    NetworkStream stream=remote.GetStream();UdpClient socket=udp;TcpClient tunnel=remote;
    Action close=()=>{if(Interlocked.Exchange(ref ended,1)!=0)return;try{socket.Close();}catch{}try{tunnel.Close();}catch{}try{control.Close();}catch{}};
    Action progress=()=>{lock(activityGate){if(ended==0)lastActivity=Stopwatch.GetTimestamp();}};
    idle=new Timer(ignored=>{try{lock(activityGate){if(ended==0&&(Stopwatch.GetTimestamp()-lastActivity)*1000/Stopwatch.Frequency>=udpIdleMs){Interlocked.Increment(ref udpIdleReaped);close();}}}catch{}},null,udpIdleMs,Math.Min(1000,udpIdleMs));
    sender=new Thread(()=>{try{while(ended==0){IPEndPoint source=new IPEndPoint(IPAddress.Any,0);byte[] packet=socket.Receive(ref source);if(!IPAddress.IsLoopback(source.Address)||!ValidPacket(packet))continue;lock(pinGate){if(pinned==null)pinned=source;if(!pinned.Equals(source))continue;}byte[] length={(byte)(packet.Length>>8),(byte)packet.Length};stream.Write(length,0,2);stream.Write(packet,0,packet.Length);progress();Interlocked.Increment(ref udpPacketsSent);}}catch{}finally{close();}}){IsBackground=true};
    receiver=new Thread(()=>{try{while(ended==0){byte[] length=Exact(stream,2);int n=length[0]*256+length[1];if(n==0)throw new IOException("Invalid UDP frame");byte[] packet=Exact(stream,n);if(!ValidPacket(packet))continue;IPEndPoint destination;lock(pinGate){destination=pinned;}if(destination!=null){socket.Send(packet,packet.Length,destination);progress();Interlocked.Increment(ref udpPacketsReceived);}}}catch{}finally{close();}}){IsBackground=true};
    Reply(command,0,((IPEndPoint)udp.Client.LocalEndPoint).Port);control.ReceiveTimeout=0;sender.Start();receiver.Start();while(command.ReadByte()>=0){}close();
   }finally{Interlocked.Exchange(ref ended,1);if(idle!=null)idle.Dispose();Release(udp);Release(remote);if(sender!=null&&sender.IsAlive)sender.Join(1000);if(receiver!=null&&receiver.IsAlive)receiver.Join(1000);}
  }
  public void Dispose(){if(Interlocked.Exchange(ref stopped,1)!=0)return;listener.Stop();foreach(IDisposable item in resources.Keys)Release(item);}
 }
}
