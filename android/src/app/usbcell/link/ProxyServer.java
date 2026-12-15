package app.usbcell.link;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;

/** A loopback HTTP/CONNECT relay; all destination sockets come from the caller. */
public final class ProxyServer implements Closeable {
    public interface Dialer { Socket connect(String host, int port) throws IOException; }
    public interface CancellableDialer { Socket connect(String host, int port, BooleanSupplier cancelled) throws IOException; }
    public interface UdpHandler { void handle(Socket client, InputStream input) throws IOException; }
    private UdpHandler udpHandler;
    public interface CancellableClient { boolean isCancelled(); void onCancelled(Runnable callback); }
    private final Dialer dialer;
    private CancellableDialer cancellableDialer;
    private final ServerSocket listener;
    private final Set<Socket> sockets = ConcurrentHashMap.newKeySet();
    private final ExecutorService workers = Executors.newCachedThreadPool();
    private volatile boolean running = true;

    public ProxyServer(Dialer dialer) { this.dialer = dialer; listener = null; }
    public ProxyServer(CancellableDialer dialer) { this.dialer = null; this.cancellableDialer = dialer; listener = null; }
    public ProxyServer(CancellableDialer dialer, UdpHandler udpHandler) { this(dialer); this.udpHandler=udpHandler; }
    public void serve(Socket client) {
        sockets.add(client);
        if (!running) { quietClose(client); sockets.remove(client); return; }
        handle(client);
    }

