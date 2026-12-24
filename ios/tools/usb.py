"""把标准输入输出接到 iPhone 上的端口（经苹果的 USB 服务），用作 ssh 的 ProxyCommand：python usb.py 22"""
import os, plistlib, socket, struct, sys, threading

def recv(s, n):
    b = b''
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c: raise EOFError('连接已断开')
        b += c
    return b

def ask(s, msg):
    p = plistlib.dumps(dict(msg, ClientVersionString='aicoc', ProgName='aicoc', kLibUSBMuxVersion=3))
    s.sendall(struct.pack('<IIII', 16 + len(p), 1, 8, 1) + p)
    return plistlib.loads(recv(s, struct.unpack('<IIII', recv(s, 16))[0] - 16))

def connect(port):
    s = socket.create_connection(('127.0.0.1', 27015), 5)
    found = [d for d in ask(s, {'MessageType': 'ListDevices'})['DeviceList'] if d['Properties'].get('ConnectionType') == 'USB']
    if not found: sys.exit('没有找到用 USB 连接的 iPhone')
    s.close(); s = socket.create_connection(('127.0.0.1', 27015), 5)
    r = ask(s, {'MessageType': 'Connect', 'DeviceID': found[0]['DeviceID'], 'PortNumber': socket.htons(port)})
    if r.get('Number'): sys.exit('手机没有打开端口 %d' % port)
    s.settimeout(None)
    return s

if __name__ == '__main__':
    s = connect(int(sys.argv[1]))
    def up():
        while True:
            b = os.read(0, 65536)
            if not b: break
            s.sendall(b)
        s.shutdown(socket.SHUT_WR)
    if os.name == 'nt':
        import msvcrt; msvcrt.setmode(0, os.O_BINARY); msvcrt.setmode(1, os.O_BINARY)
    threading.Thread(target=up, daemon=True).start()
    while True:
        b = s.recv(65536)
        if not b: os._exit(0)
        while b: b = b[os.write(1, b):]
