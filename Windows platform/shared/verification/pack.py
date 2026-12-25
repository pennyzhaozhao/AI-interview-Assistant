"""Rebuild with python3 pack.py PATH after installing @runno/wasi@0.10.3 there
and downloading the files listed in hashes from
https://runno.dev/langs/ (VMware Python WASI and WasmEdge QuickJS).
Only include the virtual Python stdlib ZIP. Limit WASM linear memory to 128 MiB.
"""
import base64, gzip, json, sys, tarfile, hashlib
from pathlib import Path

root = Path(sys.argv[1])
def leb(n):
    return bytes([n]) if n < 128 else bytes([128 | n % 128]) + leb(n >> 7)

def limit(module):
    def read():
        nonlocal pos
        value = shift = 0
        while True:
            b = module[pos]
            pos += 1
            value |= (b & 127) << shift
            if b < 128: return value
            shift += 7
    output = bytearray(module[:8])
    bounded = False
    pos = 8
    while pos < len(module):
        section = module[pos]
        pos += 1
        start = pos
        length = read()
        end = pos + length
        if section == 5:
            assert read() == 1
            flags, minimum = read(), read()
            assert flags in (0, 1) and minimum <= 2048
            maximum = min(read(), 2048) if flags else 2048
            assert pos == end
            memory = bytes([1, 1]) + leb(minimum) + leb(maximum)
            output.extend(bytes([section]) + leb(len(memory)) + memory)
            bounded = True
        elif section != 0 or not module[pos+1:end].startswith(b'.debug_'):
            output.extend(module[start-1:end])
        pos = end
    if not bounded: raise ValueError("no linear memory")
    return bytes(output)

def compress(data):
    return base64.b64encode(gzip.compress(data, mtime=0)).decode()

hashes = {
    'clang-fs.tar.gz': '7ed12063619882e4dfa710ab371fc91848b256f85a4075747e8bd5c167902b50',
    'clang.wasm': '2a466f0e990329d3230b869d04fc20803eae96a7feb3a3f6c93e25a77b8aed1d',
    'wasm-ld.wasm': '36419ed202011765222098d7701218378b67f634d50f0a4625059ae2c9860f48',
    'python-3.11.3.wasm': '658cb6add2bbf8dfe84d67fb85430956d5a8b2b1d694d33432d654cdf048f813',
    'wasmedge_quickjs.wasm': '85922baafd4385bc908d766989948df9ab28f8f0c8afd2ab6b35a4950570d0f6',
    'python-3.11.3.tar.gz': '8c42694e45f2f1162114c70507c3da4c7cf983663e2b95660af521a9685d2a0c'
}
for file, digest in hashes.items():
    if hashlib.sha256((root / file).read_bytes()).hexdigest() != digest:
        raise ValueError(f"Unexpected asset: {file}")

with tarfile.open(root / 'python-3.11.3.tar.gz') as archive:
    lib = archive.extractfile('usr/local/lib/python311.zip').read()
for name, binary in [('python','python-3.11.3.wasm'), ('javascript','wasmedge_quickjs.wasm')]:
    data = (root / binary).read_bytes()
    print(binary, hashlib.sha256(data).hexdigest())
    payload = dict(binary=compress(limit(data)), library=compress(lib) if name=='python' else '')
    Path(name+'.js').write_text('window.runtime = '+json.dumps(payload)+';\n')
source = (root / 'node_modules/@runno/wasi/dist/main.js').read_text()
# Remove ESM exports and the unused Runno worker host.
source = source.split('}, it = \'var Tt=')[0] + '};\n'
Path('wasi.js').write_text('window.wasiSource = '+json.dumps(source+'const WASI = W;')+';\n')

# A flat read-only sysroot image. No host directories are exposed to Clang.
index = {}
image = bytearray()
with tarfile.open(root / 'clang-fs.tar.gz') as archive:
    for member in archive:
        if member.isfile() and member.name.startswith(('sys/include/', 'sys/lib/')):
            index['/'+member.name] = (len(image), member.size)
            image.extend(archive.extractfile(member).read())
payload = dict(binary=compress(limit((root/'clang.wasm').read_bytes())),
               linker=compress(limit((root/'wasm-ld.wasm').read_bytes())),
               index=index, sysroot=compress(image))
Path('clang.js').write_text('window.runtime = '+json.dumps(payload)+';\n')
