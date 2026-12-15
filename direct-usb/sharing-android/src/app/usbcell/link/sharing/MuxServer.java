package app.usbcell.link.sharing;
import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import app.usbcell.link.ProxyServer;

/** Flow-controlled virtual sockets connect USB channels directly to the relay. */
public final class MuxServer implements Closeable {
    public interface Handler { void handle(Socket socket); }
    private static final int WINDOW=65536;
    private static final byte OPEN=1,DATA=2,FIN=3,CLOSE=4,OPENED=5,ERROR=6,PING=7,PONG=8,CREDIT=9;
    private static final byte[] EOF=new byte[0];
    private final InputStream input;
    private final OutputStream output;
    private final Handler handler;
    private final Map<Integer,Channel> channels=new ConcurrentHashMap<>();
    private final AtomicBoolean closed=new AtomicBoolean();
    private final Object sendLock=new Object();
    private final ExecutorService workers=Executors.newCachedThreadPool();
    public MuxServer(InputStream input,OutputStream output,Handler handler) { this.input=input;this.output=output;this.handler=handler; }
    public void run() throws IOException {
        try {
            while(!closed.get()) {
                byte[] frame=readFrame(input);
                if(frame.length==1&&frame[0]==0) continue;
                if(frame.length<5) throw new IOException("Invalid channel frame");
                byte type=frame[0];int id=number(frame,1);
                byte[] body=Arrays.copyOfRange(frame,5,frame.length);
                if(type==PING&&id==0&&body.length==8) {send(PONG,0,body);continue;}
                if(id<=0) throw new IOException("Invalid channel");
                if(type==OPEN) {
                    if(body.length!=0||channels.containsKey(id)) throw new IOException("Duplicate or malformed open");
                    if(channels.size()>=256) {send(ERROR,id,new byte[0]);continue;}
                    Channel channel=new Channel(id);channels.put(id,channel);send(OPENED,id,new byte[0]);
                    workers.execute(()->{try {handler.handle(channel);}finally {channel.close();}});continue;
                }
                Channel channel=channels.get(id);
                if(channel==null) continue;
                if(type==DATA) channel.receive(body);
                else if(type==FIN&&body.length==0) channel.receiveFin();
                else if((type==CLOSE||type==ERROR)&&body.length==0) channel.close();
                else if(type==CREDIT&&body.length==4) channel.credit(number(body,0));
                else throw new IOException("Unexpected channel message");
            }
        } finally {close();}
    }
    private final class Channel extends Socket implements ProxyServer.CancellableClient {
        final int id;
        final BlockingQueue<byte[]> incoming=new LinkedBlockingQueue<>();
        final Object writeLock=new Object();
        volatile boolean disposed;
        volatile int timeout;
        boolean receiveFin,sendFin;
        int sendCredit=WINDOW,receiveCredit=WINDOW;
        byte[] current;int offset;
        Runnable cancellation;
        Channel(int id) {this.id=id;}
        @Override public boolean isCancelled() {return disposed;}
        @Override public void onCancelled(Runnable callback) {
            synchronized(this) {if(!disposed) {cancellation=callback;return;}}
            callback.run();
        }
        final InputStream reader=new InputStream() {
            private boolean ensureCurrent() throws IOException {
                if(disposed||current==EOF) return false;
                if(current!=null) return true;
                try {
                    current=timeout==0?incoming.take():incoming.poll(timeout,TimeUnit.MILLISECONDS);offset=0;
                    if(current==null) throw new SocketTimeoutException("Request header timeout");
                    return current!=EOF&&!disposed;
                } catch(InterruptedException ex) {Thread.currentThread().interrupt();throw new IOException("USB channel interrupted",ex);}
            }
            private void consumed() throws IOException {
                if(offset!=current.length) return;
                int size=current.length;current=null;
                synchronized(Channel.this) {receiveCredit+=size;}
                send(CREDIT,id,intBytes(size));
            }
            @Override public int read() throws IOException {
                if(!ensureCurrent()) return -1;
                int value=current[offset++]&255;consumed();return value;
            }
            @Override public int read(byte[] buffer,int position,int length) throws IOException {
                if(length==0) return 0;
                if(!ensureCurrent()) return -1;
                int count=Math.min(length,current.length-offset);
                System.arraycopy(current,offset,buffer,position,count);offset+=count;consumed();return count;
            }
            @Override public int available() {return current==null||current==EOF?0:current.length-offset;}
        };
        final OutputStream writer=new OutputStream() {
            @Override public void write(int value) throws IOException {write(new byte[]{(byte)value});}
            @Override public void write(byte[] buffer,int position,int length) throws IOException {
                synchronized(writeLock) {
                    while(length>0) {
                        int count;
                        synchronized(Channel.this) {
                            try {while(sendCredit==0&&!disposed) Channel.this.wait();}
                            catch(InterruptedException ex) {Thread.currentThread().interrupt();throw new IOException("USB write interrupted",ex);}
                            if(disposed||sendFin) throw new IOException("USB channel closed");
                            count=Math.min(Math.min(length,4091),sendCredit);sendCredit-=count;
                        }
                        send(DATA,id,buffer,position,count);position+=count;length-=count;
                    }
                }
            }
            @Override public void close() throws IOException {finishOutput();}
        };
        @Override public InputStream getInputStream() {return reader;}
        @Override public OutputStream getOutputStream() {return writer;}
        @Override public void setSoTimeout(int value) {timeout=value;}
        @Override public void setTcpNoDelay(boolean value) {}
        @Override public void shutdownOutput() throws IOException {finishOutput();}
        private void finishOutput() throws IOException {
            synchronized(writeLock) {
                synchronized(this) {if(sendFin) return;sendFin=true;}
                if(!closed.get()) send(FIN,id,new byte[0]);
            }
        }
        synchronized void receive(byte[] body) throws IOException {
            if(disposed) return;
            if(receiveFin||body.length==0||body.length>receiveCredit) throw new IOException("Channel receive window exceeded");
            receiveCredit-=body.length;incoming.add(body);
        }
        synchronized void receiveFin() throws IOException {
            if(receiveFin) throw new IOException("Duplicate channel EOF");receiveFin=true;incoming.add(EOF);
        }
        synchronized void credit(int count) throws IOException {
            if(disposed) return;
            if(count<=0||count>WINDOW-sendCredit) throw new IOException("Invalid channel credit");sendCredit+=count;notifyAll();
        }
        @Override public void close() {
            Runnable callback;
            synchronized(this) {
                if(disposed) return;disposed=true;channels.remove(id,this);incoming.clear();incoming.add(EOF);notifyAll();
                callback=cancellation;cancellation=null;
            }
            if(callback!=null) callback.run();
            try {finishOutput();}catch(IOException ignored) {}
        }
    }
    private void send(byte type,int id,byte[] body) throws IOException {
        send(type,id,body,0,body.length);
    }
    private void send(byte type,int id,byte[] body,int offset,int length) throws IOException {
        if(length>4091) throw new IOException("Frame too large");
        int payloadLength=length+5;
        byte[] wire=new byte[length+13];wire[0]=85;wire[1]=67;wire[2]=76;wire[3]=49;
        for(int i=0;i<4;i++) {wire[4+i]=(byte)(payloadLength>>>(8*i));wire[9+i]=(byte)(id>>>(8*i));}
        wire[8]=type;System.arraycopy(body,offset,wire,13,length);
        synchronized(sendLock) {
            if(closed.get()) throw new IOException("USB link closed");output.write(wire);
            if(wire.length%64==0) output.write(encode(new byte[]{0}));output.flush();
        }
    }
    private static int number(byte[] bytes,int offset) {return(bytes[offset]&255)|(bytes[offset+1]&255)<<8|(bytes[offset+2]&255)<<16|(bytes[offset+3]&255)<<24;}
    private static byte[] intBytes(int value) {return new byte[]{(byte)value,(byte)(value>>>8),(byte)(value>>>16),(byte)(value>>>24)};}
    private static byte[] encode(byte[] payload) throws IOException {
        if(payload.length>4096) throw new IOException("Frame too large");
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();bytes.write(new byte[]{85,67,76,49});bytes.write(intBytes(payload.length));bytes.write(payload);return bytes.toByteArray();
    }
    private static byte[] readFrame(InputStream input) throws IOException {
        byte[] header=exact(input,8);
        if(header[0]!=85||header[1]!=67||header[2]!=76||header[3]!=49) throw new IOException("Invalid USB frame");
        int length=number(header,4);if(length<1||length>4096) throw new IOException("Invalid USB frame size");return exact(input,length);
    }
    private static byte[] exact(InputStream input,int length) throws IOException {
        byte[] bytes=new byte[length];int offset=0;
        while(offset<length) {int count=input.read(bytes,offset,length-offset);if(count<=0) throw new EOFException("USB disconnected");offset+=count;}return bytes;
    }
    @Override public void close() {
        if(!closed.compareAndSet(false,true)) return;
        for(Channel channel:channels.values()) channel.close();
        try {input.close();}catch(IOException ignored) {}
        try {output.close();}catch(IOException ignored) {}
        workers.shutdownNow();
    }
}