    public ProxyServer(int port, Dialer dialer) throws IOException {
        this.dialer = dialer;
        listener = new ServerSocket();
        listener.setReuseAddress(true);
        listener.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), port));
    }
    public int getPort() { return listener.getLocalPort(); }
    public void start() {
        if (listener == null) throw new IllegalStateException("This relay accepts virtual streams only");
        workers.execute(() -> {
            while (running) {
                try {
                    Socket client = listener.accept();
                    client.setTcpNoDelay(true);
                    sockets.add(client);
                    workers.execute(() -> handle(client));
                } catch (IOException | RejectedExecutionException ex) {
                    if (running) close();
                }
            }
        });
    }
    private static String line(InputStream in, int[] budget) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        int previous = -1;
        for (;;) {
            int next = in.read();
            if (next < 0) throw new EOFException();
            if (--budget[0] < 0) throw new IOException("Headers too large");
            if (previous == '\r' && next == '\n') {
                byte[] result = bytes.toByteArray();
                return new String(result, 0, result.length - 1, StandardCharsets.ISO_8859_1);
            }
            if (next == '\n' || (previous == '\r' && next != '\n'))
                throw new IOException("Invalid line ending");
            bytes.write(next);
            previous = next;
        }
    }
    private void handle(Socket client) {
        Socket remote = null;
        boolean committed = false;
        boolean dialAttempted = false;
        CancellableClient cancellable = client instanceof CancellableClient ? (CancellableClient)client : null;
        AtomicReference<Socket> destinationRef = new AtomicReference<>();
        if (cancellable != null) cancellable.onCancelled(() -> quietClose(destinationRef.get()));
        try {
            client.setSoTimeout(15000);
            // Header parsing reads bytes individually. Buffer once and keep the
            // same stream for upload, including any prefetched CONNECT/TLS bytes.
            InputStream input = new BufferedInputStream(client.getInputStream(), 16384);
            int[] budget = {32768};
            String[] request = line(input, budget).split(" ", -1);
            if (request.length != 3 || !request[0].matches("[A-Z]+") ||
                    !(request[2].equals("HTTP/1.1") || request[2].equals("HTTP/1.0")))
                throw new IOException("Invalid request line");
            List<String[]> headers = new ArrayList<>();
            Set<String> connectionHeaders = new HashSet<>(Arrays.asList(
                    "proxy-authorization", "proxy-connection", "connection", "host", "keep-alive", "upgrade"));
            int lengths = 0;
            boolean transferEncoding = false;
            for (;;) {
                String header = line(input, budget);
                if (header.isEmpty()) break;
                int colon = header.indexOf(':');
                if (colon <= 0 || !header.substring(0, colon).matches("[!#$%&'*+.^_`|~0-9A-Za-z-]+"))
                    throw new IOException("Invalid header");
                String name = header.substring(0, colon);
                String value = header.substring(colon + 1).trim();
                if (value.chars().anyMatch(c -> c < 32 && c != 9 || c == 127))
                    throw new IOException("Invalid header value");
                if (name.equalsIgnoreCase("Content-Length")) {
                    if (!value.matches("[0-9]+") || ++lengths > 1) throw new IOException("Invalid length");
                }
                if (name.equalsIgnoreCase("Transfer-Encoding")) {
                    if (transferEncoding || !value.equalsIgnoreCase("chunked"))
                        throw new IOException("Invalid transfer encoding");
                    transferEncoding = true;
                }
                if (name.equalsIgnoreCase("Connection")) {
                    for (String token : value.split(",")) {
                        String lower = token.trim().toLowerCase(Locale.ROOT);
                        if (lower.equals("content-length") || lower.equals("transfer-encoding"))
                            throw new IOException("Invalid connection header");
                        connectionHeaders.add(lower);
                    }
                }
                headers.add(new String[]{name, value});
            }
            if (lengths != 0 && transferEncoding) throw new IOException("Ambiguous framing");
            boolean tunnel = request[0].equals("CONNECT");
            URI uri = new URI(tunnel ? "http://" + request[1] : request[1]);
            String host = uri.getHost();
            if (host == null || uri.getUserInfo() != null || uri.getFragment() != null ||
                    !"http".equalsIgnoreCase(uri.getScheme())) throw new IOException("Invalid destination");
            int port = uri.getPort();
            if (tunnel && (port < 1 || !uri.getRawPath().isEmpty() || uri.getRawQuery() != null))
                throw new IOException("CONNECT requires host:port");
            if (port == -1) port = 80;
            if (port < 1 || port > 65535) throw new IOException("Invalid destination port");
            if (tunnel && host.equalsIgnoreCase("udp-relay.usbcelllink.invalid") && port == 1 && udpHandler != null) {
                committed = true;
                client.setSoTimeout(0);
                udpHandler.handle(client, input);
                return;
            }
            dialAttempted = true;
            BooleanSupplier cancelled = () -> !running || (cancellable != null && cancellable.isCancelled());
            if (cancelled.getAsBoolean()) throw new IOException("Relay stopped");
            remote = cancellableDialer == null ? dialer.connect(host, port) : cancellableDialer.connect(host, port, cancelled);
            sockets.add(remote);
            destinationRef.set(remote);
            if (cancelled.getAsBoolean()) throw new IOException("Relay stopped");
            remote.setTcpNoDelay(true);
            remote.setSoTimeout(0);
            OutputStream remoteOut = remote.getOutputStream();
            if (tunnel) {
                // Once any success bytes are written, another HTTP response
                // would corrupt the opaque tunnel, even if the write fails.
                committed = true;
                client.getOutputStream().write("HTTP/1.1 200 Connection Established\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
            } else {
                String path = uri.getRawPath();
                if (path == null || path.isEmpty()) path = "/";
                if (uri.getRawQuery() != null) path += "?" + uri.getRawQuery();
                StringBuilder wire = new StringBuilder(request[0] + " " + path + " HTTP/1.1\r\n");
                wire.append("Host: ").append(uri.getRawAuthority()).append("\r\n");
                for (String[] header : headers) {
                    if (!connectionHeaders.contains(header[0].toLowerCase(Locale.ROOT)))
                        wire.append(header[0]).append(": ").append(header[1]).append("\r\n");
                }
                wire.append("Connection: close\r\n\r\n");
                remoteOut.write(wire.toString().getBytes(StandardCharsets.ISO_8859_1));
                remoteOut.flush();
            }
            committed = true;
            client.setSoTimeout(0);
            final Socket destination = remote;
            Future<?> upload = workers.submit(() -> {
                try {
                    copy(input, destination.getOutputStream());
                    destination.shutdownOutput();
                } catch (IOException ignored) { quietClose(destination); }
            });
            try {
                copy(remote.getInputStream(), client.getOutputStream());
            } finally {
                quietClose(client);
                quietClose(remote);
                upload.cancel(true);
            }
        } catch (Exception ex) {
            if (!committed) {
                try {
                    String category = errorCategory(ex, dialAttempted, running);
                    byte[] body = ("USB Cell Link " + category + ": " + errorAction(category) + "\n").getBytes(StandardCharsets.US_ASCII);
                    client.getOutputStream().write(("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nCache-Control: no-store\r\nX-USB-Cell-Link-Error: " + category + "\r\nContent-Type: text/plain; charset=us-ascii\r\nContent-Length: " + body.length + "\r\n\r\n").getBytes(StandardCharsets.US_ASCII));
                    client.getOutputStream().write(body);
                } catch (IOException ignored) { }
            }
        } finally {
            quietClose(client);
            quietClose(remote);
            sockets.remove(client);
            if (remote != null) sockets.remove(remote);
        }
    }
    private static String errorCategory(Throwable failure, boolean dialAttempted, boolean running) {
        if (!running) return "STOPPED";
        if (!dialAttempted) return "BAD_REQUEST";
        boolean permission = false, dns = false, timeout = false, noCellular = false, stopped = false;
        Set<Throwable> visited = Collections.newSetFromMap(new IdentityHashMap<Throwable, Boolean>());
        for (Throwable cause = failure; cause != null && visited.size() < 8 && visited.add(cause); cause = cause.getCause()) {
            permission |= cause instanceof SecurityException;
            dns |= cause instanceof UnknownHostException;
            timeout |= cause instanceof SocketTimeoutException;
            // Only fixed messages produced by our network providers are mapped.
            // Exception messages themselves never enter an HTTP response.
            String message = cause.getMessage();
            if (message == null) continue;
            String known = message.trim().toLowerCase(Locale.ROOT);
            noCellular |= known.equals("no cellular connection") || known.equals("no cellular network")
                || known.equals("cellular data is not available yet") || known.equals("cellular network changed");
            dns |= known.equals("no destination address") || known.equals("destination did not resolve");
            stopped |= known.equals("relay stopped");
            if (cause instanceof SocketException || cause instanceof IOException) {
                permission |= known.equals("permission denied") || known.equals("operation not permitted")
                    || known.matches(".*\\b(eacces|eperm)\\b.*");
            }
        }
        if (stopped) return "STOPPED";
        if (permission) return "PERMISSION";
        if (noCellular) return "NO_CELLULAR";
        if (dns) return "DNS";
        if (timeout) return "CONNECT_TIMEOUT";
        return "CONNECT_FAILED";
    }
    private static String errorAction(String category) {
        switch (category) {
            case "BAD_REQUEST": return "The proxy request was incomplete or invalid. Retry it and check the app's proxy settings.";
            case "DNS": return "The phone could not resolve the destination. Check mobile data and try another website.";
            case "PERMISSION": return "The phone denied a network operation. Reconnect the session; if it repeats, report this category.";
            case "CONNECT_TIMEOUT": return "The phone's outbound connection timed out. Check mobile signal and retry.";
            case "NO_CELLULAR": return "The phone has no active cellular route. Turn on mobile data, then reconnect.";
            case "STOPPED": return "The phone relay stopped. Reconnect the session.";
            default: return "The phone could not connect to the destination. Check mobile data and try another website.";
        }
    }
    private static void copy(InputStream input, OutputStream output) throws IOException {
        byte[] buffer = new byte[65536];
        int count;
        while ((count = input.read(buffer)) != -1) {
            // Combine bytes already queued by the socket into one USB write.
            // Never wait for more data: TLS handshakes must be forwarded promptly.
            while (count < buffer.length) {
                int ready = input.available();
                if (ready <= 0) break;
                int extra = input.read(buffer, count, Math.min(ready, buffer.length - count));
                if (extra <= 0) break;
                count += extra;
            }
            output.write(buffer, 0, count);
        }
    }
    private static void quietClose(Socket socket) {
        if (socket != null) try { socket.close(); } catch (IOException ignored) { }
    }
    @Override public void close() {
        running = false;
        if (listener != null) try { listener.close(); } catch (IOException ignored) { }
        for (Socket socket : sockets) quietClose(socket);
        workers.shutdownNow();
    }
}
