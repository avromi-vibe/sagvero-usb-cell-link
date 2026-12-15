using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Cache;
using System.Net.Sockets;
using System.Text;
using System.Threading;

namespace UsbCellLink {
    /// <summary>Checks the candidate relay; never changes Windows proxy or TLS policy.</summary>
    public static class ConnectionProbe {
        const string Target="https://example.com/";
        const string CategoryHeader="X-USB-Cell-Link-Error";

        public static string Check(int port,int timeoutMs) {
            if(port<1||port>65535) throw new IOException("The local USB relay port is invalid.");
            if(timeoutMs<1) throw new IOException("The internet-check timeout must be positive.");
            Stopwatch elapsed=Stopwatch.StartNew();
            HttpWebRequest request=(HttpWebRequest)WebRequest.Create(Target);
            request.Proxy=new WebProxy(new Uri("http://127.0.0.1:"+port),false);
            request.Proxy.Credentials=null;
            request.UseDefaultCredentials=false;
            request.Credentials=null;
            request.Method="GET";
            request.Timeout=timeoutMs;
            request.ReadWriteTimeout=timeoutMs;
            request.AllowAutoRedirect=false;
            request.KeepAlive=false;
            request.Pipelined=false;
            request.CachePolicy=new RequestCachePolicy(RequestCacheLevel.NoCacheNoStore);
            request.AutomaticDecompression=DecompressionMethods.GZip|DecompressionMethods.Deflate;
            request.UserAgent="USBCellLink-ConnectivityCheck/1.0";
            request.ConnectionGroupName="USBCellLinkProbe-"+Guid.NewGuid().ToString("N");
            string result=null;IOException failure=null;
            Thread worker=new Thread(()=>{
                try {result=CheckRequest(request,port,timeoutMs,elapsed);}
                catch(IOException ex) {failure=ex;}
                catch(Exception) {failure=new IOException("The HTTPS internet check could not finish. Reconnect the temporary session and inspect its diagnostics.");}
            }) {IsBackground=true,Name="USB HTTPS connectivity check"};
            int remaining=(int)Math.Max(0,timeoutMs-elapsed.ElapsedMilliseconds);
            if(remaining==0) throw TimeoutError();
            worker.Start();
            if(!worker.Join(remaining)) {
                // Framework proxy-CONNECT setup can outlive HttpWebRequest.Timeout.
                // Abort separately so even its cleanup cannot block the UI deadline.
                new Thread(()=>{try {request.Abort();}catch(Exception) {}}) {IsBackground=true}.Start();
                throw TimeoutError();
            }
            if(failure!=null) throw failure;
            return result;
        }
        static string CheckRequest(HttpWebRequest request,int port,int timeoutMs,Stopwatch elapsed) {
            // Keep normal OS certificate validation. Abort also bounds a server
            // that slowly drips body bytes instead of completing the response.
            using(Timer deadline=new Timer(ignored=>{
                try {request.Abort();}catch(ObjectDisposedException) {}
            },null,timeoutMs,Timeout.Infinite)) {
                try {
                    using(HttpWebResponse response=(HttpWebResponse)request.GetResponse()) {
                        if(response.StatusCode!=HttpStatusCode.OK)
                            throw new IOException("The HTTPS internet check returned HTTP "+(int)response.StatusCode+" instead of a working page.");
                        using(Stream stream=response.GetResponseStream()) using(MemoryStream body=new MemoryStream()) {
                            byte[] buffer=new byte[4096];
                            while(body.Length<=65536) {
                                if(elapsed.ElapsedMilliseconds>=timeoutMs) throw TimeoutError();
                                int count=stream.Read(buffer,0,buffer.Length);
                                if(count==0) break;
                                body.Write(buffer,0,count);
                            }
                            if(body.Length>65536) throw new IOException("HTTPS responded, but the internet-check page was unexpectedly large.");
                            string html=Encoding.UTF8.GetString(body.ToArray());
                            if(html.IndexOf("Example Domain",StringComparison.OrdinalIgnoreCase)<0)
                                throw new IOException("HTTPS responded, but the expected example.com page was replaced. A sign-in or filtering page may be intercepting the connection.");
                        }
                        if(elapsed.ElapsedMilliseconds>=timeoutMs) throw TimeoutError();
                        return "HTTPS internet access verified through the USB relay.";
                    }
                } catch(WebException ex) {
                    string category=null;int status=0;
                    using(HttpWebResponse response=ex.Response as HttpWebResponse) {
                        if(response!=null) {category=Normalize(response.Headers[CategoryHeader]);status=(int)response.StatusCode;}
                    }
                    // Some .NET versions hide the headers on a failed CONNECT.
                    // Only then retry a bounded, local CONNECT for its diagnostic.
                    if(category==null&&(status==502||ex.Response==null)&&
                       ex.Status!=WebExceptionStatus.TrustFailure&&ex.Status!=WebExceptionStatus.SecureChannelFailure&&
                       elapsed.ElapsedMilliseconds<timeoutMs)
                        category=ReadConnectCategory(port,timeoutMs,elapsed);
                    if(category!=null) throw new IOException(CategoryMessage(category));
                    if(elapsed.ElapsedMilliseconds>=timeoutMs||ex.Status==WebExceptionStatus.Timeout||ex.Status==WebExceptionStatus.RequestCanceled)
                        throw TimeoutError(ex);
                    if(ex.Status==WebExceptionStatus.TrustFailure||ex.Status==WebExceptionStatus.SecureChannelFailure)
                        throw new IOException("The HTTPS certificate or secure connection could not be validated. Check Windows HTTPS filtering and the phone's internet connection; certificate checks were not bypassed.");
                    if(status==407||ex.Status==WebExceptionStatus.RequestProhibitedByProxy)
                        throw new IOException("A proxy rejected the HTTPS internet check or requires authentication.");
                    if(status!=0) throw new IOException("The phone did not provide the requested HTTPS page (HTTP "+status+"). Check mobile data and any filtering software.");
                    if(ex.Status==WebExceptionStatus.ConnectFailure||ex.Status==WebExceptionStatus.ProxyNameResolutionFailure)
                        throw new IOException("Windows could not connect to the local USB relay. Reconnect the temporary phone session and try again.");
                    throw new IOException("The USB relay has not proved a working HTTPS internet connection. Check mobile data, signal and the phone-session diagnostics.");
                } catch(IOException ex) {
                    if(elapsed.ElapsedMilliseconds>=timeoutMs) throw TimeoutError(ex);
                    throw;
                } catch(ObjectDisposedException ex) {
                    if(elapsed.ElapsedMilliseconds>=timeoutMs) throw TimeoutError(ex);
                    throw new IOException("The USB internet check connection ended unexpectedly. Reconnect the temporary session.");
                } finally {
                    try {request.ServicePoint.CloseConnectionGroup(request.ConnectionGroupName);}catch(WebException) {}catch(InvalidOperationException) {}
                }
            }
        }
        static IOException TimeoutError(Exception inner=null) {
            return new IOException("The phone did not provide working HTTPS internet before the check timed out. Check mobile data and signal, then reconnect.");
        }
        static string Normalize(string value) {
            if(string.IsNullOrEmpty(value)||value.Length>64) return null;
            value=value.Trim().ToUpperInvariant();
            foreach(char c in value) if(!((c>='A'&&c<='Z')||(c>='0'&&c<='9')||c=='_'||c=='-')) return null;
            return value.Length==0?null:value;
        }
        static string CategoryMessage(string category) {
            switch(category) {
                case "NO_CELLULAR":return "The phone has no cellular-data connection. Turn on mobile data and check the SIM's data service.";
                case "DNS":return "The phone could not resolve example.com on cellular data. Check mobile data, signal and any phone DNS settings.";
                case "PERMISSION":return "Android denied the temporary helper permission to use the network. Check the phone-session diagnostics.";
                case "CONNECT_TIMEOUT":return "The phone's cellular connection timed out while opening the HTTPS site. Check signal and mobile data.";
                case "CONNECT_FAILED":return "The phone could not open the HTTPS site through cellular data. Check mobile data, signal and any filtering software.";
                case "STOPPED":return "The temporary phone relay stopped before the HTTPS connection opened. Reconnect the temporary session.";
                case "BAD_REQUEST":return "The phone rejected the HTTPS proxy request. The Windows and phone components may be from different versions.";
                default:return "The phone rejected the HTTPS connection ("+category+"). Check the phone-session diagnostics.";
            }
        }
        static string ReadConnectCategory(int port,int timeoutMs,Stopwatch elapsed) {
            int remaining=(int)Math.Min(2000,timeoutMs-elapsed.ElapsedMilliseconds);
            if(remaining<1) return null;
            using(TcpClient tcp=new TcpClient()) {
                try {
                    var connecting=tcp.ConnectAsync(IPAddress.Loopback,port);
                    if(!connecting.Wait(remaining)) return null;
                    connecting.GetAwaiter().GetResult();
                    using(NetworkStream stream=tcp.GetStream()) {
                        remaining=(int)Math.Min(2000,timeoutMs-elapsed.ElapsedMilliseconds);
                        if(remaining<1) return null;
                        stream.WriteTimeout=remaining;
                        byte[] request=Encoding.ASCII.GetBytes("CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\nConnection: close\r\n\r\n");
                        stream.Write(request,0,request.Length);
                        using(MemoryStream headers=new MemoryStream()) {
                            int matched=0;
                            while(headers.Length<16384) {
                                remaining=(int)Math.Min(2000,timeoutMs-elapsed.ElapsedMilliseconds);
                                if(remaining<1) return null;
                                stream.ReadTimeout=remaining;
                                int value=stream.ReadByte();if(value<0) return null;
                                headers.WriteByte((byte)value);
                                byte expected=matched==0||matched==2?(byte)13:(byte)10;
                                if(value==expected) matched++;else matched=value==13?1:0;
                                if(matched==4) break;
                            }
                            string text=Encoding.ASCII.GetString(headers.ToArray());
                            string[] lines=text.Split(new[]{"\r\n"},StringSplitOptions.None);
                            if(lines.Length==0||(!lines[0].StartsWith("HTTP/1.1 502 ",StringComparison.Ordinal)&&!lines[0].StartsWith("HTTP/1.0 502 ",StringComparison.Ordinal))) return null;
                            foreach(string line in lines) {
                                int colon=line.IndexOf(':');
                                if(colon>0&&line.Substring(0,colon).Equals(CategoryHeader,StringComparison.OrdinalIgnoreCase)) return Normalize(line.Substring(colon+1));
                            }
                        }
                    }
                } catch(IOException) {}catch(SocketException) {}catch(AggregateException) {}catch(ObjectDisposedException) {}
            }
            return null;
        }
    }
}
