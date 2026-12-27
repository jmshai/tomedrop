"""End-to-end tests. Usage: test.py <binary built with -D TESTING>. Uses only temporary folders."""
import http.client, io, json, os, pathlib, struct, subprocess, sys, tempfile, time, urllib.error, urllib.request, zipfile, zlib
import xml.etree.ElementTree as ET
T = tempfile.TemporaryDirectory(); R = pathlib.Path(T.name).resolve(); PORT = 8796; bad = 0
for d in ('home', 'apple', 'watch', 'bin'): (R / d).mkdir()
PAGE = pathlib.Path(__file__).resolve().parent.parent / 'gui.html'
ENV = {**os.environ, 'TOMEDROP_HOME': str(R/'home'), 'TOMEDROP_APPLE_DIR': str(R/'apple'), 'TOMEDROP_TEST_DIR': str(R/'bin'),
       'TOMEDROP_PORT': str(PORT), 'TOMEDROP_PAGE': str(PAGE)}
CFG = R / 'home/config.json'
CFG.write_text(json.dumps({'watch': str(R/'watch'), 'token': 'x'}))

def ok(name, cond, extra=''):
    global bad; bad += not cond; print('PASS' if cond else 'FAIL', name, extra if not cond else '')
def opf(t, cov, v):
    item = {'jpg': '<item id="c" href="c%20v.jpg" properties="cover-image"/>', 'png': '<item id="c" href="i/c.png"/>',
            'webp': '<item id="c" href="c.webp" properties="cover-image"/>'}.get(cov, '')
    meta = '<meta name="cover" content="c"/>' if cov else ''
    return f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="d" version="{v}"><metadata><dc:title>{t}</dc:title><dc:creator>Zoë &amp; Co</dc:creator>{meta}</metadata><manifest>{item}<item id="x" href="x.html"/></manifest></package>'
def files(t, cov=None, v='2.0', drm=False):
    f = {'mimetype': 'application/epub+zip', 'META-INF/container.xml': '<c><rootfile full-path="O/o.opf"/></c>', 'O/o.opf': opf(t, cov, v), 'O/x.html': '<p>hi</p>' * 500, 'O/é.txt': 'é'}
    if cov: f[{'jpg': 'O/c v.jpg', 'png': 'O/i/c.png', 'webp': 'O/c.webp'}[cov]] = 'old'
    if drm: f['META-INF/encryption.xml'] = '<e><EncryptionMethod Algorithm="aes"/></e>'
    return f
def epub(*a, **k):
    b = io.BytesIO()
    with zipfile.ZipFile(b, 'w', zipfile.ZIP_DEFLATED) as z:
        for n, x in files(*a, **k).items(): z.writestr(n, x)
    return b.getvalue()
def folder(t, *a):
    d = R/'apple'/(t + '.epub')
    for k, x in files(t, *a).items(): (d/k).parent.mkdir(parents=True, exist_ok=True); (d/k).write_text(x)
    return d
def png(w=30, h=45):
    c = lambda k, d: struct.pack('>I', len(d)) + k + d + struct.pack('>I', zlib.crc32(k + d))
    return b'\x89PNG\r\n\x1a\n' + c(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0)) + c(b'IDAT', zlib.compress((b'\0' + b'\xff\0\0\x80' * w) * h)) + c(b'IEND', b'')
def call(p, d=None, h={}, method=None):
    try:
        body = d if d is None or isinstance(d, bytes) else json.dumps(d).encode()
        r = urllib.request.urlopen(urllib.request.Request(f'http://localhost:{PORT}{p}', body, {'X-TomeDrop': '1', **h}, method=method), timeout=20)
        return r.status, r.read()
    except urllib.error.HTTPError as e: return e.code, e.read()
def start():
    p = subprocess.Popen([sys.argv[1]], env=ENV)
    for _ in range(100):
        try:
            if json.loads(call('/api/state')[1])['books'] or time.sleep(.3) is None: return p
        except OSError: time.sleep(.05)
    raise SystemExit('server did not start')
