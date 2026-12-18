import pathlib,socket,struct,subprocess,threading,time
ROOT=pathlib.Path(__file__).resolve().parents[2]
proxy=socket.socket();proxy.bind(('127.0.0.1',0));proxy.listen();done=False
def exact(s,n):
 b=b''
 while len(b)<n:
  c=s.recv(n-len(b))
  if not c:raise EOFError()
  b+=c
 return b
def endpoint(c):
 try:
  head=b''
  while not head.endswith(b'\r\n\r\n'):head+=exact(c,1)
  c.sendall(b'HTTP/1.1 200 OK\r\n\r\n')
  while True:
   size=exact(c,2);body=exact(c,struct.unpack('!H',size)[0]);c.sendall(size+body)
 except (OSError,EOFError):pass
 finally:c.close()
def accept():
 while not done:
  try:c,_=proxy.accept();threading.Thread(target=endpoint,args=(c,),daemon=True).start()
  except OSError:return
threading.Thread(target=accept,daemon=True).start()
p=subprocess.Popen(['powershell.exe','-NoProfile','-ExecutionPolicy','Bypass','-File',str(ROOT/'temporary/tests/udp_idle.ps1'),'-RelayPort',str(proxy.getsockname()[1])],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
controls=[]
def stats():
 p.stdin.write('state\n');p.stdin.flush();return {k:int(v) for k,v in (x.split('=') for x in p.stdout.readline().strip().split(';'))}
def wait(condition):
 end=time.monotonic()+8
 while not condition():
  assert time.monotonic()<end,'State did not converge'
  time.sleep(.05)
def assoc():
 c=socket.create_connection(('127.0.0.1',port),timeout=5);controls.append(c);c.sendall(b'\x05\x01\0');assert exact(c,2)==b'\x05\0';c.sendall(b'\x05\x03\0\x01\0\0\0\0\0\0');r=exact(c,10);return c,r[1],struct.unpack('!H',r[-2:])[0]
packet=b'\0\0\0\x01'+socket.inet_aton('127.0.0.1')+struct.pack('!H',443)+b'QUIC-like payload'
try:
 port=int(p.stdout.readline())
 for i in range(32):assert assoc()[1]==0
 assert assoc()[1]!=0 and stats()['UDPRejected']==1
 wait(lambda:stats()['UDPActive']==0)
 assert stats()['UDPIdleReaped']==32
 c,result,bound=assoc();assert result==0
 u=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);u.bind(('127.0.0.1',0));u.settimeout(2)
 for i in range(20):
  u.sendto(packet,('127.0.0.1',bound));assert u.recvfrom(65535)[0]==packet;time.sleep(.12)
 assert stats()['UDPActive']==1,'Progressing association expired'
 before=stats();other=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);other.bind(('127.0.0.1',0))
 end=time.monotonic()+2.3
 while time.monotonic()<end:
  other.sendto(packet,('127.0.0.1',bound));u.sendto(b'bad packet',('127.0.0.1',bound));time.sleep(.1)
 wait(lambda:stats()['UDPActive']==0)
 after=stats();assert after['UDPPacketsSent']==before['UDPPacketsSent'] and after['UDPPacketsReceived']==before['UDPPacketsReceived']
 assert after['UDPIdleReaped']==33
 u.close();other.close();assert assoc()[1]==0
 print('PASS 32-slot rejection counter; idle slots reclaimed; new association admitted; active packets preserved; foreign/malformed traffic does not keep alive')
finally:
 done=True;proxy.close()
 for c in controls:c.close()
 try:p.stdin.write('stop\n');p.stdin.flush();p.wait(timeout=10)
 except Exception:p.kill()
