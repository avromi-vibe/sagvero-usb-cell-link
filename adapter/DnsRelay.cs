using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Threading;

namespace UsbCellLink {
    // Only DNS uses this listener. General UDP transport is not implemented.
    public sealed class DnsRelay : IDisposable {
        readonly UdpClient udp;
        readonly TcpListener tcp;
        readonly int proxyPort;
        readonly SemaphoreSlim budget=new SemaphoreSlim(32);
        volatile bool stopped;
        public int Port {get;private set;}
        public DnsRelay(string address,int proxyPort):this(address,proxyPort,53) {}
        public DnsRelay(string address,int proxyPort,int listenPort) {
            this.proxyPort=proxyPort;
            IPAddress ip=IPAddress.Parse(address);
            udp=new UdpClient(new IPEndPoint(ip,listenPort));
            Port=((IPEndPoint)udp.Client.LocalEndPoint).Port;
            try {tcp=new TcpListener(ip,Port);tcp.Start();}
            catch {udp.Close();throw;}
            new Thread(UdpLoop){IsBackground=true,Name="USB adapter DNS UDP"}.Start();
            new Thread(TcpLoop){IsBackground=true,Name="USB adapter DNS TCP"}.Start();
        }
        void UdpLoop() {
            while(!stopped) try {
                IPEndPoint remote=new IPEndPoint(IPAddress.Any,0);byte[] query=udp.Receive(ref remote);
                if(!budget.Wait(0)) {Reply(Failure(query),remote);continue;}
                ThreadPool.QueueUserWorkItem(ignored=>{try {Reply(Resolve(query),remote);}catch {Reply(Failure(query),remote);}finally {budget.Release();}});
            } catch(SocketException){if(stopped)return;}catch(ObjectDisposedException){return;}
        }
        void Reply(byte[] bytes,IPEndPoint endpoint) {
            if(bytes==null||stopped)return;
            try {lock(udp)udp.Send(bytes,bytes.Length,endpoint);}catch(SocketException){}catch(ObjectDisposedException){}
        }
        void TcpLoop() {
            while(!stopped) try {
                TcpClient client=tcp.AcceptTcpClient();
                if(!budget.Wait(0)){client.Close();continue;}
                ThreadPool.QueueUserWorkItem(ignored=>{
                    try {using(client){client.ReceiveTimeout=10000;client.SendTimeout=10000;NetworkStream stream=client.GetStream();byte[] prefix=Exact(stream,2);int length=(prefix[0]<<8)|prefix[1];byte[] query=Exact(stream,length),answer;
                        try {answer=Resolve(query);}catch {answer=Failure(query);}
                        if(answer!=null){stream.Write(new[]{(byte)(answer.Length>>8),(byte)answer.Length},0,2);stream.Write(answer,0,answer.Length);}
                    }}catch(IOException){}catch(SocketException){}finally{budget.Release();}
                });
            }catch(SocketException){if(stopped)return;}catch(ObjectDisposedException){return;}
        }
        byte[] Resolve(byte[] query) {
            if(query.Length<12||query.Length>65535)throw new IOException("Invalid DNS query.");
            HttpWebRequest request=(HttpWebRequest)WebRequest.Create("https://cloudflare-dns.com/dns-query");
            request.Proxy=new WebProxy("http://127.0.0.1:"+proxyPort,false);
            request.Method="POST";request.ContentType="application/dns-message";request.Accept="application/dns-message";
            request.ContentLength=query.Length;request.Timeout=15000;request.ReadWriteTimeout=15000;
            request.KeepAlive=true;request.AllowAutoRedirect=false;request.UseDefaultCredentials=false;
            request.ConnectionGroupName="USBCellLinkDNS-"+proxyPort;
            request.ServicePoint.ConnectionLimit=32;
            using(Timer deadline=new Timer(ignored=>{try{request.Abort();}catch{}},null,15000,Timeout.Infinite)) {
                using(Stream output=request.GetRequestStream())output.Write(query,0,query.Length);
                using(HttpWebResponse response=(HttpWebResponse)request.GetResponse()) {
                    if(response.StatusCode!=HttpStatusCode.OK)throw new IOException("DNS HTTPS request failed.");
                    if(response.ContentType==null||!response.ContentType.Split(';')[0].Trim().Equals("application/dns-message",StringComparison.OrdinalIgnoreCase))throw new IOException("DNS HTTPS response type was invalid.");
                    using(Stream input=response.GetResponseStream())using(MemoryStream body=new MemoryStream()) {
                        byte[] buffer=new byte[4096];int count;
                        while((count=input.Read(buffer,0,buffer.Length))>0){if(body.Length+count>65535)throw new IOException("DNS response too large.");body.Write(buffer,0,count);}
                        byte[] answer=body.ToArray();
                        if(answer.Length<12||answer[0]!=query[0]||answer[1]!=query[1]||(answer[2]&128)==0)throw new IOException("Invalid DNS response.");
                        return answer;
                    }
                }
            }
        }
        static byte[] Failure(byte[] query) {
            if(query.Length<12)return null;byte[] reply=(byte[])query.Clone();reply[2]|=128;reply[3]=(byte)((reply[3]&240)|2);
            reply[6]=reply[7]=reply[8]=reply[9]=reply[10]=reply[11]=0;return reply;
        }
        static byte[] Exact(Stream stream,int length){byte[] result=new byte[length];int position=0;while(position<length){int count=stream.Read(result,position,length-position);if(count<=0)throw new EndOfStreamException();position+=count;}return result;}
        public void Dispose(){stopped=true;udp.Close();tcp.Stop();}
    }
}
