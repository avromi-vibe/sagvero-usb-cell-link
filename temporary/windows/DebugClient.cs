using System;
using System.Collections.Concurrent;
using System.IO;
using System.Text;
using System.Threading;

namespace UsbCellLink {
    /** Small USB debugging protocol client. It never starts adb.exe or its server. */
    public sealed class DebugClient : IDisposable {
        const uint Cnxn=0x4e584e43,Auth=0x48545541,OpenCommand=0x4e45504f,Okay=0x59414b4f,WriteCommand=0x45545257,CloseCommand=0x45534c43;
        readonly Stream transport;
        readonly IDebugIdentity identity;
        readonly object outputGate=new object();
        readonly ConcurrentDictionary<uint,DebugChannel> channels=new ConcurrentDictionary<uint,DebugChannel>();
        readonly ManualResetEventSlim ready=new ManualResetEventSlim();
        readonly Thread reader;
        int disposed,nextId,authAttempt;
        int maxPayload=4096;
        uint version;
        public bool Connected { get; private set; }
        public string LastError { get; private set; }
        public DebugClient(Stream transport,IDebugIdentity identity) {
            this.transport=transport;this.identity=identity;
            reader=new Thread(ReadLoop) {IsBackground=true,Name="USB temporary session"};reader.Start();
            try {Send(Cnxn,0x01000000,262144,Encoding.ASCII.GetBytes("host::features=shell_v2;\0"));}
            catch {Dispose();throw;}
        }
        public void Connect(int timeout) {
            if(!ready.Wait(timeout)||!Connected) {
                string error=LastError??"Unlock the phone and accept its USB debugging authorization prompt.";
                Dispose();throw new IOException(error);
            }
        }
        public Stream Open(string service,int timeout) {
            if(!Connected||disposed!=0) throw new IOException("USB debugging session is not connected.");
            uint id=unchecked((uint)Interlocked.Increment(ref nextId));
            DebugChannel channel=new DebugChannel(this,id);channels[id]=channel;
            try {
                Send(OpenCommand,id,0,Encoding.UTF8.GetBytes(service+"\0"));
                if(!channel.Opened.Wait(timeout)||channel.RemoteId==0||channel.RemoteClosed) throw new IOException("The phone could not open the requested temporary service.");
                return channel;
            } catch {channel.Dispose();throw;}
        }
        void ReadLoop() {
            try {
                while(disposed==0) {
                    byte[] header=Exact(24);uint command=BitConverter.ToUInt32(header,0);
                    uint a=BitConverter.ToUInt32(header,4),b=BitConverter.ToUInt32(header,8);
                    int length=BitConverter.ToInt32(header,12);
                    if(BitConverter.ToUInt32(header,20)!=(command^0xffffffff)||length<0||length>262144) throw new IOException("Invalid USB debugging packet.");
                    byte[] body=Exact(length);uint checksum=0;foreach(byte value in body) checksum+=value;
                    uint expected=BitConverter.ToUInt32(header,16);
                    if(checksum!=expected && !(version>=0x01000001&&expected==0)) throw new IOException("USB debugging packet checksum mismatch.");
                    if(command==Auth) {
                        if(a!=1||body.Length!=20||Connected) throw new IOException("Unexpected USB authorization request.");
                        if(authAttempt++==0) Send(Auth,2,0,identity.Sign(body));
                        else if(authAttempt<=4) Send(Auth,3,0,identity.PublicKey());
                        else throw new IOException("The phone did not accept USB authorization.");
                        continue;
                    }
                    if(command==Cnxn) {
                        if(Connected||b<4096||b>1048576) throw new IOException("Invalid USB protocol negotiation.");
                        version=a;maxPayload=(int)Math.Min(b,262144);
                        string banner=Encoding.UTF8.GetString(body);
                        if(!banner.Contains("shell_v2")) throw new IOException("The phone does not advertise the shell protocol required for temporary mode.");
                        Connected=true;ready.Set();continue;
                    }
                    DebugChannel channel;
                    if(!channels.TryGetValue(b,out channel)) continue;
                    if(command==Okay) channel.Acknowledge(a);
                    else if(command==WriteCommand) channel.Receive(a,body);
                    else if(command==CloseCommand) channel.RemoteClose();
                    else throw new IOException("Unexpected USB protocol command.");
                }
            } catch(Exception ex) {if(disposed==0) LastError=ex.Message;}
            finally {Connected=false;ready.Set();Dispose();}
        }
        byte[] Exact(int length) {
            byte[] data=new byte[length];int offset=0;
            while(offset<length) {int count=transport.Read(data,offset,length-offset);if(count<=0) throw new EndOfStreamException("USB debugging connection ended.");offset+=count;}
            return data;
        }
        void Send(uint command,uint a,uint b,byte[] body) {
            uint checksum=0;foreach(byte value in body) checksum+=value;
            byte[] header=new byte[24];uint[] words={command,a,b,(uint)body.Length,checksum,command^0xffffffff};
            for(int i=0;i<6;i++) Buffer.BlockCopy(BitConverter.GetBytes(words[i]),0,header,i*4,4);
            lock(outputGate) {
                if(disposed!=0) throw new ObjectDisposedException("USB debugging session");
                transport.Write(header,0,header.Length);if(body.Length!=0) transport.Write(body,0,body.Length);transport.Flush();
            }
        }
        public void Dispose() {
            if(Interlocked.Exchange(ref disposed,1)!=0) return;
            Connected=false;ready.Set();
            foreach(DebugChannel channel in channels.Values) channel.ConnectionLost();
            transport.Dispose();
            if(Thread.CurrentThread!=reader) reader.Join(5000);
        }
        sealed class DebugChannel : Stream {
            readonly DebugClient peer;
            readonly uint localId;
            readonly object gate=new object(),writeGate=new object();
            readonly BlockingCollection<byte[]> incoming=new BlockingCollection<byte[]>();
            public readonly ManualResetEventSlim Opened=new ManualResetEventSlim();
            public uint RemoteId;
            public bool RemoteClosed;
            bool localClosed,canWrite,receivePending;
            byte[] current;int offset;
            public DebugChannel(DebugClient peer,uint id) {this.peer=peer;localId=id;}
            public void Acknowledge(uint remote) {
                lock(gate) {
                    if(RemoteId==0) {RemoteId=remote;Opened.Set();}
                    if(remote==0||remote!=RemoteId||canWrite) throw new IOException("Unexpected USB stream acknowledgement.");
                    canWrite=true;Monitor.PulseAll(gate);
                }
            }
            public void Receive(uint remote,byte[] data) {
                lock(gate) {
                    if(localClosed||RemoteClosed) return;
                    if(remote!=RemoteId||receivePending) throw new IOException("USB stream receive window exceeded.");
                    if(data.Length==0) {peer.Send(Okay,localId,RemoteId,new byte[0]);return;}
                    receivePending=true;incoming.Add(data);
                }
            }
            public void RemoteClose() {
                lock(gate) {RemoteClosed=true;Opened.Set();Monitor.PulseAll(gate);incoming.CompleteAdding();}
                DebugChannel removed;peer.channels.TryRemove(localId,out removed);
            }
            public void ConnectionLost() {RemoteClose();}
            public override int Read(byte[] buffer,int position,int length) {
                if(length==0) return 0;
                if(localClosed) throw new ObjectDisposedException("USB stream");
                if(current==null) {
                    try {current=incoming.Take();offset=0;}
                    catch(InvalidOperationException) {return 0;}
                }
                int count=Math.Min(length,current.Length-offset);Buffer.BlockCopy(current,offset,buffer,position,count);offset+=count;
                if(offset==current.Length) {
                    current=null;lock(gate) {receivePending=false;}
                    if(!RemoteClosed) peer.Send(Okay,localId,RemoteId,new byte[0]);
                }
                return count;
            }
            public override void Write(byte[] buffer,int position,int length) {
                lock(writeGate) {
                    while(length>0) {
                        int take=Math.Min(length,peer.maxPayload);
                        lock(gate) {
                            DateTime deadline=DateTime.UtcNow.AddSeconds(30);
                            while(!canWrite&&!localClosed&&!RemoteClosed) {
                                TimeSpan left=deadline-DateTime.UtcNow;
                                if(left<=TimeSpan.Zero||!Monitor.Wait(gate,left)) throw new IOException("Phone USB stream acknowledgement timed out.");
                            }
                            if(localClosed||RemoteClosed) throw new IOException("Phone USB stream closed.");canWrite=false;
                        }
                        byte[] data=new byte[take];Buffer.BlockCopy(buffer,position,data,0,take);
                        peer.Send(WriteCommand,localId,RemoteId,data);position+=take;length-=take;
                    }
                }
            }
            protected override void Dispose(bool disposing) {
                if(!disposing) return;
                bool notify;
                lock(gate) {if(localClosed) return;localClosed=true;notify=!RemoteClosed;Opened.Set();Monitor.PulseAll(gate);if(!incoming.IsAddingCompleted) incoming.CompleteAdding();}
                DebugChannel removed;peer.channels.TryRemove(localId,out removed);
                if(notify&&RemoteId!=0) try {peer.Send(CloseCommand,localId,RemoteId,new byte[0]);}catch(IOException) {}catch(ObjectDisposedException) {}
                base.Dispose(disposing);
            }
            public override bool CanRead {get{return !localClosed;}}
            public override bool CanWrite {get{return !localClosed&&!RemoteClosed;}}
            public override bool CanSeek {get{return false;}}
            public override long Length {get{throw new NotSupportedException();}}
            public override long Position {get{throw new NotSupportedException();}set{throw new NotSupportedException();}}
            public override void Flush() {}
            public override long Seek(long offset,SeekOrigin origin) {throw new NotSupportedException();}
            public override void SetLength(long value) {throw new NotSupportedException();}
        }
    }
}
