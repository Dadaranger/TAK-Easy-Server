"""End-to-end test: behave like two TAK devices.

Does what ATAK does with a TAK Easy Server connection package:
  1. download the package from http://HOST:8080/tes/... (the QR code link)
  2. read the server entry and CA truststore from it
  3. enroll for a client certificate on port 8446 with username and password
  4. connect to port 8089 with mutual TLS, trusting only the package's CA
  5. send position reports and check each device sees the other

Then checks that the server refuses what it should. Run with OpenTAKServer's
Python (it has `cryptography`). Prints one line per check and exits non-zero
on any failure.

Usage:
  tak_device_test.py devices HOST URL_A USER_A PASS_A URL_B USER_B PASS_B STATE_DIR
  tak_device_test.py removed HOST STATE_DIR USER   (after USER was removed)
"""

import base64
import io
import json
import os
import socket
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
import re
import zipfile
from datetime import datetime, timedelta, timezone

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

FAILURES = []


def check(name, ok, detail=""):
    print(f"{'PASS' if ok else 'FAIL'}  {name}{(': ' + detail) if detail else ''}", flush=True)
    if not ok:
        FAILURES.append(name)


# ---------------------------------------------------------------------------
# Connection package (what the QR code delivers)

def read_package(url):
    with urllib.request.urlopen(url, timeout=15) as response:
        data = response.read()
    archive = zipfile.ZipFile(io.BytesIO(data))
    names = archive.namelist()
    pref_name = next(n for n in names if n.endswith(".pref"))
    store_name = next(n for n in names if n.endswith(".p12"))
    pref = archive.read(pref_name).decode()
    entry = lambda key: re.search(rf'key="{key}"[^>]*>([^<]*)<', pref).group(1)
    host, port, proto = entry("connectString0").split(":")
    store = pkcs12.load_pkcs12(archive.read(store_name), entry("caPassword0").encode())
    cas = [c.certificate for c in store.additional_certs]
    if store.cert:
        cas.append(store.cert.certificate)
    return {"host": host, "port": int(port), "proto": proto, "username": entry("username0"),
            "enroll": entry("enrollForCertificateWithTrust0"), "cas": cas}


def ca_context(cas, client_cert=None, client_key=None):
    """TLS context that trusts only the package's CA, like ATAK's truststore."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False  # devices connect by IP address
    context.verify_mode = ssl.CERT_REQUIRED
    context.load_verify_locations(cadata="".join(c.public_bytes(serialization.Encoding.PEM).decode() for c in cas))
    if client_cert:
        context.load_cert_chain(client_cert, client_key)
    return context


# ---------------------------------------------------------------------------
# Certificate enrollment (port 8446)

def enroll(host, cas, username, password, common_name=None):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    csr = (x509.CertificateSigningRequestBuilder()
           .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, common_name or username)]))
           .sign(key, hashes.SHA256()))
    body = csr.public_bytes(serialization.Encoding.PEM).decode()
    body = body.replace("-----BEGIN CERTIFICATE REQUEST-----\n", "").replace("-----END CERTIFICATE REQUEST-----\n", "")
    uid = f"ANDROID-{uuid.uuid4().hex[:16]}"
    request = urllib.request.Request(
        f"https://{host}:8446/Marti/api/tls/signClient/v2?clientUid={uid}&version=5.4",
        data=body.encode(), method="POST",
        headers={"Authorization": "Basic " + base64.b64encode(f"{username}:{password}".encode()).decode(),
                 "Accept": "application/json", "Content-Type": "text/plain"})
    try:
        with urllib.request.urlopen(request, context=ca_context(cas), timeout=20) as response:
            reply = json.loads(response.read())
            status = response.status
    except urllib.error.HTTPError as error:
        return error.code, None, None
    pem = "-----BEGIN CERTIFICATE-----\n" + reply["signedCert"].strip() + "\n-----END CERTIFICATE-----\n"
    key_pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption()).decode()
    return status, pem, key_pem


# ---------------------------------------------------------------------------
# Streaming connection (port 8089)

def cot(uid, callsign, lat, lon):
    now = datetime.now(timezone.utc)
    fmt = lambda t: t.strftime("%Y-%m-%dT%H:%M:%S.%fZ")
    return (f'<?xml version="1.0" encoding="UTF-8"?><event version="2.0" uid="{uid}" type="a-f-G-U-C" how="m-g" '
            f'time="{fmt(now)}" start="{fmt(now)}" stale="{fmt(now + timedelta(minutes=5))}">'
            f'<point lat="{lat}" lon="{lon}" hae="10" ce="9.9" le="9.9"/><detail>'
            f'<contact callsign="{callsign}" endpoint="*:-1:stcp"/>'
            f'<takv device="TES-E2E" platform="ATAK-CIV" os="34" version="5.4.0"/>'
            f'<__group name="Cyan" role="Team Member"/></detail></event>').encode()


class Device:
    def __init__(self, host, cas, cert_file, key_file, callsign):
        self.uid = f"ANDROID-{uuid.uuid4().hex[:16]}"
        self.callsign = callsign
        raw = socket.create_connection((host, 8089), timeout=10)
        self.sock = ca_context(cas, cert_file, key_file).wrap_socket(raw)
        self.received = b""
        self.closed = False
        self.lock = threading.Lock()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        self.sock.settimeout(1)
        while not self.closed:
            try:
                data = self.sock.recv(65536)
                if not data:
                    self.closed = True
                    break
                with self.lock:
                    self.received += data
            except socket.timeout:
                continue
            except OSError:
                self.closed = True
                break

    def send_position(self, lat=25.0330, lon=121.5654):
        try:
            self.sock.sendall(cot(self.uid, self.callsign, lat, lon))
            return True
        except OSError:
            self.closed = True
            return False

    def saw(self, uid):
        with self.lock:
            return uid.encode() in self.received

    def close(self):
        self.closed = True
        try:
            self.sock.close()
        except OSError:
            pass


def exchange(a, b, seconds=30):
    """Both send positions every 2 s; returns (a_saw_b, b_saw_a)."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        a.send_position()
        b.send_position(25.0478, 121.5170)
        if a.saw(b.uid) and b.saw(a.uid):
            break
        time.sleep(2)
    return a.saw(b.uid), b.saw(a.uid)


