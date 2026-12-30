import socket, struct, sys

proxy_host, proxy_port, dest_host, dest_port, timeout = (
    sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4]), float(sys.argv[5])
)

def recv_exact(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError("unexpected EOF")
        data += chunk
    return data

sock = socket.create_connection((proxy_host, proxy_port), timeout)
sock.settimeout(timeout)
try:
    sock.sendall(b"\x05\x01\x00")
    if recv_exact(sock, 2) != b"\x05\x00":
        raise RuntimeError("SOCKS5 auth negotiation failed")
    try:
        addr = socket.inet_aton(dest_host)
        atyp = b"\x01"
    except OSError:
        try:
            addr = socket.inet_pton(socket.AF_INET6, dest_host)
            atyp = b"\x04"
        except OSError:
            encoded = dest_host.encode()
            addr = bytes([len(encoded)]) + encoded
            atyp = b"\x03"
    sock.sendall(b"\x05\x01\x00" + atyp + addr + struct.pack("!H", dest_port))
    head = recv_exact(sock, 4)
    if head[1] != 0:
        raise RuntimeError("SOCKS5 connect failed: %d" % head[1])
    if head[3] == 1:
        recv_exact(sock, 4)
    elif head[3] == 3:
        n = recv_exact(sock, 1)[0]
        recv_exact(sock, n)
    elif head[3] == 4:
        recv_exact(sock, 16)
    recv_exact(sock, 2)
    sock.sendall(
        ("GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n" % dest_host).encode()
    )
    data = b""
    while True:
        chunk = sock.recv(4096)
        if not chunk:
            break
        data += chunk
    sys.stdout.buffer.write(data)
finally:
    sock.close()
