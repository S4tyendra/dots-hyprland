#!/usr/bin/env python3
"""Test an IMAP login. argv[1]: account JSON. Password: stdin if non-empty, else Secret Service.
Prints one line: "ok <unread> <total>" or "error <message>"."""
import imaplib, json, ssl, subprocess, sys

def main():
    acc = json.loads(sys.argv[1])
    pw = sys.stdin.read().rstrip("\n") if not sys.stdin.isatty() else ""
    if not pw:
        pw = acc.get("password") or ""
    if not pw:
        r = subprocess.run(["secret-tool", "lookup", "application", "ii-mail", "account", acc["user"]],
                           capture_output=True, text=True, timeout=10)
        pw = r.stdout.rstrip("\n")
    if not pw:
        print("error No password (keyring locked or not stored)"); return
    host, port = acc["host"], int(acc.get("port") or 993)
    try:
        if acc.get("tls", "ssl") == "starttls" or port == 143:
            M = imaplib.IMAP4(host, port, timeout=15); M.starttls(ssl.create_default_context())
        else:
            M = imaplib.IMAP4_SSL(host, port, ssl_context=ssl.create_default_context(), timeout=15)
        M.login(acc["user"], pw)
        typ, data = M.status(acc.get("folder") or "INBOX", "(MESSAGES UNSEEN)")
        txt = data[0].decode()
        import re
        tot = re.search(r"MESSAGES (\d+)", txt); un = re.search(r"UNSEEN (\d+)", txt)
        print(f"ok {un.group(1) if un else 0} {tot.group(1) if tot else 0}")
        M.logout()
    except Exception as e:
        msg = e.args[0] if e.args else str(e)
        if isinstance(msg, bytes): msg = msg.decode(errors="replace")
        print(f"error {msg}")

main()