def tls_refused(host, port, context):
    """True when the server refuses or drops a TLS connection with this context."""
    try:
        raw = socket.create_connection((host, port), timeout=10)
        tls = context.wrap_socket(raw)
        tls.settimeout(5)
        tls.sendall(cot("ANDROID-intruder", "INTRUDER", 0, 0))
        data = tls.recv(1)  # TLS 1.3 reports a missing client cert only on first read
        tls.close()
        return data == b""
    except (ssl.SSLError, ConnectionError, OSError):
        return True


def self_signed_identity(directory, name):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, name)])
    cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(datetime.now(timezone.utc))
            .not_valid_after(datetime.now(timezone.utc) + timedelta(days=1)).sign(key, hashes.SHA256()))
    cert_file, key_file = os.path.join(directory, f"{name}.pem"), os.path.join(directory, f"{name}.key")
    with open(cert_file, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    with open(key_file, "wb") as f:
        f.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    return cert_file, key_file


def save(directory, name, text):
    path = os.path.join(directory, name)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, 0o600)
    return path


# ---------------------------------------------------------------------------

def run_devices(host, url_a, user_a, pass_a, url_b, user_b, pass_b, state):
    os.makedirs(state, exist_ok=True)
    pkg_a, pkg_b = read_package(url_a), read_package(url_b)
    check("package names the secure port", pkg_a["port"] == 8089 and pkg_a["proto"] == "ssl", f"{pkg_a['port']}:{pkg_a['proto']}")
    check("package asks the device to enroll", pkg_a["enroll"] == "true")
    check("package carries the username", pkg_a["username"] == user_a)
    cas = pkg_a["cas"]
    check("package truststore holds the server CA", len(cas) >= 1)

    # Wrong password and a certificate for someone else are refused.
    status, _, _ = enroll(host, cas, user_a, pass_a + "-wrong")
    check("enrollment refuses a wrong password", status == 401, f"HTTP {status}")
    status, _, _ = enroll(host, cas, user_a, pass_a, common_name=user_b)
    check("enrollment refuses a certificate in another user's name", status in (400, 401, 403), f"HTTP {status}")

    identities = {}
    for user, password, pkg in ((user_a, pass_a, pkg_a), (user_b, pass_b, pkg_b)):
        status, cert, key = enroll(host, pkg["cas"], user, password)
        check(f"{user} enrolls with username and password", status == 200 and cert is not None, f"HTTP {status}")
        if cert:
            identities[user] = (save(state, f"{user}.pem", cert), save(state, f"{user}.key", key))
            issued = x509.load_pem_x509_certificate(cert.encode())
            cn = issued.subject.get_attributes_for_oid(NameOID.COMMON_NAME)[0].value
            check(f"{user}'s certificate is issued in their name", cn == user, cn)
    if len(identities) < 2:
        return
    with open(os.path.join(state, "cas.pem"), "w") as f:
        f.write("".join(c.public_bytes(serialization.Encoding.PEM).decode() for c in cas))

    a = Device(host, cas, *identities[user_a], "ALPHA-1")
    b = Device(host, cas, *identities[user_b], "BRAVO-2")
    a_saw_b, b_saw_a = exchange(a, b)
    check(f"{user_a}'s device sees {user_b}'s position", a_saw_b)
    check(f"{user_b}'s device sees {user_a}'s position", b_saw_a)
    with open(os.path.join(state, "listener.json"), "w") as f:
        json.dump({"user": user_b}, f)
    a.close()
    b.close()

    # Devices without a certificate from this server are refused.
    check("8089 refuses a device with no certificate", tls_refused(host, 8089, ca_context(cas)))
    foreign = self_signed_identity(state, "intruder")
    check("8089 refuses a certificate this server did not issue", tls_refused(host, 8089, ca_context(cas, *foreign)))


def run_removed(host, state, removed_user):
    """After removed_user was deleted: their old certificate must no longer get data."""
    with open(os.path.join(state, "cas.pem")) as f:
        cas = x509.load_pem_x509_certificates(f.read().encode())
    listener = json.load(open(os.path.join(state, "listener.json")))["user"]
    old = (os.path.join(state, f"{removed_user}.pem"), os.path.join(state, f"{removed_user}.key"))
    active = (os.path.join(state, f"{listener}.pem"), os.path.join(state, f"{listener}.key"))
    try:
        gone = Device(host, cas, *old, "REMOVED")
    except (ssl.SSLError, OSError) as error:
        check("a removed person's certificate is refused", True, str(error))
        return
    stay = Device(host, cas, *active, "STAYING")
    gone_saw, stay_saw = exchange(gone, stay, seconds=20)
    check("a removed person's device no longer receives the team's positions", not gone_saw)
    check("a removed person's device can no longer post positions to the team", not stay_saw)
    gone.close()
    stay.close()


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "devices":
        run_devices(*sys.argv[2:10])
    elif mode == "removed":
        run_removed(*sys.argv[2:5])
    else:
        sys.exit(__doc__)
    print(f"\n{len(FAILURES)} failed" if FAILURES else "\nAll checks passed")
    sys.exit(1 if FAILURES else 0)
