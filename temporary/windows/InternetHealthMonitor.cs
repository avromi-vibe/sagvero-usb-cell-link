using System;
using System.Threading;
namespace UsbCellLink {
    public sealed class InternetHealthMonitor : IDisposable {
        public sealed class Snapshot {
            public readonly string State,LastError;
            public readonly long Revision;
            public Snapshot(string state,string error,long revision){State=state;LastError=error;Revision=revision;}
        }
        readonly object gate=new object();
        readonly ManualResetEvent wake=new ManualResetEvent(false);
        readonly Func<string> check;
        readonly int interval;
        bool stopped;
        Snapshot snapshot=new Snapshot("Checking","",0);
        public InternetHealthMonitor(int port):this(CreateCheck(port),30000){}
        static Func<string> CreateCheck(int port){
            if(port<1||port>65535)throw new ArgumentOutOfRangeException("port");
            return ()=>ConnectionProbe.Check(port,8000);
        }
        public InternetHealthMonitor(Func<string> check,int intervalMs){
            if(check==null)throw new ArgumentNullException("check");
            if(intervalMs<10)throw new ArgumentOutOfRangeException("intervalMs");
            this.check=check;interval=intervalMs;
            new Thread(Run){IsBackground=true,Name="Sagvero internet health check"}.Start();
        }
        public Snapshot GetSnapshot(){lock(gate)return snapshot;}
        void Run(){
            try{
                while(true){
                    lock(gate){if(stopped)return;}
                    string state="Online",error="";
                    try{check();}catch(Exception ex){state="Unavailable";error=ex.Message;}
                    lock(gate){
                        if(stopped)return;
                        if(snapshot.State!=state||snapshot.LastError!=error)
                            snapshot=new Snapshot(state,error,snapshot.Revision+1);
                    }
                    if(wake.WaitOne(interval))return;
                }
            }finally{lock(gate){stopped=true;wake.Dispose();}}
        }
        public void Dispose(){
            // Worker owns event disposal. Serialize Set with its final cleanup,
            // and never wait for a slow network check on the UI thread.
            lock(gate){if(stopped)return;stopped=true;wake.Set();}
        }
    }
}
