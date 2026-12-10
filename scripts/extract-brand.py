#!/usr/bin/env python3
"""Extract the per-release values luci-app-sota needs from your own Sota clients.

Usage: extract-brand.py [sota-connect.deb|libninelives.so]
                        [--actualizer sota-actualizer|sota-actualizer_*.ipk]
                        [-o brand.json]

The Linux client library carries an encrypted per-release configuration.
This script finds it, decrypts it the way the library does at startup
(XChaCha20-Poly1305), and writes release_id, autograph (request-signing
secret) and response_key. From the official router tool sota-actualizer it
takes the API discovery settings (stego key, relay path, relay hosts and
mirrors) into an "actualizer" section. Values are merged into an existing
output file, so the two sources can be extracted one at a time. Copy the
result to the router as /etc/sota/brand.json with mode 600. The script holds
no secrets itself and never touches the network.
"""
import argparse
import base64
import gzip
import io
import json
import os
import re
import struct
import sys
import tarfile


def ar_members(data):
    pos = 8
    while pos + 60 <= len(data):
        name = data[pos:pos + 16].strip().decode()
        size = int(data[pos + 48:pos + 58])
        body = data[pos + 60:pos + 60 + size]
        pos += 60 + size + (size & 1)
        if name.startswith('#1/'):
            n = int(name[3:])
            name, body = body[:n].rstrip(b'\0').decode(), body[n:]
        yield name.rstrip('/'), body


def from_data_tar(body, member):
    with tarfile.open(fileobj=io.BytesIO(body)) as t:
        for m in t.getmembers():
            if m.name.endswith('/' + member):
                return t.extractfile(m).read()


def read_member(path, member):
    """The ELF file itself, or `member` from a .deb or .ipk package."""
    data = open(path, 'rb').read()
    if data[:4] == b'\x7fELF':
        return data
    if data.startswith(b'!<arch>\n'):
        archives = ar_members(data)
    elif data[:2] == b'\x1f\x8b':
        with tarfile.open(fileobj=io.BytesIO(gzip.decompress(data))) as t:
            archives = [(os.path.basename(m.name), t.extractfile(m).read()) for m in t.getmembers() if m.isfile()]
    else:
        sys.exit(f'{path}: not a .deb, .ipk or ELF file')
    for name, body in archives:
        if name.startswith('data.tar'):
            if name.endswith('.zst'):
                sys.exit(f'zstd data archive: unpack the package and pass {member}')
            found = from_data_tar(body, member)
            if found:
                return found
    sys.exit(f'{member} not found in {path}')