state = lambda: json.loads(call('/api/state')[1])
f = lambda t: next((b for b in state()['books'] if b['title'] == t), None)
feed = lambda: call('/k/x/opds')[1].decode()
opened = lambda: (R/'bin/opened').read_text().split('\n')[:-1] if (R/'bin/opened').exists() else []
trashed = lambda: len([p for p in (R/'bin').iterdir() if p.name not in ('opened', 'FAIL')])
up = lambda t, data: call('/api/upload', data, {'X-Name': t})
art = lambda t, data=None: call('/api/cover', data or png(), {'X-Id': f(t)['id'], 'X-Name': 'cover'})
def rm(ts, w):
    c, b = call('/api/remove', {'ids': [f(t)['id'] for t in ts], 'where': w}); j = json.loads(b); return c, j.get('message') or j.get('error')

for t in 'PQ': folder(t, 'jpg')
(R/'watch/old.epub').write_bytes(epub('Old'))
proc = start()
try:
    ok('apple library listed', f('P')['apple'] and f('P')['synced'] and f('P')['author'] == 'Zoë & Co')
    (R/'watch/new.epub').write_bytes(epub('New')); (R/'watch/drm.epub').write_bytes(epub('Drm', drm=True)); (R/'watch/junk.epub').write_text('junk'); (R/'watch/a.pdf').write_text('%PDF-1.4')
    for t, c, v in (('J', 'jpg', '3.0'), ('G', 'png', '2.0'), ('N', None, '3.0'), ('M', None, '2.0'), ('W', 'webp', '3.0')): up(t + '.epub', epub(t, c, v)); time.sleep(.02)
    ok('new books held back', not opened() and not f('J')['synced'] and '<title>J<' not in feed() and '<title>P<' in feed())
    order = [b['title'] for b in state()['books']]
    for t in 'JGNMW':
        c, b = art(t); x = f(t); z = zipfile.ZipFile(io.BytesIO(call(f"/k/x/book/{x['id']}.epub")[1])); n = z.namelist(); d = call('/k/x/cover/' + x['id'])[1]
        ok('cover ' + t, c == 200 and z.testzip() is None and n[0] == 'mimetype' and z.infolist()[0].compress_type == 0 and len(n) == len(set(n)) and z.read('O/x.html') == b'<p>hi</p>' * 500 and z.read('O/é.txt').decode() == 'é' and d[:2] == (b'\x89P' if t == 'G' else b'\xff\xd8') and x['title'] == t, (c, b, n))
        ET.fromstring(z.read('O/o.opf'))
    ok('order kept after cover change', [b['title'] for b in state()['books'] if b['title'] != 'New'] == order, order)
    v = f('J')['v']; c, _ = art('J', b'junk'); ok('bad image refused, book intact', c == 400 and f('J')['v'] == v)
    ids = [f('J')['id'], f('G')['id']]; c, b = call('/api/sync', {'ids': ids})
    ok('sync selected', c == 200 and len(opened()) == 2 and all(os.path.exists(p) for p in opened()) and '<title>J<' in feed() and '<title>N<' not in feed(), b)
    call('/api/sync', {'ids': ids}); ok('no double import', len(opened()) == 2)
    folder('J', 'jpg')
    for _ in range(24):
        if f('New') and f('J')['apple']: break
        time.sleep(.5)
    s = state(); log = str(s['log'])
    ok('watched folder', f('New') and not f('Old') and not f('a') and 'drm.epub: copy-protected' in log and 'junk.epub: not a readable' in log, log)
    ok('shown as in Apple Books once imported', f('J')['apple'])
    (R/'bin/FAIL').touch(); n = len(state()['books']); c, m = rm('JN', 'both'); ok('trash failure loses nothing', c == 400 and len(state()['books']) == n, m)
    c, m = rm('Q', 'apple'); ok('trash failure leaves no stray copy', c == 400 and f('Q')['apple'] and not list((R/'home/books').glob(f('Q')['id'] + '*'))); (R/'bin/FAIL').unlink()
    c, m = rm('JN', 'both'); ok('remove both', c == 200 and not f('J') and not f('N') and trashed() == 3 and m == '2 books moved to the Trash', m)
    c, m = rm('P', 'tomedrop'); ok('tomedrop only', not f('P') and (R/'apple/P.epub').exists() and trashed() == 3 and 'Nothing was deleted' in m, m)
    ok('hidden listed', [h['title'] for h in state()['hidden']] == ['P'])
    c, _ = art('Q'); ok('apple copy untouched by cover change', c == 200 and (R/'apple/Q.epub/O/c v.jpg').read_text() == 'old')
    c, m = rm('Q', 'apple'); q = f('Q'); ok('apple only', not q['apple'] and q['synced'] and '<title>Q<' in feed() and trashed() == 4, m)
    call('/api/sync', {'ids': [q['id']]}); ok('can sync again', len(opened()) == 3)
    call('/api/options', {'apple': False}); up('Z.epub', epub('Z')); c, b = call('/api/sync', {'ids': [f('Z')['id']]})
    ok('works without Apple Books', c == 200 and len(opened()) == 3 and f('Z')['synced'] and '<title>Z<' in feed(), b)
    call('/api/options', {'apple': True, 'auto': True}); up('Y.epub', epub('Y')); ok('auto sync', len(opened()) == 4 and f('Y')['synced'])
    up('Big "quote".pdf', b'%PDF-1.4 x'); ok('pdf', f('Big "quote"')['ext'] == 'pdf' and call('/k/x/book/' + f('Big "quote"')['id'] + '.pdf')[1] == b'%PDF-1.4 x')
    ok('feed is valid xml', len(ET.fromstring(feed()).findall('{http://www.w3.org/2005/Atom}entry')) == sum(b['synced'] for b in state()['books']))
    ok('device page', b'Tap to download' in call('/k/x')[1] and call('/k/x/opds', method='HEAD') == (200, b''))
    lan = state()['address'].split('/')[2]
    if not lan.startswith('127.'):
        g = lambda p: http.client.HTTPConnection(lan, timeout=5)
        def lget(p): c = g(p); c.request('GET', p); r = c.getresponse(); r.read(); return r.status
        ok('network sees only the feed', (lget('/k/x/opds'), lget('/'), lget('/api/state')) == (200, 404, 404)); ok('device seen', state()['lastDevice'])
    ok('wrong key', call('/k/y/opds')[0] == 404 and call('/k/xx/opds')[0] == 404); ok('foreign host refused', call('/api/state', h={'Host': 'evil.com'})[0] == 404)
    ok('cross-site post refused', call('/api/options', {'pdf': True}, {'X-TomeDrop': ''})[0] == 404 and not state()['pdf'])
    ok('refusals always reach the sender', all(call('/api/options', b'x' * 300000, {'X-TomeDrop': ''})[0] == 404 for _ in range(150)))
    ok('path tricks refused', call('/k/x/book/../../config.json')[0] == 404 and call('/%2e%2e/config.json')[0] == 404)
    import socket
    for junk in (b'\r\n\r\n', b'GET\r\n\r\n', b'\xff' * 40000, b'POST /api/sync HTTP/1.1\r\nHost: localhost\r\nX-TomeDrop: 1\r\nContent-Length: -5\r\n\r\n'):
        k = socket.create_connection(('127.0.0.1', PORT)); k.settimeout(5)
        try: k.sendall(junk); k.recv(100)
        except OSError: pass
        k.close()
    for cut in (30, 60, 200, 400): up('t.epub', epub('T')[:-cut]); up('t.epub', epub('T')[cut:])
    e = bytearray(epub('T'))
    for i in range(0, len(e), 7): e[i] ^= 0x55
    up('t.epub', bytes(e)); ok('survives malformed input', proc.poll() is None and not f('T'))
    before = {b['title']: (b['synced'], b['v']) for b in state()['books']}; proc.terminate(); proc.wait(); proc = start()
    ok('state survives restart', {b['title']: (b['synced'], b['v']) for b in state()['books']} == before and not f('P'))
    call('/api/unhide', {'id': state()['hidden'][0]['id']}); ok('put back', f('P'))
    ok('settings are private', CFG.stat().st_mode & 0o777 == 0o600)
finally: proc.kill(); T.cleanup()
print('FAILED' if bad else 'ALL PASSED'); sys.exit(bool(bad))
