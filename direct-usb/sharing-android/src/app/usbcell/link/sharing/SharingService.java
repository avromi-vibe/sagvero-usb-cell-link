package app.usbcell.link.sharing;

import android.app.*;
import android.content.*;
import android.net.*;
import android.os.*;
import app.usbcell.link.ProxyServer;
import app.usbcell.link.DatagramTunnel;
import app.usbcell.link.temporary.AddressRacer;
import java.io.*;
import java.net.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;

/** Foreground app-owned relay, reached only through the phone's loopback USB bridge. */
public final class SharingService extends Service {
    public static final int PORT=19871;
    public static volatile String status="Stopped";
    private final AtomicReference<Network> cellular=new AtomicReference<>();
    private ConnectivityManager manager;
    private boolean registered,started;
    private volatile boolean stopping;
    private volatile boolean listenerFailed;
    private volatile Socket session;
    private volatile MuxServer mux;
    private ServerSocket listener;
    private ProxyServer proxy;
    private PowerManager.WakeLock wakeLock;
    private final ConnectivityManager.NetworkCallback callback=new ConnectivityManager.NetworkCallback() {
        @Override public void onAvailable(Network network) {cellular.set(network);refreshStatus();}
        @Override public void onLost(Network network) {if(cellular.compareAndSet(network,null)) refreshStatus();}
    };
    @Override public void onCreate() {
        super.onCreate();
        getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel("sharing","USB internet sharing",NotificationManager.IMPORTANCE_LOW));
        status="Starting sharing…";startForeground(1,notification());
    }
    @Override public int onStartCommand(Intent intent,int flags,int id) {
        if(intent==null||"stop".equals(intent.getAction())) {stopSelf();return START_NOT_STICKY;}
        if(started) return START_NOT_STICKY;
        started=true;
        try {
            listener=new ServerSocket();listener.setReuseAddress(true);
            listener.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"),PORT),1);
            manager=getSystemService(ConnectivityManager.class);
            proxy=new ProxyServer(this::dialCellular,this::serveDatagrams);
            manager.requestNetwork(new NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(),callback);registered=true;
            wakeLock=getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"USBCellLink:internet");wakeLock.acquire();
            refreshStatus();
            new Thread(this::acceptSessions,"USB app sessions").start();
        } catch(Exception error) {status="Could not start: "+error.getMessage();stopSelf();}
        return START_NOT_STICKY;
    }
    private void acceptSessions() {
        while(!stopping) {
            Socket current=null;MuxServer currentMux=null;
            try {
                current=listener.accept();
                if(stopping) {current.close();return;}
                current.setTcpNoDelay(true);session=current;
                currentMux=new MuxServer(new BufferedInputStream(current.getInputStream(),16384),current.getOutputStream(),proxy::serve);
                mux=currentMux;refreshStatus();currentMux.run();
            } catch(Exception error) {
                if(!stopping&&current==null) {listenerFailed=true;status="USB listener stopped: "+error.getMessage();stopSelf();return;}
            } finally {
                if(currentMux!=null) currentMux.close();
                if(current!=null) try {current.close();}catch(IOException ignored) {}
                mux=null;session=null;refreshStatus();
            }
        }
    }
    private void serveDatagrams(Socket client,InputStream input) throws IOException {
        final Network network=cellular.get();
        if(network==null||stopping) throw new IOException("No cellular connection");
        DatagramTunnel.Provider provider=new DatagramTunnel.Provider() {
            public InetAddress[] resolve(String host) throws IOException {return network.getAllByName(host);}
            public DatagramSocket open(InetAddress address,int port) throws IOException {
                DatagramSocket socket=new DatagramSocket(null);
                try {network.bindSocket(socket);socket.connect(address,port);return socket;}
                catch(IOException|RuntimeException error){socket.close();throw error;}
            }
        };
        new DatagramTunnel(client,input,provider,()->!stopping&&network.equals(cellular.get())).run();
    }
    private Socket dialCellular(String host,int port,BooleanSupplier cancelled) throws IOException {
        if(cancelled.getAsBoolean()) throw new IOException("Relay stopped");
        Network network=cellular.get();
        if(network==null) throw new IOException("No cellular connection");
        InetAddress[] addresses=network.getAllByName(host);
        if(cancelled.getAsBoolean()) throw new IOException("Relay stopped");
        Socket connected=AddressRacer.connect(addresses,port,()->network.getSocketFactory().createSocket(),10000,250,cancelled);
        if(stopping||!network.equals(cellular.get())) {
            connected.close();throw new IOException(stopping?"Relay stopped":"Cellular network changed");
        }
        return connected;
    }
    private void refreshStatus() {
        if(stopping||listenerFailed) return;
        status=(session==null?"Ready — connect from Windows":"Windows connected")+
            (cellular.get()==null?"; waiting for mobile data":"; cellular data available");
        getSystemService(NotificationManager.class).notify(1,notification());
    }
    private Notification notification() {
        PendingIntent open=PendingIntent.getActivity(this,0,new Intent(this,SharingActivity.class),PendingIntent.FLAG_IMMUTABLE);
        PendingIntent stop=PendingIntent.getService(this,1,new Intent(this,SharingService.class).setAction("stop"),PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this,"sharing").setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentTitle("USB Cell Link Internet").setContentText(status).setContentIntent(open).setOngoing(true)
            .addAction(new Notification.Action.Builder(null,"Stop",stop).build()).build();
    }
    @Override public void onDestroy() {
        stopping=true;
        if(listener!=null) try {listener.close();}catch(IOException ignored) {}
        Socket current=session;if(current!=null) try {current.close();}catch(IOException ignored) {}
        MuxServer currentMux=mux;
        try {if(currentMux!=null) currentMux.close();}
        finally {
            try {if(proxy!=null) proxy.close();}
            finally {
                try {if(registered) manager.unregisterNetworkCallback(callback);}
                finally {cellular.set(null);if(wakeLock!=null&&wakeLock.isHeld()) wakeLock.release();}
            }
        }
        if(!status.startsWith("Could not")&&!status.startsWith("USB listener stopped")) status="Stopped";
        stopForeground(STOP_FOREGROUND_REMOVE);super.onDestroy();
    }
    @Override public IBinder onBind(Intent intent) {return null;}
}
