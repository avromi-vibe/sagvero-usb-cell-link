package app.usbcell.link.temporary;

import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.BooleanSupplier;

/** Race network-bound IPv6/IPv4 sockets without serial per-address stalls. */
public final class AddressRacer {
    public interface SocketProvider { Socket create() throws IOException; }
    public static Socket connect(InetAddress[] addresses,int port,SocketProvider provider,int deadlineMs,int staggerMs) throws IOException {
        return connect(addresses,port,provider,deadlineMs,staggerMs,()->false);
    }
    public static Socket connect(InetAddress[] addresses,int port,SocketProvider provider,int deadlineMs,int staggerMs,BooleanSupplier cancelled) throws IOException {
        List<InetAddress> ordered=interleaved(addresses);
        if(ordered.isEmpty()) throw new UnknownHostException("Destination did not resolve");
        final long deadline=System.nanoTime()+TimeUnit.MILLISECONDS.toNanos(deadlineMs);
        final Object gate=new Object();
        final Set<Socket> sockets=new HashSet<>();
        final boolean[] finished={false};
        ExecutorService executor=Executors.newCachedThreadPool();
        CompletionService<Socket> results=new ExecutorCompletionService<>(executor);
        Socket winner=null;IOException failure=null;SecurityException permission=null;
        int next=0,active=0;long launch=System.nanoTime();
        try {
            while(next<ordered.size()||active>0) {
                if(cancelled.getAsBoolean()) throw new IOException("Relay stopped");
                long now=System.nanoTime();
                if(now>=deadline) throw new SocketTimeoutException("Outbound connection deadline exceeded");
                if(next<ordered.size()&&(active==0||now>=launch)) {
                    final InetAddress address=ordered.get(next++);
                    results.submit(()->{
                        Socket socket=provider.create();
                        synchronized(gate) {
                            if(finished[0]) {quietClose(socket);return null;}
                            sockets.add(socket);
                        }
                        try {
                            long left=deadline-System.nanoTime();
                            if(left<=0) throw new SocketTimeoutException("Outbound connection deadline exceeded");
                            socket.connect(new InetSocketAddress(address,port),(int)Math.max(1,TimeUnit.NANOSECONDS.toMillis(left)));
                            synchronized(gate) {if(finished[0]) {quietClose(socket);return null;}}
                            return socket;
                        } catch(Exception error) {quietClose(socket);throw error;}
                    });
                    active++;launch=now+TimeUnit.MILLISECONDS.toNanos(staggerMs);
                }
                long wait=deadline-System.nanoTime();
                if(next<ordered.size()) wait=Math.min(wait,Math.max(0,launch-System.nanoTime()));
                Future<Socket> result=results.poll(Math.max(0,Math.min(wait,TimeUnit.MILLISECONDS.toNanos(50))),TimeUnit.NANOSECONDS);
                if(result==null) continue;
                active--;
                try {
                    Socket connected=result.get();
                    if(connected!=null) {if(cancelled.getAsBoolean()) throw new IOException("Relay stopped");winner=connected;return connected;}
                } catch(ExecutionException error) {
                    Throwable cause=error.getCause();
                    if(cause instanceof SecurityException) permission=(SecurityException)cause;
                    else if(cause instanceof IOException) failure=(IOException)cause;
                    else failure=new IOException("Outbound connection failed",cause);
                }
            }
            if(permission!=null) throw permission;
            throw failure==null?new ConnectException("Outbound connection failed"):failure;
        } catch(InterruptedException error) {
            Thread.currentThread().interrupt();throw new IOException("Outbound connection interrupted",error);
        } finally {
            synchronized(gate) {finished[0]=true;for(Socket socket:sockets) if(socket!=winner) quietClose(socket);}
            executor.shutdownNow();
        }
    }
    private static List<InetAddress> interleaved(InetAddress[] addresses) {
        List<InetAddress> ipv4=new ArrayList<>(),ipv6=new ArrayList<>(),ordered=new ArrayList<>();
        for(InetAddress address:new LinkedHashSet<>(Arrays.asList(addresses)))
            (address instanceof Inet6Address?ipv6:ipv4).add(address);
        boolean six=addresses.length>0&&addresses[0] instanceof Inet6Address;
        int fourIndex=0,sixIndex=0;
        while(ordered.size()<8&&(fourIndex<ipv4.size()||sixIndex<ipv6.size())) {
            if(six&&sixIndex<ipv6.size()) ordered.add(ipv6.get(sixIndex++));
            else if(!six&&fourIndex<ipv4.size()) ordered.add(ipv4.get(fourIndex++));
            else if(sixIndex<ipv6.size()) ordered.add(ipv6.get(sixIndex++));
            else ordered.add(ipv4.get(fourIndex++));
            six=!six;
        }
        return ordered;
    }
    private static void quietClose(Socket socket) {try {socket.close();}catch(IOException ignored) {}}
}
