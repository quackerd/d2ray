import hashlib
import socket
import ssl
import sys

host = sys.argv[1]
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE


def fetch(address):
    sock = socket.create_connection(address, timeout=30)
    try:
        tls = ctx.wrap_socket(sock, server_hostname=host)
        try:
            return tls.getpeercert(binary_form=True)
        finally:
            tls.close()
    finally:
        sock.close()


target_der = fetch((host, 443))
presented_der = fetch(("127.0.0.1", 8443))
if presented_der != target_der:
    raise SystemExit(
        "FAIL: REALITY did not present the target certificate "
        f"(got {hashlib.sha256(presented_der).hexdigest()}, "
        f"expected {hashlib.sha256(target_der).hexdigest()})"
    )
