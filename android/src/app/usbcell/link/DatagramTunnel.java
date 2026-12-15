package app.usbcell.link;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BooleanSupplier;

/** Length-framed SOCKS UDP packets inside an app-owned USB virtual stream. */
public final class DatagramTunnel implements Closeable {
    public interface Provider {
        InetAddress[] resolve(String host) throws IOException;
        DatagramSocket open(InetAddress address,int port) throws IOException;
    }
    private static final Semaphore BUDGET=new Semaphore(128);
    private static final ScheduledExecutorService WATCHER=Executors.newSingleThreadScheduledExecutor(r->{Thread t=new Thread(r,"USB UDP cleanup");t.setDaemon(true);return t;});
    private final Socket client;
    private final InputStream input;
    private final Provider provider;
    private final BooleanSupplier available;
    private final Map<String,Flow> flows=new HashMap<>();
    private final AtomicBoolean closed=new AtomicBoolean();
    private final Object outputLock=new Object();
    private ScheduledFuture<?> watch;
    public DatagramTunnel(Socket client,InputStream input,Provider provider,BooleanSupplier available) {
        this.client=client;this.input=input;this.provider=provider;this.available=available;
    }
    public void run() throws IOException {
        try {
            if(!available.getAsBoolean())throw new IOException("No cellular connection");
            if(client instanceof ProxyServer.CancellableClient)
                ((ProxyServer.CancellableClient)client).onCancelled(this::close);
            if(closed.get())return;
            client.getOutputStream().write("HTTP/1.1 200 Connection Established\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
            client.getOutputStream().flush();
            watch=WATCHER.scheduleAtFixedRate(()->{
                if(!available.getAsBoolean()){close();return;}
                synchronized(flows){for(Flow flow:new ArrayList<>(flows.values()))if(System.nanoTime()-flow.lastUse>TimeUnit.SECONDS.toNanos(60))flow.close();}
            },1,1,TimeUnit.SECONDS);
            if(closed.get()){watch.cancel(false);return;}
            DataInputStream wire=new DataInputStream(input);
            while(!closed.get()) {
                int length=wire.readUnsignedShort();
                byte[] packet=new byte[length];wire.readFully(packet);
                if(!available.getAsBoolean())break;
                sendPacket(packet);
            }
        } finally {close();}
    }
    private void sendPacket(byte[] packet) {
        try {
            DataInputStream request=new DataInputStream(new ByteArrayInputStream(packet));
            if(request.readUnsignedShort()!=0||request.readUnsignedByte()!=0)return;
            int type=request.readUnsignedByte();String host;
            if(type==1){byte[] ip=new byte[4];request.readFully(ip);host=InetAddress.getByAddress(ip).getHostAddress();}
            else if(type==4){byte[] ip=new byte[16];request.readFully(ip);host=InetAddress.getByAddress(ip).getHostAddress();}
            else if(type==3){int length=request.readUnsignedByte();if(length==0)return;byte[] domain=new byte[length];request.readFully(domain);for(byte b:domain)if((b&255)<33||(b&255)>126)return;host=new String(domain,StandardCharsets.US_ASCII);}
            else return;
            int port=request.readUnsignedShort();if(port==0||request.available()>65507)return;
            byte[] payload=new byte[request.available()];request.readFully(payload);
            String key=type+"/"+host+"/"+port;
            Flow flow;
            synchronized(flows){flow=flows.get(key);}
            if(flow==null){
                if(!BUDGET.tryAcquire())return;
                DatagramSocket socket=null;
                try {
                    InetAddress[] addresses=provider.resolve(host);if(addresses.length==0)return;
                    if(closed.get()||!available.getAsBoolean())return;
                    // Network-bound sockets allow Android's cellular IPv4 translation when required.
                    socket=provider.open(addresses[0],port);socket.setSoTimeout(1000);
                    Flow created=new Flow(key,socket);
                    synchronized(flows){if(closed.get())return;flows.put(key,created);}
                    flow=created;socket=null;
                    Thread thread=new Thread(created::receive,"USB UDP receive");thread.setDaemon(true);thread.start();
                } finally {
                    if(socket!=null)socket.close();
                    if(flow==null)BUDGET.release();
                }
            }
            flow.lastUse=System.nanoTime();
            try {flow.socket.send(new DatagramPacket(payload,payload.length));}
            catch(IOException failure){flow.close();}
        } catch(IOException|IllegalArgumentException ignored) { }
    }
    private final class Flow implements Closeable {
        final String key;final DatagramSocket socket;final AtomicBoolean disposed=new AtomicBoolean();
        volatile long lastUse=System.nanoTime();
        Flow(String key,DatagramSocket socket){this.key=key;this.socket=socket;}
        void receive(){
            byte[] buffer=new byte[65507];
            try {
                while(!closed.get()&&!disposed.get()) {
                    DatagramPacket packet=new DatagramPacket(buffer,buffer.length);
                    try {socket.receive(packet);}catch(SocketTimeoutException idle){continue;}catch(SocketException unavailable){break;}
                    lastUse=System.nanoTime();
                    byte[] address=packet.getAddress().getAddress();int length=4+address.length+2+packet.getLength();
                    ByteArrayOutputStream bytes=new ByteArrayOutputStream(length+2);DataOutputStream output=new DataOutputStream(bytes);
                    output.writeShort(length);output.writeShort(0);output.writeByte(0);output.writeByte(address.length==4?1:4);
                    output.write(address);output.writeShort(packet.getPort());output.write(packet.getData(),packet.getOffset(),packet.getLength());
                    synchronized(outputLock){if(closed.get())return;client.getOutputStream().write(bytes.toByteArray());client.getOutputStream().flush();}
                }
            } catch(IOException failure){if(!disposed.get())DatagramTunnel.this.close();}
            finally {close();}
        }
        public void close(){if(!disposed.compareAndSet(false,true))return;socket.close();synchronized(flows){flows.remove(key,this);}BUDGET.release();}
    }
    @Override public void close(){
        if(!closed.compareAndSet(false,true))return;
        if(watch!=null)watch.cancel(false);
        synchronized(flows){for(Flow flow:new ArrayList<>(flows.values()))flow.close();}
        try{client.close();}catch(IOException ignored){}
    }
}
