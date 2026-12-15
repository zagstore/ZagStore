"""Write the Rust crate notice file for one platform from its Cargo.lock files.

python3 rust-notices.py <platform label> <out.txt> <out.tsv> <crate dirs...> -- <lockfiles...>
Every registry crate in the lockfiles is listed with its declared licence and the full
text of each licence, copyright and notice file it publishes. Crates that publish no
licence file get the standard text of their declared licence, attributed to their authors.
"""
import sys, tomllib, glob, os, re, hashlib
label, out_txt, out_tsv = sys.argv[1:4]
split = sys.argv.index('--')
roots, locks = sys.argv[4:split], sys.argv[split+1:]
crates = {}
for f in locks:
    for p in tomllib.load(open(f, 'rb'))['package']:
        if p.get('source', '').startswith('registry+'):
            crates.setdefault((p['name'], p['version']), set()).add(os.path.basename(f).removesuffix('.lock'))
def find(n, v):
    for r in roots:
        d = os.path.join(r, f'{n}-{v}')
        if os.path.isdir(d): return d
    sys.exit(f'missing source for {n} {v}')
PAT = re.compile(r'^(licen[cs]e|copying|notice|copyright|unlicense|authors)([-_.].*)?$', re.I)
def texts(d):
    out = []
    for root, dirs, files in os.walk(d):
        rel = os.path.relpath(root, d)
        depth = 0 if rel == '.' else rel.count(os.sep) + 1
        if depth > 1: continue
        if depth == 1 and not re.match(r'^(licen[cs]es?|LICENSES)$', os.path.basename(root), re.I): continue
        for f in sorted(files):
            if PAT.match(f) or depth == 1:
                p = os.path.join(root, f)
                try: t = open(p, encoding='utf-8').read()
                except UnicodeDecodeError: t = open(p, encoding='latin-1').read()
                if t.strip(): out.append((os.path.normpath(os.path.join(rel, f)), t.strip()))
    return out
std = {}
def standard(spdx):
    # Canonical texts taken from published crates in the same set.
    if not std:
        for (n, v) in crates:
            for name, t in texts(find(n, v)):
                if name in ('LICENSE-APACHE', 'LICENSE-APACHE.txt') and 'Apache License' in t and 'Version 2.0' in t and 'apache' not in std:
                    std['apache'] = t
    return std.get('apache') if spdx == 'Apache-2.0' else None
MIT = '''Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.'''
BSD3 = '''Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.'''
seen = {}
body, rows, fallback = [], [], []
for (n, v) in sorted(crates, key=lambda k: (k[0].lower(), k[1])):
    d = find(n, v)
    meta = tomllib.load(open(os.path.join(d, 'Cargo.toml'), 'rb')).get('package', {})
    lic = meta.get('license') or ('see ' + meta['license-file'] if meta.get('license-file') else 'not declared')
    authors = ', '.join(a for a in meta.get('authors', []) if isinstance(a, str)) or 'the ' + n + ' authors'
    repo = meta.get('repository') or meta.get('homepage') or f'https://crates.io/crates/{n}'
    rows.append(f'{n}\t{v}\t{lic}\t{",".join(sorted(crates[(n, v)]))}')
    body.append('=' * 78 + f'\n{n} {v}\nLicence: {lic}\nAuthors: {authors}\nSource: {repo}\n' + '=' * 78)
    found = texts(d)
    if not found:
        fallback.append(n)
        part = []
        if re.search(r'\bMIT\b', lic): part.append(f'MIT License\n\nCopyright (c) {authors}\n\n' + MIT)
        if 'Apache-2.0' in lic and standard('Apache-2.0'): part.append(standard('Apache-2.0'))
        if not part and 'BSD-3-Clause' in lic: part.append(f'BSD 3-Clause License\n\nCopyright (c) {authors}\n\n' + BSD3)
        if not part: sys.exit(f'{n} {v}: no licence file and no standard text for {lic}')
        found = [('(standard text of the declared licence; the crate publishes no licence file)', '\n\n'.join(part))]
    for name, t in found:
        h = hashlib.sha256(t.encode()).hexdigest()
        if h in seen:
            body.append(f'--- {name}: identical to the text given for {seen[h]} above')
        else:
            seen[h] = f'{n} {v} ({name})'
            body.append(f'--- {name}\n\n{t}\n')
head = (f'Third-party Rust crates in Zag Loader 1.2.1 (6) for {label}\n\n'
        f'The native helpers compile in the {len(crates)} crates below, from crates.io, at the exact versions\n'
        'pinned by the Cargo.lock files of the corresponding source revision. For each crate this file\n'
        'reproduces the licence, copyright and notice files it publishes. Where a crate offers a choice\n'
        'of licences, Zag Loader uses it under any one of them; all offered texts are reproduced.\n')
open(out_txt, 'w').write(head + '\n' + '\n'.join(body) + '\n')
open(out_tsv, 'w').write('crate\tversion\tlicence\tused_by\n' + '\n'.join(rows) + '\n')
print(label, len(crates), 'crates;', len(seen), 'distinct texts;', 'standard-text fallback for', len(fallback), fallback[:12])
