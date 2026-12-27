"""Reading progress tests against a stand-in sync server and stand-in Apple databases. Usage: progress.py <binary built with -D TESTING>"""
import hashlib, http.server, json, os, pathlib, sqlite3, subprocess, sys, tempfile, threading, time, urllib.error, urllib.parse, urllib.request
T = tempfile.TemporaryDirectory(); R = pathlib.Path(T.name).resolve(); PORT, SYNC = 8797, 8798; bad = 0
for d in ('home', 'apple/B.epub/META-INF', 'apple/B.epub/O', 'watch', 'bin', 'db/BKLibrary', 'db/AEAnnotation'): (R / d).mkdir(parents=True)
ENV = {**os.environ, 'TOMEDROP_HOME': str(R/'home'), 'TOMEDROP_APPLE_DIR': str(R/'apple'), 'TOMEDROP_TEST_DIR': str(R/'bin'), 'TOMEDROP_APPLE_DB': str(R/'db'),
       'TOMEDROP_PORT': str(PORT), 'TOMEDROP_PAGE': str(pathlib.Path(__file__).resolve().parent.parent / 'gui.html')}
(R/'home/config.json').write_text(json.dumps({'watch': str(R/'watch'), 'token': 'x'}))
def ok(name, cond, extra=''):
    global bad; bad += not cond; print('PASS' if cond else 'FAIL', name, extra if not cond else '')

B = R/'apple/B.epub'
page = lambda n: ('<?xml version="1.0"?><!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>\n <h1>C</h1>\n <div id="s,1">\n'
    + ''.join(f'  <p id="p{n}-{i}">\n   Caf&eacute; {i}  😀 one <i>two</i> <b>three</b>\n four {"word " * 60}</p>\n' for i in range(20)) + ' </div>\n</body></html>')
(B/'mimetype').write_text('application/epub+zip'); (B/'META-INF/container.xml').write_text('<c><rootfile full-path="O/o.opf"/></c>')
(B/'O/o.opf').write_text('<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="d"><metadata><dc:title>B</dc:title></metadata><manifest><item id="svg" href="c.svg" media-type="image/svg+xml"/>'
    + ''.join(f'<item id="c{n}" href="c%20{n}.html" media-type="application/xhtml+xml"/>' for n in (1, 2, 3)) + '</manifest><spine><itemref idref="svg"/><itemref idref="c1"/><itemref idref="c2"/><itemref idref="c3"/></spine></package>')
for n in (1, 2, 3): (B/f'O/c {n}.html').write_text(page(n))
lib = sqlite3.connect(R/'db/BKLibrary/l.sqlite'); lib.execute('CREATE TABLE ZBKLIBRARYASSET(ZASSETID, ZPATH)'); lib.execute('INSERT INTO ZBKLIBRARYASSET VALUES(?,?)', ('ABC123', str(B))); lib.commit()
ann = sqlite3.connect(R/'db/AEAnnotation/a.sqlite'); ann.execute('CREATE TABLE ZAEANNOTATION(ZANNOTATIONASSETID, ZANNOTATIONLOCATION, ZANNOTATIONMODIFICATIONDATE REAL, ZANNOTATIONTYPE, ZANNOTATIONDELETED)')
def read_to(cfi, at):
    ann.execute('DELETE FROM ZAEANNOTATION'); ann.execute('INSERT INTO ZAEANNOTATION VALUES(?,?,?,3,0)', ('ABC123', cfi, at - 978307200)); ann.commit()

users, store, puts, seen, busy = {}, {}, [], [], []
class H(http.server.BaseHTTPRequestHandler):
    def log_message(s, *a): pass
    def out(s, c, o): b = json.dumps(o).encode(); s.send_response(c); s.send_header('Content-Length', str(len(b))); s.end_headers(); s.wfile.write(b)
    def data(s): return json.loads(s.rfile.read(int(s.headers['Content-Length'])))
    def known(s): return s.headers['x-auth-user'] in users and users[s.headers['x-auth-user']] == s.headers['x-auth-key']
    def do_GET(s):
        if s.path == '/moved/users/auth': s.send_response(302); s.send_header('Location', f'http://127.0.0.1:{SYNC}/users/auth'); s.send_header('Content-Length', '0'); return s.end_headers()
        if not s.known(): return s.out(401, {'message': 'Unauthorized'})
        if busy: return s.out(busy.pop(), {})
        if s.path.startswith('/syncs/'): seen.append(s.path.split('/')[-1])
        s.out(200, {'authorized': 'OK'} if s.path == '/users/auth' else store.get(s.path.split('/')[-1], {}))
    def do_POST(s): d = s.data(); users.setdefault(d['username'], d['password']); s.out(201, {'username': d['username']})
    def do_PUT(s):
        if not s.known(): return s.out(401, {})
        d = s.data(); puts.append(d); store[d['document']] = {**d, 'timestamp': int(time.time())}; s.out(200, {})
web = http.server.ThreadingHTTPServer(('127.0.0.1', SYNC), H); threading.Thread(target=web.serve_forever, daemon=True).start()
def call(p, d=None):
    try: r = urllib.request.urlopen(urllib.request.Request(f'http://localhost:{PORT}{p}', None if d is None else json.dumps(d).encode(), {'X-TomeDrop': '1'}), timeout=30); return r.status, r.read()
    except urllib.error.HTTPError as e: return e.code, e.read()
