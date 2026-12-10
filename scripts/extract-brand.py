#!/usr/bin/env python3
"""Extract the request-signing values from your own Sota Connect Linux client.

Usage: extract-brand.py sota-connect.deb|libninelives.so [-o brand.json]

The client library carries an encrypted per-release configuration. This
script finds it, decrypts it the way the library does at startup
(XChaCha20-Poly1305), and writes the three values luci-app-sota needs:
release_id, autograph (request-signing secret) and response_key. Copy the
result to the router as /etc/sota/brand.json with mode 600. The script holds
no secrets itself and never touches the network.
"""
import argparse
import io
import json
import os
import re
import struct
import sys
import tarfile


def read_lib(path):
    data = open(path, 'rb').read()
    if data[:4] == b'\x7fELF':
        return data
    if not data.startswith(b'!<arch>\n'):
        sys.exit('not a .deb or ELF file')
    pos = 8
    while pos + 60 <= len(data):
        name = data[pos:pos + 16].strip().decode()
        size = int(data[pos + 48:pos + 58])
        body = data[pos + 60:pos + 60 + size]
        pos += 60 + size + (size & 1)
        if name.startswith('#1/'):
            n = int(name[3:])
            name, body = body[:n].rstrip(b'\0').decode(), body[n:]
        name = name.rstrip('/')
        if name.startswith('data.tar'):
            if name.endswith('.zst'):
                sys.exit('zstd data archive: unpack the .deb and pass libninelives.so')
            with tarfile.open(fileobj=io.BytesIO(body)) as t:
                for m in t.getmembers():
                    if m.name.endswith('/libninelives.so'):
                        return t.extractfile(m).read()
    sys.exit('libninelives.so not found in the package')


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


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('package')
    ap.add_argument('-o', '--output', default='brand.json')
    args = ap.parse_args()
    brand = decrypt_brand(read_lib(args.package))
    ident = brand.get('identity') or {}
    out = {k: ident.get(k) for k in ('release_id', 'autograph', 'response_key')}
    if not out['autograph']:
        sys.exit('this release has no request-signing secret')
    out.update({k: ident.get(k) for k in ('request_signing', 'install_identity', 'seal_offer')})
    fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w') as f:
        json.dump(out, f, indent=1)
        f.write('\n')
    print(f"wrote {args.output} for release {out['release_id']}")


if __name__ == '__main__':
    main()
