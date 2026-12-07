# Small Scryfall client for building the example collection (cached, polite).
import json, os, ssl, time, urllib.request, urllib.parse, hashlib
CACHE = os.path.join(os.path.dirname(__file__), 'cache'); os.makedirs(CACHE, exist_ok=True)
CTX = ssl.create_default_context(cafile=os.environ.get('SSL_CERT_FILE')) if os.environ.get('SSL_CERT_FILE') else ssl.create_default_context()
H = {'User-Agent': 'ManaLedger-demo-builder/1.0', 'Accept': 'application/json'}
_last = [0.0]
def _req(url, body=None):
    key = hashlib.sha1((url + json.dumps(body or '')).encode()).hexdigest()
    p = os.path.join(CACHE, key + '.json')
    if os.path.exists(p): return json.load(open(p))
    wait = 0.12 - (time.time() - _last[0])
    if wait > 0: time.sleep(wait)
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, headers={**H, **({'Content-Type': 'application/json'} if data else {})})
    try:
        with urllib.request.urlopen(req, context=CTX, timeout=60) as r: out = json.load(r)
    except urllib.error.HTTPError as e:
        out = {'object': 'error', 'status': e.code}
    _last[0] = time.time()
    json.dump(out, open(p, 'w'))
    return out
def collection(names):
    found, missing = {}, []
    for i in range(0, len(names), 75):
        chunk = names[i:i+75]
        r = _req('https://api.scryfall.com/cards/collection', {'identifiers': [{'name': n} for n in chunk]})
        for c in r.get('data', []): found[c['name']] = c
        for nf in r.get('not_found', []): missing.append(nf.get('name'))
    return found, missing
def search(q, pages=1):
    out, url = [], 'https://api.scryfall.com/cards/search?' + urllib.parse.urlencode({'q': q})
    for _ in range(pages):
        r = _req(url)
        out += r.get('data', [])
        if not r.get('has_more'): break
        url = r['next_page']
    return out
def printing(set_, num, lang):
    r = _req(f'https://api.scryfall.com/cards/{set_}/{urllib.parse.quote(num)}/{lang}')
    return None if r.get('object') == 'error' else r
