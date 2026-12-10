#!/usr/bin/env python3
"""Teach the production installer plugin release classification (one-time).

The plugin labelled whatever the beta registry entry held as "Beta N", so a
stable release delivered to beta subscribers would read "Zag Store 1.0.1
Beta 10". After this change the website offers the stable entry when one is
approved, and prints "Beta N" only for a release classified as a beta.
Registry entries without a classification keep their old meaning (the beta
entry is a beta), so the current Beta 9 page renders byte for byte the same.

    plugin.py check     read-only: every replacement matches exactly once,
                        php -l passes, the rendered block is unchanged
                        (the trial copy lives in a private temporary
                        directory, never in the web root)
    plugin.py apply     the same, then backup and atomic replacement
    plugin.py restore --record DIR
"""
import argparse, fcntl, hashlib, os, shutil, socket, subprocess, sys, tempfile
from pathlib import Path

SITE = Path('/var/www/zagstore.app'); PLUGIN = SITE/'public/wp-content/plugins/zagstore-byoc-installer'
PHP_FILE = PLUGIN/'zagstore-byoc-installer.php'; WP = 'zagwp-prod'
RECORDS = Path('/var/backups/zagstore-production-releases'); LOCK = '/run/lock/zag-production-byoc-migration.lock'
RENDER = r'''function add_action(...$a) {} function add_filter(...$a) {} function add_shortcode(...$a) {} function esc_html($s) {return htmlspecialchars($s, ENT_QUOTES, 'UTF-8');} define('ABSPATH',$argv[1]); require $argv[2]; echo zag_byoc_version_block();'''

REPLACEMENTS = [
    ("        $approved[$channel] = ['version' => $version, 'build' => $build, 'beta' => $beta, 'released' => $entry['released'] ?? null];\n",
     "        // Classification is what the release is; the channel is who receives it.\n"
     "        // Entries from before classification existed: the beta entry is a beta.\n"
     "        $classification = $entry['classification'] ?? ($channel === 'beta' ? 'beta' : 'stable');\n"
     "        if ($classification !== 'stable' && $classification !== 'beta') { continue; }\n"
     "        $approved[$channel] = ['version' => $version, 'build' => $build, 'beta' => $beta, 'classification' => $classification, 'released' => $entry['released'] ?? null];\n"),
    ("    $release = $channels['beta'] ?? $channels['stable'] ?? null;\n",
     "    // The website offers the stable release whenever one is approved.\n"
     "    $release = $channels['stable'] ?? $channels['beta'] ?? null;\n"),
    ("        . (isset($channels['beta']) ? ' Beta ' . (int) $release['beta'] : '') . '</strong><small>Build '\n",
     "        . ($release['classification'] === 'beta' ? ' Beta ' . (int) $release['beta'] : '') . '</strong><small>Build '\n"),
]


def require(ok, msg):
    if not ok: raise RuntimeError(msg)


def sha(p):
    with open(p, 'rb') as f: return hashlib.file_digest(f, 'sha256').hexdigest()


def render(php_file):
    return subprocess.run(['runuser', '-u', WP, '--', 'php', '-r', RENDER, str(SITE/'public') + '/', str(php_file)],
                          check=True, stdout=subprocess.PIPE, text=True).stdout


def candidate():
    text = PHP_FILE.read_text()
    for old, new in REPLACEMENTS:
        require(text.count(old) == 1, 'Live plugin differs from the reviewed copy: ' + old.strip()[:70])
        text = text.replace(old, new, 1)
    return text


def staged(text, directory=PLUGIN):
    """A copy with the live file's mode and owner. Beside the live file it can
    replace it atomically; the version block only depends on ABSPATH, so a
    trial copy can live anywhere."""
    fd, tmp = tempfile.mkstemp(prefix='.zag-plugin-check-', suffix='.php', dir=directory)
    with os.fdopen(fd, 'w') as f: f.write(text)
    subprocess.run(['cp', '--attributes-only', '--preserve=mode,ownership', str(PHP_FILE), tmp], check=True)
    return Path(tmp)


def check():
    st = PHP_FILE.lstat(); require(PHP_FILE.is_file() and not PHP_FILE.is_symlink() and st.st_uid == 0 and not st.st_mode & 0o022, 'Unsafe plugin file')
    text = candidate()
    private = Path(tempfile.mkdtemp(prefix='zag-plugin-check-')); private.chmod(0o711)
    tmp = staged(text, private)
    try:
        subprocess.run(['php', '-l', str(tmp)], check=True, stdout=subprocess.DEVNULL)
        before, after = render(PHP_FILE), render(tmp)
        require(before == after, 'The rendered version block would change for the current registry')
        print('PASS: plugin change applies exactly; php -l passes; current page unchanged:', ' '.join(before.split())[:160], flush=True)
    finally: shutil.rmtree(private)
    return text


def apply():
    text = check(); old = sha(PHP_FILE)
    RECORDS.mkdir(mode=0o700, exist_ok=True)
    r = Path(tempfile.mkdtemp(prefix='plugin-classification-', dir=RECORDS)); r.chmod(0o700)
    subprocess.run(['cp', '--preserve=all', str(PHP_FILE), str(r/'zagstore-byoc-installer.php')], check=True)
    require(sha(r/'zagstore-byoc-installer.php') == old, 'Backup mismatch')
    require(input('Type UPDATE INSTALLER PLUGIN to replace the live plugin file: ').strip() == 'UPDATE INSTALLER PLUGIN', 'Cancelled')
    require(sha(PHP_FILE) == old, 'Plugin changed meanwhile')
    tmp = staged(text)
    try: os.replace(tmp, PHP_FILE)
    finally: tmp.unlink(missing_ok=True)
    print('PASS: plugin updated. Record:', r, flush=True)


def restore(record):
    backup = Path(record)/'zagstore-byoc-installer.php'; require(backup.is_file(), 'Missing backup')
    tmp = staged(backup.read_text())
    try: os.replace(tmp, PHP_FILE)
    finally: tmp.unlink(missing_ok=True)
    require(sha(PHP_FILE) == sha(backup), 'Restore verification failed'); print('PASS: plugin restored from', record)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('mode', choices=['check', 'apply', 'restore']); ap.add_argument('--record')
    a = ap.parse_args()
    require(os.geteuid() == 0 and socket.gethostname().split('.')[0] == 'zagstore-prod-01', 'Wrong host/user')
    with open(LOCK, 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        {'check': check, 'apply': apply}.get(a.mode, lambda: restore(a.record))()


if __name__ == '__main__':
    main()
