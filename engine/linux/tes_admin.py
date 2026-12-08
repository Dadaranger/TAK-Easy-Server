"""TAK Easy Server: user, device and connection-package admin for OpenTAKServer.

Runs inside the WSL environment with OpenTAKServer's own Python, as the
service user. Reads one JSON request on stdin and prints one line:

    TES-JSON {"success": true, ...}

Passwords arrive on stdin, never on the command line.
"""

import io
import json
import os
import re
import secrets
import shutil
import sys
import uuid
import zipfile
from xml.sax.saxutils import escape

SHARE_ROOT = "/var/www/html/opentakserver/tes"
USERNAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
MIN_PASSWORD = 8
MIN_ADMIN_PASSWORD = 12
PROTECTED_USER = "administrator"
PACKAGE_MINUTES = 15
ROLE_PERMISSIONS = {
    "administrator": {"administrator"},
    "user": {"user-read", "user-write"},
}


def reply(**values):
    values.setdefault("success", True)
    sys.stdout.write("TES-JSON " + json.dumps(values, default=str) + "\n")
    sys.stdout.flush()


def fail(message):
    reply(success=False, error=message)
    sys.exit(1)


def check_username(name):
    if not name or not USERNAME_RE.match(name):
        fail("Usernames use letters, numbers, dots, dashes or underscores, up to 64 characters.")


def check_password(password, admin=False):
    needed = MIN_ADMIN_PASSWORD if admin else MIN_PASSWORD
    if not password or len(password) < needed:
        kind = "Administrator passwords" if admin else "Passwords"
        fail(f"{kind} need at least {needed} characters.")
    if password.lower() == "password":
        fail("Choose something other than the default password.")


def ca_fingerprint(app):
    """SHA-256 fingerprint of the server's CA certificate, as AA:BB:..."""
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes
    path = os.path.join(app.config.get("OTS_CA_FOLDER"), "ca.pem")
    with open(path, "rb") as handle:
        cert = x509.load_pem_x509_certificate(handle.read())
    return ":".join(f"{b:02X}" for b in cert.fingerprint(hashes.SHA256()))


def ensure_role(store, name):
    return store.find_or_create_role(name=name, permissions=ROLE_PERMISSIONS.get(name, set()))


def safe_file_name(text):
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", text or "").strip("-.")
    return cleaned or "TAK-Easy-Server"


def build_package(server_name, host, ssl_port, username, truststore, ca_password):
    """ATAK/WinTAK connection data package: server entry, CA truststore,
    and certificate enrollment with the user's name and password."""
    folder = uuid.uuid4().hex
    description = escape(server_name)
    pref = f"""<?xml version='1.0' standalone='yes'?>
<preferences>
  <preference version="1" name="cot_streams">
    <entry key="count" class="class java.lang.Integer">1</entry>
    <entry key="description0" class="class java.lang.String">{description}</entry>
    <entry key="enabled0" class="class java.lang.Boolean">true</entry>
    <entry key="connectString0" class="class java.lang.String">{escape(host)}:{ssl_port}:ssl</entry>
    <entry key="caLocation0" class="class java.lang.String">cert/truststore-root.p12</entry>
    <entry key="caPassword0" class="class java.lang.String">{escape(ca_password)}</entry>
    <entry key="enrollForCertificateWithTrust0" class="class java.lang.Boolean">true</entry>
    <entry key="useAuth0" class="class java.lang.Boolean">true</entry>
    <entry key="username0" class="class java.lang.String">{escape(username)}</entry>
    <entry key="cacheCreds0" class="class java.lang.String">Cache credentials</entry>
  </preference>
  <preference version="1" name="com.atakmap.app_preferences">
    <entry key="displayServerConnectionWidget" class="class java.lang.Boolean">true</entry>
  </preference>
</preferences>
"""
    manifest = f"""<MissionPackageManifest version="2">
  <Configuration>
    <Parameter name="uid" value="{uuid.uuid4()}"/>
    <Parameter name="name" value="{description}"/>
    <Parameter name="onReceiveDelete" value="true"/>
  </Configuration>
  <Contents>
    <Content ignore="false" zipEntry="{folder}/server.pref"/>
    <Content ignore="false" zipEntry="{folder}/truststore-root.p12"/>
  </Contents>
</MissionPackageManifest>
"""
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("MANIFEST/manifest.xml", manifest)
        archive.writestr(f"{folder}/server.pref", pref)
        with open(truststore, "rb") as handle:
            archive.writestr(f"{folder}/truststore-root.p12", handle.read())
    return buffer.getvalue()


