"""Leave the language files out of a finished release APK, or put them back.

The two APKs are over 3 GB, nearly all of it language files that are already on both sides.
  python split_release_apk.py cut  RELEASE.apk OUT      writes OUT.head, OUT.tail and OUT.sha256
  python split_release_apk.py join OUT LANGUAGE_FILES.zip RELEASE.apk   checks the SHA-256
"""
import hashlib, shutil, struct, sys, zipfile

NAME = 'assets/language-files.zip'
BLOCK = 1 << 22


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        while b := f.read(BLOCK):
            h.update(b)
    return h.hexdigest()


if sys.argv[1] == 'cut':
    apk, out = sys.argv[2:4]
    with zipfile.ZipFile(apk) as z:
        entry = z.getinfo(NAME)
    assert entry.compress_type == zipfile.ZIP_STORED
    with open(apk, 'rb') as f:
        f.seek(entry.header_offset)
        name, extra = struct.unpack('<HH', f.read(30)[26:30])
        start = entry.header_offset + 30 + name + extra
        f.seek(0)
        open(out + '.head', 'wb').write(f.read(start))
        f.seek(start + entry.file_size)
        open(out + '.tail', 'wb').write(f.read())
    open(out + '.sha256', 'w').write(sha256(apk))
else:
    out, files, apk = sys.argv[2:5]
    with open(apk, 'wb') as f:
        for part in (out + '.head', files, out + '.tail'):
            with open(part, 'rb') as g:
                shutil.copyfileobj(g, f, BLOCK)
    assert sha256(apk) == open(out + '.sha256').read().strip(), 'The joined APK is not the signed one'
    print('Same as the signed APK:', apk)