state = lambda: json.loads(call('/api/state')[1])
def until(f, t=8):
    end = time.time() + t
    while time.time() < end:
        if f(): return True
        time.sleep(.1)
    return False
login = lambda **k: call('/api/progress', {'server': f'http://127.0.0.1:{SYNC}/', 'user': 'me', 'password': 'pw', **k})
def again():  # signing in checks at once, without waiting for the next minute
    old = state()['progress']['last']; c, b = login(); assert c == 200, b; until(lambda: state()['progress']['last'] not in (None, old)); return state()

proc = subprocess.Popen([sys.argv[1]], env=ENV)
try:
    def up():
        try: return state()['books']
        except OSError: return False
    assert until(up)
    now = time.time(); P = 'epubcfi(/6/6[c2]!/4/4[s^,1]/10[p2-4]/1,:{0},:{0})'
    read_to(P.format(15), now - 100)
    ok('off by default', not state()['progress']['on'] and not seen)
    ok('wrong login refused', login()[0] == 400 and not state()['progress']['on'])
    ok('plain http refused on the internet', b'https' in login(server='http://example.com')[1])
    ok('redirect not followed', login(server=f'http://127.0.0.1:{SYNC}/moved')[0] == 400)
    ok('account created', login(create=True)[0] == 200 and users == {'me': hashlib.md5(b'pw').hexdigest()})
    ok('place sent', until(lambda: puts), state()['progress'])
    # Slot 1 is the picture page, so chapter 2 is KOReader's page 2. Source text "\n   Café 4  😀 one ": UTF-16 unit 15 is "o", character 9 once spaces are squeezed. The recap then goes back to a paragraph start.
    ok('place converted, a little earlier', puts[0]['progress'] == '/body/DocFragment[2]/body/div/p[3]/text()[1].0', puts[0])
    ok('percentage is of the text', .34 < puts[0]['percentage'] < .45, puts[0]['percentage'])
    raw = call('/k/x/book/' + state()['books'][0]['id'] + '.epub')[1]
    kn = hashlib.md5(b''.join(raw[o:o + 1024] for o in [0] + [1024 << 2 * i for i in range(11)])).hexdigest()
    ok('file named as KOReader does', puts[0]['document'] == kn)
    n = len(puts); again(); ok('same place not sent twice', len(puts) == n)
    far = {'document': kn, 'progress': '/body/DocFragment[3]/body/div/p[10]/text()[3].2', 'percentage': .8, 'device': 'Hisense', 'device_id': 'H', 'timestamp': int(now)}
    store[kn] = dict(far); s = again()
    ok('newer place offered, not overwritten', s['books'][0]['place'] == {'device': 'Hisense', 'percent': .8} and len(puts) == n, s['books'][0])
    c, m = call('/api/resume', {'id': s['books'][0]['id']}); link = (R/'bin/link').read_text()
    ok('opens Books just before the same words', c == 200 and urllib.parse.unquote(link) == 'ibooks://assetid/ABC123#epubcfi(/6/8[c3]!/4/4[s^,1]/16[p3-7]/1:4)', link)
    read_to('epubcfi(/6/8[c3]!/4/4[s^,1]/20[p3-9]/1:5)', time.time()); s = again()
    ok('page start saved by Books is the same place', s['books'][0]['place'] is None and len(puts) == n, puts[n:])
    read_to('epubcfi(/6/8[c3]!/4/4[s^,1]/6[p3-2]/1:5)', time.time()); s = again()
    ok('starting early does not move the e-reader back', s['books'][0]['place'] is None and len(puts) == n, puts[n:])
    read_to('epubcfi(/6/8[c3]!/4/4[s^,1]/38[p3-18]/1:5)', time.time()); again()
    ok('reading on in Books is sent', len(puts) == n + 1 and puts[-1]['progress'].startswith('/body/DocFragment[3]/body/div/p[17]/'), puts[n:])
    store[kn] = {**far, 'progress': 'nonsense', 'timestamp': int(now) - 9999}; again(); ok('odd server data survived', proc.poll() is None and state()['progress']['error'] == '', state()['progress'])
    store[kn] = {**far, 'progress': 'nonsense', 'timestamp': int(time.time()) + 5}; n = len(puts); ok('unreadable newer place left alone', 'cannot read' in again()['progress']['error'] and len(puts) == n); store[kn]['timestamp'] = 1
    busy += [503, 429]; ok('waits for a busy server', again()['progress']['error'] == '' and not busy)
    f = R/'home/progress.json'; ok('login kept private', f.stat().st_mode & 0o777 == 0o600 and '"pw"' not in f.read_text())
    users['me'] = 'changed'; ok('changed password noticed', login()[0] == 400); users['me'] = hashlib.md5(b'pw').hexdigest()
    ann.execute('ALTER TABLE ZAEANNOTATION RENAME TO OTHER'); ann.commit(); n = len(puts); login(); ok('unknown database pauses progress only', until(lambda: 'paused' in state()['progress']['error']) and state()['books'] and len(puts) == n)
    call('/api/progress', {'on': False}); ok('turned off', not state()['progress']['on'] and '"key":""' in f.read_text())
finally: proc.kill(); web.shutdown(); T.cleanup()
print('FAILED' if bad else 'ALL PASSED'); sys.exit(bool(bad))
