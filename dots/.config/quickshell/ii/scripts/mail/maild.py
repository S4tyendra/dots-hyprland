#!/usr/bin/env python3
"""
IMAP mail daemon for the ii sidebar.

- Reads accounts JSON from argv[1] (list of {id, name, host, port, user, folder, password?})
- Passwords come from the Secret Service (KeePassXC) unless inlined:
      secret-tool store --label="Mail: USER" application ii-mail account USER
- Two connections per account: a watcher sitting in IMAP IDLE (push), and a worker
  that fetches and runs commands. No polling.
- New unseen mail is checked for one-time codes; codes are copied with wl-copy.

stdout: one JSON object per line
  {"type":"status","account":ID,"state":"connecting|ready|locked|error","error":str}
  {"type":"messages","account":ID,"unread":N,"items":[...]}
  {"type":"body","account":ID,"uid":UID,"text":str,"otp":str|null}
  {"type":"otp","account":ID,"uid":UID,"code":str,"from":str,"subject":str}
stdin: one JSON command per line
  {"cmd":"seen"|"unseen"|"delete"|"archive"|"body"|"refresh"|"markAllRead", "account":ID, "uid":UID}
  {"cmd":"config", "otpAutoCopy":bool, "notify":bool}
"""
import email
import email.header
import email.policy
import email.utils
import html
import imaplib
import json
import re
import socket
import ssl
import subprocess
import sys
import threading
import time

FETCH_COUNT = 40
IDLE_SECONDS = 5 * 60  # re-issue IDLE often: detects dead links (suspend, wifi switch) within minutes
NET_ERRORS = (OSError, EOFError, imaplib.IMAP4.abort)  # socket/TLS/DNS/connection-drop failures
OPTS = {"otpAutoCopy": True, "notify": True}
_out_lock = threading.Lock()


def emit(obj):
    with _out_lock:
        sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def log(*a):
    print("[maild]", *a, file=sys.stderr, flush=True)


def decode_header(value):
    if not value:
        return ""
    try:
        return str(email.header.make_header(email.header.decode_header(value))).strip()
    except Exception:
        return value.strip()


def html_to_text(s):
    s = re.sub(r"(?is)<(script|style|head)[^>]*>.*?</\1>", " ", s)
    s = re.sub(r"(?i)<br\s*/?>|</p>|</div>|</tr>|</h\d>|</li>", "\n", s)
    s = re.sub(r"(?s)<[^>]+>", " ", s)
    s = html.unescape(s)
    s = re.sub(r"[ \t ​‌]+", " ", s)
    s = re.sub(r"\n\s*\n+", "\n\n", s)
    return s.strip()


def message_text(msg):
    plain, htm = None, None
    for part in msg.walk() if msg.is_multipart() else [msg]:
        if part.get_content_maintype() == "multipart" or part.get_filename():
            continue
        ctype = part.get_content_type()
        try:
            payload = part.get_content()
        except Exception:
            raw = part.get_payload(decode=True) or b""
            payload = raw.decode(part.get_content_charset() or "utf-8", "replace")
        if not isinstance(payload, str):
            continue
        if ctype == "text/plain" and plain is None:
            plain = payload
        elif ctype == "text/html" and htm is None:
            htm = payload
    if plain and plain.strip():
        return plain.strip()
    if htm:
        return html_to_text(htm)
    return ""


OTP_KEYWORDS = re.compile(
    r"\b(otp|one[\s-]?time[\s-]?(?:pass(?:word|code)?|code|pin)|passcode|"
    r"(?:verification|security|login|log[\s-]?in|sign[\s-]?in|access|confirmation|authentication|auth|2fa|mfa|activation)\s+(?:code|pin)|"
    r"code\s*(?:is|:)|pin\s*(?:is|:)|is your [\w\s.-]{0,40}?code)\b",
    re.I,
)
OTP_CANDIDATE = re.compile(r"(?<![\w-])(\d{3}[ -]\d{3}|\d{4,8})(?![\w-])")
OTP_BLOCKERS = re.compile(
    r"(ticket|order|ref(?:erence)?|a/?c|account|acct|card|ending|invoice|txn|transaction id|no\.?|number|#|id|"
    r"inr|rs\.?|₹|\$|usd|call|phone|tel|mobile|helpline|toll[\s-]?free|\+\d*)\s*[:.#-]?\s*$",
    re.I,
)


