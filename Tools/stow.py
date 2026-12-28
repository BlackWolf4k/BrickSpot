#!/usr/bin/env python3
"""Copies a folder with working files to the other computer, so that they do not have to stay on this Mac.

    Tools/stow.py <folder> [<name>]     to claude/<name> next to the shelves of `Config/storage.json`; the name is today's date if there is none
    Tools/stow.py --list [<name>]       what is there
    Tools/stow.py --fetch <name> <archive> <folder>     brings one archive back and unpacks it

Every large subfolder becomes one compressed archive, everything small goes into `small.tar.gz`: tens of thousands of single files would take SFTP
hours. Each archive is read back, and every file in it is compared with the original. `contents.txt` lists them all. Nothing is removed here: that is
left to whoever has seen that everything arrived.
"""
import concurrent.futures, datetime, hashlib, json, os, pathlib, shutil, subprocess, sys, tarfile, tempfile, time

# From how many megabytes on a subfolder gets an archive of its own, and how many archives are made at the same time.
LARGE, AT_ONCE = 5, 3

PLACE = json.loads((pathlib.Path(__file__).resolve().parent.parent / 'Config/storage.json').read_text())
ROOT = PLACE['path'].rstrip('/') + '/claude'


def sftp(*commands):
    """A `-` in front of a command means that it may fail."""
    r = subprocess.run(['sftp', '-q', '-o', 'ConnectTimeout=60', '-b', '-', PLACE['host']], input='\n'.join(commands) + '\n', capture_output=True, text=True)
    if r.returncode: raise SystemExit('The other computer says: ' + (r.stderr.strip().splitlines() or ['nothing'])[-1])
    return [l for l in r.stdout.splitlines() if not l.startswith('sftp>')]


def size(p): return p.lstat().st_size if p.is_symlink() or not p.is_dir() else sum(f.lstat().st_size for f in p.rglob('*') if f.is_symlink() or f.is_file())


def digest(file):
    h = hashlib.sha256()
    while part := file.read(1 << 20): h.update(part)
    return h.hexdigest()


def everything(folder, entries):
    """All that lies in these entries of a folder, by its path."""
    out = {}
    for e in entries:
        for p in [folder / e, *((folder / e).rglob('*') if (folder / e).is_dir() and not (folder / e).is_symlink() else [])]: out[str(p.relative_to(folder))] = p
    return out


def compared(archive, folder, entries):
    """Whether an archive holds exactly what lies in the folder; returns a line for each file."""
    here, lines = everything(folder, entries), []
    with tarfile.open(archive, 'r|gz') as t:
        for m in t:
            name = m.name.rstrip('/').removeprefix('./'); p = here.pop(name, None)
            if p is None: raise SystemExit(f'{archive.name} has something that is not here: {name}')
            if m.issym(): same, what = p.is_symlink() and os.readlink(p) == m.linkname, '-> ' + m.linkname
            elif m.isdir(): same, what = p.is_dir(), None
            else:
                # The second of two hard links to a file has no content of its own.
                own = digest(p.open('rb')); same, what = (True if m.islnk() else digest(t.extractfile(m)) == own), f'{own} {p.stat().st_size}'
            if not same: raise SystemExit(f'{archive.name} differs: {name}')
            if what: lines.append(f'{name}\t{what}')
    if here: raise SystemExit(f'{archive.name} lacks {len(here)} things, such as {next(iter(here))}')
    return lines


def main():
    a = sys.argv[1:]
    if not a or a[0] in ('-h', '--help'): return print(__doc__)
    if a[0] == '--list': return print('\n'.join(sftp(f'ls -la "{ROOT}/{a[1] if len(a) > 1 else ""}"')))
    if a[0] == '--fetch':
        with tempfile.TemporaryDirectory() as d:
            sftp(f'get "{ROOT}/{a[1]}/{a[2]}" "{d}/archive"'); pathlib.Path(a[3]).mkdir(parents=True, exist_ok=True)
            return subprocess.run(['tar', '-xzf', d + '/archive', '-C', a[3]], check=True) and None
    folder, name = pathlib.Path(a[0]).resolve(), a[1] if len(a) > 1 else datetime.date.today().isoformat(); start = time.time()
    work = pathlib.Path(tempfile.mkdtemp(prefix='.stow-', dir=folder))
    try:
        sizes = {p.name: size(p) for p in folder.iterdir() if p != work}; large = [n for n in sizes if sizes[n] > LARGE * 1e6 and (folder / n).is_dir()]
        jobs = sorted([(n, [n]) for n in large], key=lambda j: -sizes[j[0]]) + [('small', sorted(set(sizes) - set(large)))]
        print(f'{len(sizes)} entries, {sum(sizes.values()) / 1e9:.2f} GB, in {len(jobs)} archives', flush=True); target = f'{ROOT}/{name}'; sftp(f'-mkdir "{ROOT}"', f'-mkdir "{target}"')
        def move(job):
            title, entries = job; file = work / (title + '.tar.gz'); back = work / (title + '.back.tar.gz'); began = time.time()
            subprocess.run(['nice', 'tar', '--no-mac-metadata', '--no-xattrs', '--options', 'gzip:compression-level=1', '-czf', str(file), '-C', str(folder), '--', *entries], check=True)
            there = f'{target}/{file.name}'; sftp(f'put "{file}" "{there}.part"', f'-rm "{there}"', f'rename "{there}.part" "{there}"', f'get "{there}" "{back}"')
            lines, packed = compared(back, folder, entries), file.stat().st_size; file.unlink(); back.unlink()
            print(f'{title}: {sum(sizes[e] for e in entries) / 1e6:.0f} MB, {packed / 1e6:.0f} MB packed, {len(lines)} files, all the same there, {time.time() - began:.0f} s', flush=True)
            return packed, lines
        with concurrent.futures.ThreadPoolExecutor(AT_ONCE) as pool: done = list(pool.map(move, jobs))
        lines = [f'{t}.tar.gz\t{l}' for (t, _), (_, ls) in zip(jobs, done) for l in ls]; (work / 'contents.txt').write_text('\n'.join(lines) + '\n')
        sftp(f'put "{work}/contents.txt" "{target}/contents.txt"')
        print(f'{len(lines)} files are at {target}, {sum(p for p, _ in done) / 1e9:.2f} GB packed, after {time.time() - start:.0f} s. They may be removed here.')
    finally: shutil.rmtree(work)


if __name__ == '__main__': main()