def main():
    try:
        request = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        fail("The request was not valid JSON.")
    action = request.get("action")

    # Keep OpenTAKServer's console logging out of our one-line reply.
    real_stdout = sys.stdout
    sys.stdout = sys.stderr
    from flask_security import hash_password
    from opentakserver.app import create_app
    from opentakserver.extensions import db
    app = create_app(cli=True)
    sys.stdout = real_stdout

    with app.app_context():
        store = app.security.datastore
        from opentakserver.models.user import User

        if action == "users":
            users = db.session.query(User).order_by(User.username).all()
            reply(users=[{
                "username": u.username,
                "admin": any(r.name == "administrator" for r in u.roles),
                "active": bool(u.active),
                "devices": len(u.euds or []),
            } for u in users])

        elif action == "add-user":
            name = request.get("username", "").strip()
            password = request.get("password", "")
            check_username(name)
            check_password(password, admin=bool(request.get("admin")))
            if store.find_user(username=name):
                fail(f"A user called {name} already exists.")
            roles = ["administrator"] if request.get("admin") else ["user"]
            for role in roles:
                ensure_role(store, role)
            store.create_user(username=name, password=hash_password(password), roles=roles)
            db.session.commit()
            reply(username=name)

        elif action == "set-password":
            name = request.get("username", "").strip()
            password = request.get("password", "")
            user = store.find_user(username=name)
            if not user:
                fail(f"There is no user called {name}.")
            check_password(password, admin=any(r.name == "administrator" for r in user.roles))
            user.password = hash_password(password)
            db.session.commit()
            reply(username=name)

        elif action == "delete-user":
            name = request.get("username", "").strip()
            if name == PROTECTED_USER:
                fail("The administrator account cannot be removed.")
            user = store.find_user(username=name)
            if not user:
                fail(f"There is no user called {name}.")
            # Same order as OpenTAKServer's own delete: group links first.
            import sqlalchemy
            from opentakserver.models.GroupUser import GroupUser
            db.session.execute(sqlalchemy.delete(GroupUser).where(GroupUser.user_id == user.id))
            store.delete_user(user)
            db.session.commit()
            reply(username=name)

        elif action == "ensure-admin":
            # Create the administrator with a random password before the
            # server's first start, so the well-known default password never
            # exists (security review F3). The person sets their own in the app.
            ensure_role(store, "administrator")
            ensure_role(store, "user")
            if store.find_user(username=PROTECTED_USER):
                reply(created=False)
            else:
                store.create_user(username=PROTECTED_USER,
                                  password=hash_password(secrets.token_urlsafe(32)),
                                  roles=["administrator"])
                db.session.commit()
                reply(created=True)

        elif action == "ca-info":
            reply(fingerprint=ca_fingerprint(app))

        elif action == "devices":
            from opentakserver.models.EUD import EUD
            devices = db.session.query(EUD).order_by(EUD.last_event_time.desc().nullslast()).all()
            reply(devices=[{
                "callsign": d.callsign,
                "uid": d.uid,
                "platform": d.platform,
                "device": d.device,
                "version": d.version,
                "user": d.user.username if d.user else None,
                "lastSeen": d.last_event_time.isoformat() + "Z" if d.last_event_time else None,
                "lastStatus": d.last_status,
            } for d in devices])

        elif action == "package":
            name = request.get("username", "").strip()
            host = request.get("host", "").strip()
            server_name = request.get("serverName") or "TAK Easy Server"
            if not store.find_user(username=name):
                fail(f"There is no user called {name}.")
            if not re.match(r"^[A-Za-z0-9.-]+$", host):
                fail("The server address is not valid.")
            truststore = os.path.join(app.config.get("OTS_CA_FOLDER"), "truststore-root.p12")
            if not os.path.exists(truststore):
                fail("The server's certificate authority is missing. Repair the installation.")
            data = build_package(server_name, host, app.config.get("OTS_SSL_STREAMING_PORT"),
                                 name, truststore, app.config.get("OTS_CA_PASSWORD"))
            token = secrets.token_urlsafe(18)
            file_name = f"{safe_file_name(server_name)}-{safe_file_name(name)}.zip"
            folder = os.path.join(SHARE_ROOT, token)
            os.makedirs(folder, mode=0o755, exist_ok=True)
            with open(os.path.join(folder, file_name), "wb") as handle:
                handle.write(data)
            copy_to = request.get("copyTo")
            if copy_to:
                os.makedirs(copy_to, exist_ok=True)
                shutil.copyfile(os.path.join(folder, file_name), os.path.join(copy_to, file_name))
            reply(urlPath=f"/tes/{token}/{file_name}", fileName=file_name, token=token,
                  sslPort=app.config.get("OTS_SSL_STREAMING_PORT"),
                  caFingerprint=ca_fingerprint(app), expiresMinutes=PACKAGE_MINUTES)

        elif action == "clear-packages":
            removed = 0
            if os.path.isdir(SHARE_ROOT):
                for entry in os.listdir(SHARE_ROOT):
                    shutil.rmtree(os.path.join(SHARE_ROOT, entry), ignore_errors=True)
                    removed += 1
            reply(removed=removed)

        else:
            fail(f"Unknown action: {action}")


if __name__ == "__main__":
    main()