def find_otp(subject, text):
    blob = f"{subject}\n{re.sub(r'[ \t ]+', ' ', text)}"
    kws = [(m.start(), m.end()) for m in OTP_KEYWORDS.finditer(blob)]
    if not kws:
        return None
    best, best_score = None, 10**9
    for m in OTP_CANDIDATE.finditer(blob):
        code = re.sub(r"[ -]", "", m.group(1))
        before = blob[max(0, m.start() - 24):m.start()]
        after = blob[m.end():m.end() + 3]
        if re.search(r"\d[ .,/:-]?$", before) or re.match(r"^[ .,/:-]?\d", after):
            continue  # part of a longer number / amount / date / phone
        if OTP_BLOCKERS.search(before):
            continue
        if len(code) == 4 and 1900 <= int(code) <= 2100:
            continue  # year
        score = 10**9
        for ks, ke in kws:
            if m.start() >= ke:
                score = min(score, m.start() - ke)            # code after keyword
            elif m.end() <= ks:
                score = min(score, (ks - m.end()) * 1.5)      # code before keyword ("123456 is your code")
        if score <= 80 and score < best_score:
            best, best_score = code, score
    return best


def get_password(acc):
    if acc.get("password"):
        return acc["password"]
    try:
        r = subprocess.run(
            ["secret-tool", "lookup", "application", "ii-mail", "account", acc["user"]],
            capture_output=True, text=True, timeout=60,
        )
        return r.stdout.rstrip("\n") or None
    except Exception as e:
        log("secret-tool failed", e)
        return None


def connect(acc, password):
    ctx = ssl.create_default_context()
    port = int(acc.get("port", 993))
    if port == 143:
        M = imaplib.IMAP4(acc["host"], port, timeout=30)
        M.starttls(ssl_context=ctx)
    else:
        M = imaplib.IMAP4_SSL(acc["host"], port, ssl_context=ctx, timeout=30)
    # TCP keepalive: a silently dropped connection (NAT timeout, suspend) errors out in ~2 min
    try:
        sock = M.sock
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 60)
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 15)
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 4)
    except Exception:
        pass
    M.login(acc["user"], password)
    return M


def is_auth_error(e):
    m = str(e).lower()
    return isinstance(e, imaplib.IMAP4.error) and not isinstance(e, imaplib.IMAP4.abort) and \
        any(k in m for k in ("auth", "login", "credentials", "password"))


def describe(e):
    if isinstance(e, socket.gaierror):
        return "offline", "Can't resolve server (offline?)"
    if isinstance(e, (TimeoutError, socket.timeout)):
        return "offline", "Connection timed out"
    if isinstance(e, ConnectionRefusedError):
        return "error", "Connection refused"
    if isinstance(e, ssl.SSLCertVerificationError):
        return "error", f"TLS certificate error: {e.verify_message}"
    if isinstance(e, NET_ERRORS):
        return "offline", f"Connection lost ({e.__class__.__name__})"
    if is_auth_error(e):
        return "error", "Login failed: wrong username or password"
    return "error", str(e)