class Elf:
    def __init__(self, d):
        self.d = d
        phoff, = struct.unpack_from('<Q', d, 0x20)
        shoff, = struct.unpack_from('<Q', d, 0x28)
        phentsize, phnum, shentsize, shnum = struct.unpack_from('<HHHH', d, 0x36)
        self.loads = []
        for i in range(phnum):
            typ, _, off, vaddr, _, filesz = struct.unpack_from('<IIQQQQ', d, phoff + i * phentsize)
            if typ == 1:
                self.loads.append((vaddr, off, filesz))
        self.sections = []
        for i in range(shnum):
            s = struct.unpack_from('<IIQQQQIIQQ', d, shoff + i * shentsize)
            self.sections.append(s)

    def off(self, vaddr):
        for va, off, sz in self.loads:
            if va <= vaddr < va + sz:
                return vaddr - va + off
        raise ValueError(hex(vaddr))

    def vaddr(self, off):
        for va, o, sz in self.loads:
            if o <= off < o + sz:
                return off - o + va
        raise ValueError(hex(off))

    def symbol(self, name):
        dynsym = next(s for s in self.sections if s[1] == 11)
        strtab = self.sections[dynsym[6]]
        for i in range(dynsym[5] // 24):
            st_name, _, _, _, value, _ = struct.unpack_from('<IBBHQQ', self.d, dynsym[4] + i * 24)
            end = self.d.index(b'\0', strtab[4] + st_name)
            if self.d[strtab[4] + st_name:end] == name:
                return value
        raise KeyError(name)

    def section(self, name):
        shstrndx, = struct.unpack_from('<H', self.d, 0x3e)
        strtab = self.sections[shstrndx][4]
        for s in self.sections:
            end = self.d.index(b'\0', strtab + s[0])
            if self.d[strtab + s[0]:end] == name:
                return s
        raise KeyError(name)


def rel_target(elf, insn_off, disp_off, insn_len):
    disp, = struct.unpack_from('<i', elf.d, disp_off)
    return elf.vaddr(insn_off) + insn_len + disp


def version(elf):
    off = elf.off(elf.symbol(b'nl_version'))
    if elf.d[off:off + 3] != b'\x48\x8d\x05':
        sys.exit('unexpected nl_version layout')
    p = elf.off(rel_target(elf, off, off + 3, 7))
    return re.match(rb'\d+\.\d+\.\d+', elf.d[p:p + 16]).group(0)


def key_shares(elf):
    # Each share function: lea rax,[a]; mov [rsp-0x10],rax; lea rax,[rsp-0x10];
    # lea rax,[b]; ... xors two 32-byte arrays into the key.
    pat = re.compile(rb'\x48\x8d\x05(....)\x48\x89\x44\x24\xf0\x48\x8d\x44\x24\xf0\x48\x8d\x05(....)\x48\x89\x44\x24\xf8', re.S)
    pairs = []
    for m in pat.finditer(elf.d):
        a = rel_target(elf, m.start(), m.start() + 3, 7)
        b = rel_target(elf, m.start() + 17, m.start() + 20, 7)
        pairs.append((elf.off(a), elf.off(b)))
    return pairs


def blob_segments(elf):
    # The ciphertext is concatenated from six (pointer, length) pairs stored
    # to consecutive stack slots.
    one = rb'\x48\x8d\x05(....)\x48\x89\x44\x24.\x48\xc7\x44\x24.(....)'
    pat = re.compile(one * 6, re.S)
    found = []
    for m in pat.finditer(elf.d):
        segs = []
        for i in range(6):
            start = m.start(2 * i + 1) - 3
            ptr = elf.off(rel_target(elf, start, start + 3, 7))
            n, = struct.unpack('<I', m.group(2 * i + 2))
            segs.append((ptr, n))
        found.append(segs)
    return found


def rotl(v, n):
    return ((v << n) & 0xffffffff) | (v >> (32 - n))


def qr(s, a, b, c, d):
    s[a] = (s[a] + s[b]) & 0xffffffff; s[d] = rotl(s[d] ^ s[a], 16)
    s[c] = (s[c] + s[d]) & 0xffffffff; s[b] = rotl(s[b] ^ s[c], 12)
    s[a] = (s[a] + s[b]) & 0xffffffff; s[d] = rotl(s[d] ^ s[a], 8)
    s[c] = (s[c] + s[d]) & 0xffffffff; s[b] = rotl(s[b] ^ s[c], 7)


def rounds(s):
    for _ in range(10):
        qr(s, 0, 4, 8, 12); qr(s, 1, 5, 9, 13); qr(s, 2, 6, 10, 14); qr(s, 3, 7, 11, 15)
        qr(s, 0, 5, 10, 15); qr(s, 1, 6, 11, 12); qr(s, 2, 7, 8, 13); qr(s, 3, 4, 9, 14)


SIGMA = struct.unpack('<4I', b'expand 32-byte k')


def hchacha(key, nonce16):
    s = list(SIGMA) + list(struct.unpack('<8I', key)) + list(struct.unpack('<4I', nonce16))
    rounds(s)
    return struct.pack('<8I', *(s[0:4] + s[12:16]))


def chacha_block(key, counter, nonce12):
    init = list(SIGMA) + list(struct.unpack('<8I', key)) + [counter] + list(struct.unpack('<3I', nonce12))
    s = init[:]
    rounds(s)
    return struct.pack('<16I', *((x + y) & 0xffffffff for x, y in zip(s, init)))


def chacha_xor(key, nonce12, data, counter=1):
    out = bytearray()
    for i in range(0, len(data), 64):
        ks = chacha_block(key, counter + i // 64, nonce12)
        out += bytes(a ^ b for a, b in zip(data[i:i + 64], ks))
    return bytes(out)


def poly1305(key, msg):
    r = int.from_bytes(key[:16], 'little') & 0x0ffffffc0ffffffc0ffffffc0fffffff
    s = int.from_bytes(key[16:], 'little')
    p = (1 << 130) - 5
    acc = 0
    for i in range(0, len(msg), 16):
        acc = (acc + int.from_bytes(msg[i:i + 16] + b'\x01', 'little')) * r % p
    return ((acc + s) & ((1 << 128) - 1)).to_bytes(16, 'little')


def xchacha_open(key, nonce24, aad, sealed):
    sub = hchacha(key, nonce24[:16])
    n12 = b'\0\0\0\0' + nonce24[16:]
    ct, tag = sealed[:-16], sealed[-16:]
    pad = lambda b: b + b'\0' * (-len(b) % 16)
    mac = poly1305(chacha_block(sub, 0, n12)[:32],
                   pad(aad) + pad(ct) + struct.pack('<QQ', len(aad), len(ct)))
    if mac != tag:
        return None
    return chacha_xor(sub, n12, ct)


def decrypt_brand(d):
    elf = Elf(d)
    ver = version(elf)
    shares = key_shares(elf)
    if not shares:
        sys.exit('key material not found; unsupported client version')
    key = bytearray(32)
    for a, b in shares:
        for i in range(32):
            key[i] ^= d[a + i] ^ d[b + i]
    # The AAD label's 32-byte salt sits right before the first key share.
    first = min(min(a, b) for a, b in shares)
    aad = b'nl-brand-v1|' + d[first - 32:first] + b'|' + ver
    for segs in blob_segments(elf):
        blob = b''.join(d[p:p + n] for p, n in segs)
        for p, _ in segs:
            pt = xchacha_open(bytes(key), d[p - 24:p], aad, blob)
            if pt is not None:
                return json.loads(pt)
    sys.exit('could not decrypt the brand configuration; unsupported client version')


HOST = re.compile(rb'[a-z0-9.-]+\.[a-z]{2,}(:\d+)?')
URL = re.compile(rb'https://[!-~]+')


def actualizer_conf(d):
    """Reads sota-actualizer's obfuscated settings from its .data section.

    The Go binary keeps five package variables next to each other: a 32-byte
    mask A, the stego key B, the relay path, the relay hosts and the mirror
    URLs. Strings and B are XORed with K[i] = A[i] ^ (i + c), repeated (c is
    0x5a in 0.7.20); the stego key is B ^ K.
    """
    if d[4] != 2 or d[5] != 1:
        sys.exit('sota-actualizer: expected a 64-bit little-endian ELF')
    elf = Elf(d)
    try:
        data = elf.section(b'.data')
    except KeyError:
        sys.exit('sota-actualizer: no .data section; unsupported build')
    base, off, size = data[3], data[4], data[5]
    words = struct.unpack_from(f'<{size // 8}Q', d, off)

    def blob(ptr, n):
        try:
            o = elf.off(ptr)
        except ValueError:
            return None
        return d[o:o + n] if n <= 1 << 16 and o + n <= len(d) else None

    # Slice headers (ptr, len, cap) with len == cap, by address.
    slices = {}
    for i in range(len(words) - 2):
        if 0 < words[i + 1] == words[i + 2] and blob(words[i], words[i + 1]) is not None:
            slices[base + 8 * i] = (words[i], words[i + 1])

    def unmask(s, k):
        return bytes(c ^ k[i % len(k)] for i, c in enumerate(s))

    def string_list(hdr, k):
        ptr, n = hdr
        arr = blob(ptr, 24 * n)
        if arr is None:
            return None
        out = []
        for j in range(n):
            p, ln, cap = struct.unpack_from('<QQQ', arr, 24 * j)
            s = blob(p, ln) if ln == cap else None
            if s is None:
                return None
            out.append(unmask(s, k))
        return out

    for a, (pa, na) in slices.items():
        if na != 32 or slices.get(a + 32, (0, 0))[1] != 32:
            continue
        mask, stego = blob(pa, 32), blob(slices[a + 32][0], 32)
        path_hdr = slices.get(a + 64)
        if not path_hdr:
            continue
        path = blob(*path_hdr)
        c = mask[0] ^ path[0] ^ ord('/')
        k = bytes(m ^ ((i + c) & 0xff) for i, m in enumerate(mask))
        path = unmask(path, k)
        if not re.fullmatch(rb'/[!-~]+\.png', path):
            continue
        hosts = mirrors = None
        for h in (a + 96, a + 128):
            items = string_list(slices[h], k) if h in slices else None
            if items and all(HOST.fullmatch(x) for x in items):
                hosts = [x.decode() for x in items]
            elif items and all(URL.fullmatch(x) for x in items):
                mirrors = [x.decode() for x in items]
        if hosts is None or mirrors is None:
            continue
        return {
            'stego_key': base64.b64encode(unmask(stego, k)).decode(),
            'relay_path': path.decode(),
            'relay_domains': hosts,
            'mirrors': mirrors,
        }
    sys.exit('sota-actualizer: discovery settings not found; unsupported version')


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('package', nargs='?', help='Sota Connect .deb or libninelives.so')
    ap.add_argument('--actualizer', help='sota-actualizer binary or its .ipk')
    ap.add_argument('-o', '--output', default='brand.json')
    args = ap.parse_args()
    if not args.package and not args.actualizer:
        ap.error('give a client package, --actualizer, or both')
    try:
        out = json.load(open(args.output))
    except FileNotFoundError:
        out = {}
    if args.package:
        brand = decrypt_brand(read_member(args.package, 'libninelives.so'))
        ident = brand.get('identity') or {}
        if not ident.get('autograph'):
            sys.exit('this release has no request-signing secret')
        out.update({k: ident.get(k) for k in ('release_id', 'autograph', 'response_key',
                                               'request_signing', 'install_identity', 'seal_offer')})
    if args.actualizer:
        out['actualizer'] = actualizer_conf(read_member(args.actualizer, 'sota-actualizer'))
    fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w') as f:
        json.dump(out, f, indent=1)
        f.write('\n')
    done = [f"release {out['release_id']}"] if args.package else []
    if args.actualizer:
        done.append(f"API discovery ({len(out['actualizer']['relay_domains'])} relay hosts, "
                    f"{len(out['actualizer']['mirrors'])} mirrors)")
    print(f"wrote {args.output}: {', '.join(done)}")


if __name__ == '__main__':
    main()
