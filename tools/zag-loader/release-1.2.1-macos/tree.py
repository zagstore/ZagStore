import hashlib, os, sys, json
def tree(root):
    out = {}
    for d, dirs, files in os.walk(root):
        for n in sorted(dirs + files):
            p = os.path.join(d, n); rel = os.path.relpath(p, root)
            if os.path.islink(p): out[rel] = 'link:' + os.readlink(p)
            elif os.path.isfile(p): out[rel] = hashlib.sha256(open(p, 'rb').read()).hexdigest() + ':' + oct(os.stat(p).st_mode & 0o777)
            else: out[rel] = 'dir'
        dirs[:] = [x for x in dirs if not os.path.islink(os.path.join(d, x))]
    return out
a, b = tree(sys.argv[1]), tree(sys.argv[2])
print(json.dumps({'only_a': sorted(set(a) - set(b)), 'only_b': sorted(set(b) - set(a)), 'differ': sorted(k for k in a if k in b and a[k] != b[k]), 'count': [len(a), len(b)]}))
