"""Put the language files into a built APK and sign it again.

Usage: python make_release_apk.py APP.apk LANGUAGE_FILES.zip OUT.apk KEYSTORE.jks PASSWORD
PASSWORD says where apksigner finds it: env:NAME or file:PATH, never the password itself.
The zip is stored as assets/language-files.zip; the app unpacks it on its first start (LanguageFiles.kt).
Needs the Android build tools (apksigner) and Java: set BUILD_TOOLS and JAVA_HOME.
"""
import os, shutil, struct, subprocess, sys, zipfile

apk, files, out, keystore, password = sys.argv[1:6]
assert password.startswith(('env:', 'file:'))
tools, java = os.environ['BUILD_TOOLS'], os.path.join(os.environ['JAVA_HOME'], 'bin', 'java')
tmp = out + '.unsigned'
data = open(apk, 'rb').read()
end = data.rindex(b'PK\x05\x06')
directory = struct.unpack('<I', data[end + 16:end + 20])[0]
start = directory
if data[directory - 16:directory] == b'APK Sig Block 42':  # leave the old signature out
    start = directory - struct.unpack('<Q', data[directory - 24:directory - 16])[0] - 8
with open(tmp, 'wb') as f:
    f.write(data[:start] + data[directory:end + 16] + struct.pack('<I', start) + data[end + 20:])
with zipfile.ZipFile(tmp, 'a', zipfile.ZIP_STORED) as z:
    assert 'assets/language-files.zip' not in z.namelist()
    z.write(files, 'assets/language-files.zip')
subprocess.run([java, '-jar', os.path.join(tools, 'lib', 'apksigner.jar'), 'sign', '--ks', keystore,
                '--ks-pass', password, '--key-pass', password,
                '--v1-signing-enabled', 'false', '--out', out, tmp], check=True)
os.remove(tmp)
size = os.path.getsize(out)
print(f'{out}: {size:,} bytes' + ('' if size < 2**31 else ' - TOO BIG for GitHub (2 GiB)'))
