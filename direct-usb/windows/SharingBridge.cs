using System;
using System.Collections.Concurrent;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Threading;
using System.Diagnostics;

namespace UsbCellLink {
    // The transport may be USB or a local test stream. No system settings are changed here.
    public sealed class SharingBridge : IDisposable {
        const int Window=65536;
        const int MaximumChannels=256;
        const byte Open=1, Data=2, Fin=3, Close=4, Opened=5, Error=6, Ping=7, Pong=8, Credit=9;
        readonly Stream transport;
        readonly TcpListener listener;
        readonly ConcurrentDictionary<int, Channel> channels=new ConcurrentDictionary<int, Channel>();
        readonly object sendLock=new object();
        readonly Thread reader, acceptor;
        readonly Timer heartbeat;
        readonly long startupDeadline;
        int disposed, nextId;
        int phoneSeen;
        int heartbeatRunning;
        int failureRecorded;
        readonly int idleSeconds,halfClosedIdleSeconds,pressureIdleSeconds;
        long acceptedChannels,rejectedChannels,reapedChannels,finishedChannels,abortedChannels,peerRejectedChannels,peerClosedChannels;
        long lastPong=DateTime.UtcNow.Ticks;
        public int Port { get; private set; }
        public bool IsConnected { get { return disposed==0; } }
        public string LastError { get; private set; }
        public int ActiveChannels { get { return channels.Count; } }
        public long AcceptedChannels { get { return Interlocked.Read(ref acceptedChannels); } }
        public long RejectedChannels { get { return Interlocked.Read(ref rejectedChannels); } }
        public long ReapedChannels { get { return Interlocked.Read(ref reapedChannels); } }
        public string GetDiagnosticSummary() {
            int halfClosed=0;long oldest=0;long now=Stopwatch.GetTimestamp();
            foreach(Channel channel in channels.Values) {
                if(channel.IsHalfClosed) halfClosed++;
                oldest=Math.Max(oldest,channel.IdleAgeSeconds(now));
            }
            return "Active="+channels.Count+";Limit="+MaximumChannels+";HalfClosed="+halfClosed+";OldestPayloadIdleSeconds="+oldest+";Accepted="+AcceptedChannels+";Rejected="+RejectedChannels+";Reaped="+ReapedChannels+";Finished="+Interlocked.Read(ref finishedChannels)+";Aborted="+Interlocked.Read(ref abortedChannels)+";PeerRejected="+Interlocked.Read(ref peerRejectedChannels)+";PeerClosed="+Interlocked.Read(ref peerClosedChannels);
        }
        public SharingBridge(Stream transport) : this(transport,20) { }
        public SharingBridge(Stream transport,int startupSeconds) : this(transport,startupSeconds,300,30,30) { }
        public SharingBridge(Stream transport,int startupSeconds,int idleSeconds,int halfClosedIdleSeconds,int pressureIdleSeconds) {
            if(startupSeconds<1||startupSeconds>120) throw new ArgumentOutOfRangeException("startupSeconds");
            if(idleSeconds<1||halfClosedIdleSeconds<1||pressureIdleSeconds<1) throw new ArgumentOutOfRangeException("idleSeconds");
            this.idleSeconds=idleSeconds;this.halfClosedIdleSeconds=halfClosedIdleSeconds;this.pressureIdleSeconds=pressureIdleSeconds;
            this.transport=transport;
            startupDeadline=DateTime.UtcNow.AddSeconds(startupSeconds).Ticks;
            listener=new TcpListener(IPAddress.Loopback,0); listener.Start(128);
            Port=((IPEndPoint)listener.LocalEndpoint).Port;
            reader=new Thread(ReadLoop) { IsBackground=true, Name="USB sharing receive" };
            acceptor=new Thread(AcceptLoop) { IsBackground=true, Name="USB sharing local proxy" };
            heartbeat=new Timer(Heartbeat,null,Timeout.Infinite,Timeout.Infinite);
            reader.Start(); acceptor.Start(); heartbeat.Change(1000,3000);
        }
        void Heartbeat(object ignored) {
            if(disposed!=0||Interlocked.CompareExchange(ref heartbeatRunning,1,0)!=0) return;
            try {
                ReapIdle(false);
                long now=DateTime.UtcNow.Ticks;
                if((Interlocked.CompareExchange(ref phoneSeen,0,0)==0 && now>startupDeadline) ||
                    (Interlocked.CompareExchange(ref phoneSeen,0,0)!=0 && now-Interlocked.Read(ref lastPong)>TimeSpan.FromSeconds(20).Ticks))
                    throw new IOException("The phone stopped responding.");
                Send(Ping,0,BitConverter.GetBytes(DateTime.UtcNow.Ticks));
            } catch(Exception ex) { Fail(ex); }
            finally {Interlocked.Exchange(ref heartbeatRunning,0);}
        }
        void ReapIdle(bool pressure) {
            long now=Stopwatch.GetTimestamp();
            foreach(Channel channel in channels.Values) {
                long age=channel.IdleAgeSeconds(now);
                if(age>=(pressure?pressureIdleSeconds:(channel.IsHalfClosed?halfClosedIdleSeconds:idleSeconds))&&channel.ReapIfIdle(now,pressure))
                    Interlocked.Increment(ref reapedChannels);
            }
        }
        void RejectBusy(TcpClient socket) {
            Interlocked.Increment(ref rejectedChannels);
            // Reject as an HTTP proxy, without accepting another USB channel.
            // A bounded asynchronous write keeps the acceptor responsive.
            new Thread(()=>{
                try {
                    socket.SendTimeout=500;socket.ReceiveTimeout=500;
                    byte[] body=System.Text.Encoding.ASCII.GetBytes("USB Cell Link is busy. Retry shortly.\n");
                    byte[] header=System.Text.Encoding.ASCII.GetBytes("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nRetry-After: 2\r\nContent-Type: text/plain\r\nContent-Length: "+body.Length+"\r\n\r\n");
                    NetworkStream stream=socket.GetStream();stream.Write(header,0,header.Length);stream.Write(body,0,body.Length);
                    // Drain a bounded request header so close does not discard
                    // the response because the socket still has unread input.
                    byte[] drain=new byte[1024];int total=0;long start=Stopwatch.GetTimestamp();
                    while(total<16384&&(Stopwatch.GetTimestamp()-start)<Stopwatch.Frequency/2) {
                        if(!stream.DataAvailable) break;
                        int count=stream.Read(drain,0,Math.Min(drain.Length,16384-total));if(count<=0) break;total+=count;
                    }
                    socket.Client.Shutdown(SocketShutdown.Send);
                } catch(IOException) {}catch(SocketException) {}catch(ObjectDisposedException) {}
                finally {socket.Close();}
            }) {IsBackground=true,Name="USB sharing busy response"}.Start();
        }
        public bool WaitForPhone(int milliseconds) {
            long initial=Interlocked.Read(ref lastPong);
            DateTime deadline=DateTime.UtcNow.AddMilliseconds(milliseconds);
            Send(Ping,0,BitConverter.GetBytes(initial));
            while(IsConnected && DateTime.UtcNow<deadline) {
                if(Interlocked.Read(ref lastPong)!=initial) return true;
                Thread.Sleep(20);
            }
            return false;
        }
        void AcceptLoop() {
            try {
                while(disposed==0) {
                    TcpClient socket=listener.AcceptTcpClient();
                    if(channels.Count>=MaximumChannels) ReapIdle(true);
                    // Keep a bounded pending socket instead of resetting a burst
                    // immediately. The reader and cleanup timer can free slots
                    // while this acceptor waits; no pending worker is created.
                    long admissionDeadline=Stopwatch.GetTimestamp()+8L*Stopwatch.Frequency;
                    while(disposed==0 && channels.Count>=MaximumChannels && Stopwatch.GetTimestamp()<admissionDeadline)
                        Thread.Sleep(25);
                    if(disposed!=0) {socket.Close();return;}
                    if(channels.Count>=MaximumChannels) { RejectBusy(socket); continue; }
                    socket.NoDelay=true;
                    int id=Interlocked.Increment(ref nextId);
                    if(id<=0) { socket.Close(); throw new IOException("Channel IDs exhausted; reconnect the USB session."); }
                    Channel channel=new Channel(this,id,socket);
                    if(!channels.TryAdd(id,channel)) { socket.Close(); throw new IOException("Duplicate local channel."); }
                    Interlocked.Increment(ref acceptedChannels);
                    Send(Open,id,new byte[0]); channel.Start();
                }
            } catch(Exception ex) { if(disposed==0) Fail(ex); }
        }
        void ReadLoop() {
            try {
                while(disposed==0) {
                    byte[] header=Exact(8);
                    int size=BitConverter.ToInt32(header,4);
                    if(header[0]!=85 || header[1]!=67 || header[2]!=76 || header[3]!=49 || size<1 || size>4096)
                        throw new IOException("Invalid USB frame.");
                    byte[] frame=Exact(size);
                    if(size==1 && frame[0]==0) continue;
                    if(size<5) throw new IOException("Invalid channel frame.");
                    byte type=frame[0]; int id=BitConverter.ToInt32(frame,1);
                    byte[] body=new byte[size-5]; Buffer.BlockCopy(frame,5,body,0,body.Length);
                    if(type==Pong && id==0 && body.Length==8) { Interlocked.Exchange(ref lastPong,DateTime.UtcNow.Ticks); Interlocked.Exchange(ref phoneSeen,1); continue; }
                    if(id<=0) throw new IOException("Invalid channel ID.");
                    Channel channel;
                    if(!channels.TryGetValue(id,out channel)) continue;
                    if(type==Opened && body.Length==0) channel.MarkOpen();
                    else if(type==Data) channel.Receive(body);
                    else if(type==Fin && body.Length==0) channel.ReceiveFin();
                    else if((type==Close || type==Error) && body.Length==0) {
                        if(type==Error) Interlocked.Increment(ref peerRejectedChannels);
                        else Interlocked.Increment(ref peerClosedChannels);
                        channel.Dispose();
                    }
                    else if(type==Credit && body.Length==4) channel.AddCredit(BitConverter.ToInt32(body,0));
                    else throw new IOException("Unexpected channel message.");
                }
            } catch(Exception ex) { if(disposed==0) Fail(ex); }
        }
        byte[] Exact(int length) {
            byte[] bytes=new byte[length]; int offset=0;
            while(offset<length) { int count=transport.Read(bytes,offset,length-offset); if(count<=0) throw new EndOfStreamException("USB disconnected."); offset+=count; }
            return bytes;
        }
        void Send(byte type,int id,byte[] body) {
            byte[] payload=new byte[5+body.Length]; payload[0]=type;
            Buffer.BlockCopy(BitConverter.GetBytes(id),0,payload,1,4); Buffer.BlockCopy(body,0,payload,5,body.Length);
            byte[] wire=LinkFrame.Encode(payload);
            lock(sendLock) {
                if(disposed!=0) throw new ObjectDisposedException("USB sharing");
                transport.Write(wire,0,wire.Length); transport.Flush();
            }
        }
        void Fail(Exception exception) {
            // Keep the initiating failure. A timer or pending write can race
            // with cleanup and otherwise replace it with ObjectDisposedException.
            if(disposed!=0 || Interlocked.CompareExchange(ref failureRecorded,1,0)!=0) return;
            LastError=exception.Message;
            Dispose();
        }
        public void Dispose() {
            if(Interlocked.Exchange(ref disposed,1)!=0) return;
            heartbeat.Dispose(); listener.Stop();
            foreach(Channel channel in channels.Values) channel.Dispose();
            // Cancel USB reads/writes before joining. No network settings are altered.
            transport.Dispose();
            if(Thread.CurrentThread!=reader) reader.Join(5000);
            if(Thread.CurrentThread!=acceptor) acceptor.Join(5000);
        }
        sealed class Channel : IDisposable {
            static readonly byte[] Eof=new byte[0];
            readonly SharingBridge peer;
            readonly int id;
            readonly TcpClient socket;
            readonly NetworkStream stream;
            readonly ManualResetEventSlim opened=new ManualResetEventSlim();
            readonly BlockingCollection<byte[]> incoming=new BlockingCollection<byte[]>();
            readonly object gate=new object();
            int disposed, sendCredit=Window, receiveCredit=Window;
            bool isOpen, receiveFin, writerDone, sendFin;
            long lastPayload=Stopwatch.GetTimestamp();
            public bool IsHalfClosed {get {lock(gate) return sendFin||receiveFin;}}
            public long IdleAgeSeconds(long now) {return Math.Max(0,(now-Interlocked.Read(ref lastPayload))/Stopwatch.Frequency);}
            void PayloadProgress() {lock(gate) {if(disposed==0) Interlocked.Exchange(ref lastPayload,Stopwatch.GetTimestamp());}}
            public Channel(SharingBridge peer,int id,TcpClient socket) { this.peer=peer; this.id=id; this.socket=socket; this.stream=socket.GetStream(); }
            public void Start() {
                new Thread(()=>Upload(null)) { IsBackground=true }.Start();
                new Thread(()=>Download(null)) { IsBackground=true }.Start();
            }
            public void MarkOpen() {
                lock(gate) { if(disposed!=0) return;if(isOpen) throw new IOException("Duplicate open acknowledgement."); isOpen=true; opened.Set(); }
            }
            void Upload(object ignored) {
                try {
                    if(!opened.Wait(10000) || disposed!=0) throw new IOException("Phone connection timed out.");
                    byte[] buffer=new byte[4091]; int count;
                    while((count=stream.Read(buffer,0,buffer.Length))>0) {
                        PayloadProgress();
                        int position=0;
                        while(position<count) {
                            int take;
                            lock(gate) {
                                while(sendCredit==0 && disposed==0) Monitor.Wait(gate);
                                if(disposed!=0) return;
                                take=Math.Min(sendCredit,count-position); sendCredit-=take;
                            }
                            byte[] data=new byte[take]; Buffer.BlockCopy(buffer,position,data,0,take);
                            peer.Send(Data,id,data); position+=take;
                            PayloadProgress();
                        }
                    }
                    lock(gate) { sendFin=true; }
                    peer.Send(Fin,id,new byte[0]); Finish();
                } catch { Abort(); }
            }
            void Download(object ignored) {
                try {
                    foreach(byte[] data in incoming.GetConsumingEnumerable()) {
                        if(disposed!=0) return;
                        if(data==Eof) {
                            socket.Client.Shutdown(SocketShutdown.Send);
                            lock(gate) { writerDone=true; }
                            Finish(); return;
                        }
                        stream.Write(data,0,data.Length);
                        PayloadProgress();
                        lock(gate) { receiveCredit+=data.Length; }
                        peer.Send(Credit,id,BitConverter.GetBytes(data.Length));
                    }
                } catch { Abort(); }
            }
            public void Receive(byte[] data) {
                lock(gate) {
                    if(disposed!=0) return;
                    if(!isOpen || receiveFin || data.Length==0 || data.Length>receiveCredit) throw new IOException("Channel receive window exceeded.");
                    receiveCredit-=data.Length; incoming.Add(data);
                    PayloadProgress();
                }
            }
            public void ReceiveFin() {
                lock(gate) {
                    if(disposed!=0) return;
                    if(receiveFin) throw new IOException("Duplicate channel EOF.");
                    receiveFin=true; incoming.Add(Eof);
                }
            }
            public void AddCredit(int count) {
                lock(gate) {
                    if(disposed!=0) return;
                    if(count<=0 || count>Window-sendCredit) throw new IOException("Invalid channel credit.");
                    sendCredit+=count; Monitor.PulseAll(gate);
                }
            }
            void Finish() { lock(gate) { if(sendFin && writerDone && DisposeCore()) Interlocked.Increment(ref peer.finishedChannels); } }
            void Abort() {if(!DisposeCore()) return;Interlocked.Increment(ref peer.abortedChannels);try { peer.Send(Close,id,new byte[0]); } catch { } }
            public bool ReapIfIdle(long now,bool pressure) {
                lock(gate) {
                    int limit=pressure?peer.pressureIdleSeconds:((sendFin||receiveFin)?peer.halfClosedIdleSeconds:peer.idleSeconds);
                    if(disposed!=0||IdleAgeSeconds(now)<limit) return false;
                    // A request already waiting in the kernel must not be
                    // discarded merely because its upload thread has not run yet.
                    try {if(socket.Available>0) {PayloadProgress();return false;}}
                    catch(SocketException) {}catch(ObjectDisposedException) {} // A reset socket is eligible for cleanup, not a whole-link failure.
                    if(!DisposeCore()) return false;
                }
                try {peer.Send(Close,id,new byte[0]);}catch {}return true;
            }
            public void Dispose() {
                DisposeCore();
            }
            bool DisposeCore() {
                lock(gate) {
                    if(Interlocked.Exchange(ref disposed,1)!=0) return false;
                    Channel removed; peer.channels.TryRemove(id,out removed);
                    opened.Set(); Monitor.PulseAll(gate);
                    socket.Close(); incoming.CompleteAdding();
                    byte[] item; while(incoming.TryTake(out item)) { }
                    return true;
                }
            }
        }
    }
}