def notify(title, body, icon="mail-unread"):
    try:
        subprocess.Popen(["notify-send", "-a", "Mail", "-i", icon, title, body],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass


def copy(text):
    try:
        p = subprocess.Popen(["wl-copy"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        p.communicate(text.encode(), timeout=5)
    except Exception as e:
        log("wl-copy failed", e)


class Account:
    def __init__(self, acc):
        self.acc = acc
        self.id = acc["id"]
        self.folder = acc.get("folder") or "INBOX"
        self.password = None
        self.worker = None
        self.wlock = threading.Lock()
        self.changed = threading.Event()
        self.baseline_uid = None  # UIDs above this are "new since start"
        self.notified = set()
        self.archive_folder = None
        self.trash_folder = None
        self.has_preview = False
        self.wake = threading.Event()      # interrupts retry sleeps (network back / manual refresh)
        self.watcher_conn = None
        self.pending = []                  # commands that failed while offline; replayed on reconnect
        self.plock = threading.Lock()

    # ---------- connection management ----------
    def ensure_password(self):
        while self.password is None:
            self.password = get_password(self.acc)
            if self.password is None:
                emit({"type": "status", "account": self.id, "state": "locked",
                      "error": "Password not found or keyring locked"})
                self.sleep(20)
        return self.password

    def sleep(self, seconds):
        """Interruptible sleep: returns early on reconnect()."""
        self.wake.wait(seconds)
        self.wake.clear()

    def reconnect(self):
        """Drop both connections and retry right away (called when the network comes back)."""
        for M in (self.worker, self.watcher_conn):
            try:
                if M is not None:
                    M.shutdown()
            except Exception:
                pass
        self.worker = None
        self.wake.set()
        self.changed.set()

    def replay_pending(self):
        with self.plock:
            todo, self.pending = self.pending, []
        for cmd in todo:
            try:
                self.command(cmd)
            except NET_ERRORS:
                with self.plock:
                    self.pending.append(cmd)
                raise
            except Exception as e:
                log(f"dropping {cmd.get('cmd')} after reconnect:", e)

    def worker_conn(self):
        if self.worker is not None:
            try:
                self.worker.noop()
                return self.worker
            except Exception:
                self.worker = None
        M = connect(self.acc, self.ensure_password())
        self.has_preview = "PREVIEW" in M.capabilities
        self.find_special_folders(M)
        M.select(self._q(self.folder))
        self.worker = M
        return M

    @staticmethod
    def _q(name):
        return '"' + name.replace("\\", "\\\\").replace('"', '\\"') + '"'

    def find_special_folders(self, M):
        try:
            typ, data = M.list()
            for line in data or []:
                s = line.decode(errors="replace") if isinstance(line, bytes) else str(line)
                m = re.match(r'\((?P<flags>[^)]*)\)\s+(?:"[^"]*"|NIL)\s+(?P<name>.+)$', s)
                if not m:
                    continue
                name = m.group("name").strip().strip('"')
                flags = m.group("flags")
                if "\\Archive" in flags:
                    self.archive_folder = name
                if "\\Trash" in flags:
                    self.trash_folder = name
        except Exception as e:
            log("LIST failed", e)

    # ---------- fetching ----------
    def fetch_list(self):
        with self.wlock:
            M = self.worker_conn()
            typ, data = M.uid("SEARCH", None, "ALL")
            uids = [int(x) for x in (data[0] or b"").split()]
            typ, data = M.uid("SEARCH", None, "UNSEEN")
            unseen = set(int(x) for x in (data[0] or b"").split())
            if self.baseline_uid is None:
                self.baseline_uid = max(uids) if uids else 0
            recent = uids[-FETCH_COUNT:]
            items = []
            if recent:
                parts = "(UID FLAGS INTERNALDATE BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)]" + (" PREVIEW)" if self.has_preview else ")")
                typ, data = M.uid("FETCH", ",".join(map(str, recent)), parts)
                items = self.parse_fetch(data)
            items.sort(key=lambda x: x["uid"], reverse=True)
        emit({"type": "messages", "account": self.id, "unread": len(unseen), "items": items})
        new = [it for it in items if it["uid"] > self.baseline_uid and not it["seen"] and it["uid"] not in self.notified]
        for it in sorted(new, key=lambda x: x["uid"]):
            self.notified.add(it["uid"])
            self.on_new_message(it)
        return items

    def parse_fetch(self, data):
        items = []
        i = 0
        while i < len(data):
            entry = data[i]
            if isinstance(entry, tuple):
                meta = entry[0].decode(errors="replace")
                header = entry[1] or b""
                tail = ""
                # PREVIEW may come as literal after the header literal or inline in the closing part
                j = i + 1
                extra = []
                while j < len(data) and not (isinstance(data[j], tuple) and re.match(rb"^\d+ \(", data[j][0] or b"")):
                    extra.append(data[j])
                    j += 1
                for e in extra:
                    if isinstance(e, tuple):
                        tail += e[0].decode(errors="replace") + (e[1] or b"").decode(errors="replace")
                    elif isinstance(e, bytes):
                        tail += e.decode(errors="replace")
                full = meta + " " + tail
                uid = re.search(r"UID (\d+)", full)
                flags = re.search(r"FLAGS \(([^)]*)\)", full)
                idate = re.search(r'INTERNALDATE "([^"]+)"', full)
                preview = ""
                pm = re.search(r'PREVIEW "((?:[^"\\]|\\.)*)"', full)
                if pm:
                    preview = pm.group(1).replace('\\"', '"').replace("\\\\", "\\")
                elif "PREVIEW {" in meta + tail:
                    # literal preview: the literal content is in a later tuple
                    for e in extra:
                        if isinstance(e, tuple) and b"PREVIEW" in (e[0] or b""):
                            preview = (e[1] or b"").decode(errors="replace")
                hdr = email.message_from_bytes(header, policy=email.policy.compat32)
                name, addr = email.utils.parseaddr(decode_header(hdr.get("From", "")))
                ts = 0
                if idate:
                    try:
                        ts = int(time.mktime(imaplib.Internaldate2tuple(f'INTERNALDATE "{idate.group(1)}"'.encode())))
                    except Exception:
                        ts = 0
                if not ts:
                    try:
                        ts = int(email.utils.parsedate_to_datetime(hdr.get("Date")).timestamp())
                    except Exception:
                        ts = int(time.time())
                if uid:
                    items.append({
                        "uid": int(uid.group(1)),
                        "from": name or addr,
                        "address": addr,
                        "subject": decode_header(hdr.get("Subject", "")) or "(no subject)",
                        "date": ts,
                        "seen": bool(flags and "\\Seen" in flags.group(1)),
                        "flagged": bool(flags and "\\Flagged" in flags.group(1)),
                        "preview": re.sub(r"\s+", " ", preview).strip()[:240],
                    })
                i = j
            else:
                i += 1
        return items

    def fetch_body(self, uid):
        with self.wlock:
            M = self.worker_conn()
            typ, data = M.uid("FETCH", str(uid), "(BODY.PEEK[])")
        raw = next((d[1] for d in data if isinstance(d, tuple)), b"")
        msg = email.message_from_bytes(raw, policy=email.policy.default)
        subject = decode_header(msg.get("Subject", ""))
        text = message_text(msg)
        return subject, text

    def on_new_message(self, it):
        code = None
        try:
            subject, text = self.fetch_body(it["uid"])
            code = find_otp(subject, text)
        except Exception as e:
            log("body fetch failed", e)
        if code:
            emit({"type": "otp", "account": self.id, "uid": it["uid"], "code": code,
                  "from": it["from"], "subject": it["subject"]})
            if OPTS["otpAutoCopy"]:
                copy(code)
                notify(f"Code {code} copied", f"{it['from']} — {it['subject']}", "edit-copy")
            elif OPTS["notify"]:
                notify(f"Code {code}", f"{it['from']} — {it['subject']}")
        elif OPTS["notify"]:
            notify(it["from"], f"{it['subject']}\n{it['preview'][:120]}")

    # ---------- commands ----------
    def command(self, cmd):
        c = cmd.get("cmd")
        uid = str(cmd.get("uid", ""))
        if c == "body":
            subject, text = self.fetch_body(uid)
            emit({"type": "body", "account": self.id, "uid": int(uid), "text": text[:60000],
                  "otp": find_otp(subject, text)})
            return
        with self.wlock:
            M = self.worker_conn()
            if c == "seen":
                M.uid("STORE", uid, "+FLAGS.SILENT", "(\\Seen)")
            elif c == "unseen":
                M.uid("STORE", uid, "-FLAGS.SILENT", "(\\Seen)")
            elif c == "markAllRead":
                typ, data = M.uid("SEARCH", None, "UNSEEN")
                ids = b",".join((data[0] or b"").split())
                if ids:
                    M.uid("STORE", ids.decode(), "+FLAGS.SILENT", "(\\Seen)")
            elif c in ("archive", "delete"):
                target = self.archive_folder if c == "archive" else self.trash_folder
                if target and target != self.folder:
                    if "MOVE" in M.capabilities:
                        M.uid("MOVE", uid, self._q(target))
                    else:
                        M.uid("COPY", uid, self._q(target))
                        M.uid("STORE", uid, "+FLAGS.SILENT", "(\\Deleted)")
                        M.expunge()
                elif c == "delete":
                    M.uid("STORE", uid, "+FLAGS.SILENT", "(\\Deleted)")
                    M.expunge()
        self.changed.set()

    # ---------- threads ----------
    def run_worker(self):
        backoff = 5
        while True:
            try:
                emit({"type": "status", "account": self.id, "state": "connecting"})
                self.fetch_list()
                self.replay_pending()
                emit({"type": "status", "account": self.id, "state": "ready"})
                backoff = 5
                while True:
                    # Wake on IDLE push, or every 10 min as a safety net
                    self.changed.wait(600)
                    self.changed.clear()
                    time.sleep(0.4)  # coalesce bursts of untagged responses
                    self.changed.clear()
                    self.fetch_list()
                    self.replay_pending()
            except Exception as e:
                state, msg = describe(e)
                log(f"worker {self.id}:", repr(e))
                self.worker = None
                if is_auth_error(e):
                    self.password = None  # re-read: it may have been fixed in the keyring
                    backoff = max(backoff, 120)  # don't hammer the server (fail2ban)
                emit({"type": "status", "account": self.id, "state": state,
                      "error": f"{msg} — retrying in {int(backoff)}s"})
                self.sleep(backoff)
                backoff = min(backoff * 2, 300)

    def run_watcher(self):
        backoff = 5
        while True:
            try:
                M = connect(self.acc, self.ensure_password())
                self.watcher_conn = M
                M.select(self._q(self.folder), readonly=True)
                if backoff > 5:
                    self.changed.set()  # we were disconnected: catch up on anything missed
                backoff = 5
                while True:
                    with M.idle(duration=IDLE_SECONDS) as idler:
                        for resp in idler:
                            # EXISTS / EXPUNGE / FETCH (flag changes) all mean "refresh"
                            self.changed.set()
                    M.noop()
            except Exception as e:
                log(f"watcher {self.id}:", repr(e))
                self.watcher_conn = None
                if is_auth_error(e):
                    self.password = None
                    backoff = max(backoff, 120)
                self.sleep(backoff)
                backoff = min(backoff * 2, 300)


def stdin_loop(accounts):
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            cmd = json.loads(line)
        except Exception:
            continue
        if cmd.get("cmd") == "config":
            for k in OPTS:
                if k in cmd:
                    OPTS[k] = bool(cmd[k])
            continue
        targets = [accounts[cmd["account"]]] if cmd.get("account") in accounts else list(accounts.values())
        for a in targets:
            def run(a=a):
                try:
                    if cmd.get("cmd") == "refresh":
                        a.wake.set()
                        a.changed.set()
                    elif cmd.get("cmd") == "reconnect":
                        a.reconnect()
                    else:
                        a.command(cmd)
                except NET_ERRORS as e:
                    if cmd.get("cmd") in ("seen", "unseen", "delete", "archive", "markAllRead"):
                        with a.plock:
                            a.pending.append(cmd)  # replayed once we're back online
                    a.worker = None
                    a.wake.set()
                    emit({"type": "status", "account": a.id, "state": "offline",
                          "error": "Offline — changes will sync when reconnected"})
                except Exception as e:
                    emit({"type": "status", "account": a.id, "state": "error", "error": f"{cmd.get('cmd')}: {e}"})
            threading.Thread(target=run, daemon=True).start()
    sys.exit(0)  # shell closed our stdin


def main():
    global FETCH_COUNT
    cfg = json.loads(sys.argv[1]) if len(sys.argv) > 1 else []
    if len(sys.argv) > 2:
        FETCH_COUNT = int(sys.argv[2])
    socket.setdefaulttimeout(None)
    accounts = {}
    for i, acc in enumerate(cfg):
        acc = dict(acc)
        acc.setdefault("id", acc.get("user") or str(i))
        accounts[acc["id"]] = Account(acc)
    for a in accounts.values():
        threading.Thread(target=a.run_worker, daemon=True).start()
        threading.Thread(target=a.run_watcher, daemon=True).start()
    stdin_loop(accounts)


if __name__ == "__main__":
    main()
