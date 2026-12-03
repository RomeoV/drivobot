"""Usage: python3 tools/mkimage.py BUNDLE OUT.img

Turns a `juliac --bundle` directory into a small ext4 image (label `jlpaint`) for the page:
drops shared libraries the app never loads (found by running it once with LD_DEBUG) and
build-time/doc files, strips the rest, adds the host's glibc under glibc/ and its C.UTF-8
locale under locale/, checks the result renders the same PNG, then mkfs.
"""
import glob, hashlib, os, re, shutil, subprocess, sys, tempfile

bundle, out = os.path.realpath(sys.argv[1]), sys.argv[2]
exe = os.path.join("bin", "jlpaint")
clean_env = {"PATH": "/usr/bin:/bin", "HOME": "/nonexistent"}  # no Julia depot visible, as on the phone

def render(root, png):  # as the page runs it: binary-wrapper libraries loaded lazily, on first use
    lazy = {"JLLWRAPPERS_LAZY": "1", "LD_LIBRARY_PATH": ":".join(sorted(glob.glob(f"{root}/share/julia/artifacts/*/lib")))}
    r = subprocess.run([os.path.join(root, exe), "--png", png], env=clean_env | lazy | {"LD_DEBUG": "libs"},
                       capture_output=True, text=True, check=True)
    return {os.path.realpath(p) for p in re.findall(r"calling init: (\S+)", r.stderr)}

def copy(src, dst):  # artifacts are read-only; strip rewrites the copies
    shutil.copy2(src, dst)
    os.chmod(dst, os.stat(dst).st_mode | 0o200)

tmp = tempfile.mkdtemp()
loaded = render(bundle, f"{tmp}/full.png")
root = f"{tmp}/root"

# The bundle, pruned: drop shared libraries that were never loaded (and symlinks to them),
# and build-time/doc files. Keep everything else: JLLs check that their artifact directories
# exist, and fontconfig reads its config files.
shlib = re.compile(r"\.so(\.\d+)*$")
cruft = re.compile(r"(^|/)(include|share/(man|doc|gtk-doc|info|aclocal|bash-completion|locale)|artifacts/[0-9a-f]+/bin|lib/(pkgconfig|cmake))/|\.(a|la|h)$")
def keep(src, rel):
    if rel == exe:
        return True
    if cruft.search(rel) or (shlib.search(os.path.realpath(src)) and os.path.realpath(src) not in loaded):
        return False
    return not (os.path.islink(src) and not os.path.exists(src))
for dirpath, dirs, files in os.walk(bundle):
    os.makedirs(os.path.join(root, os.path.relpath(dirpath, bundle)), exist_ok=True)
    for f in files:
        src = os.path.join(dirpath, f)
        rel = os.path.relpath(src, bundle)
        if not keep(src, rel):
            continue
        dst = os.path.join(root, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.islink(src):
            os.symlink(os.readlink(src), dst)
        else:
            copy(src, dst)

# glibc: whatever was loaded from outside the bundle, under the names the loader asks for.
os.makedirs(f"{root}/glibc")
for p in sorted(loaded):
    if not p.startswith(bundle + "/"):
        name = os.path.basename(p)
        name = {"ld-linux-aarch64.so.1": name}.get(name, re.sub(r"(\.so\.\d+).*", r"\1", name))
        copy(p, f"{root}/glibc/{name}")
        print("glibc:", name)

# The C.UTF-8 locale (about 400 KiB): glibc needs its data files, and without them Julia warns
# "failed to select UTF-8 encoding, using ASCII". The page sets LOCPATH to it.
shutil.copytree("/usr/lib/locale/C.utf8", f"{root}/locale/C.utf8")

# Drop static symbol tables and debug info; `dlsym` only needs the dynamic symbols that
# --strip-unneeded keeps. The executable itself is left alone.
libs = [os.path.join(d, f) for d, _, fs in os.walk(root) for f in fs
        if shlib.search(f) and not os.path.islink(os.path.join(d, f))]
subprocess.run(["strip", "--strip-unneeded", *libs], check=True)

# The pruned, stripped tree must render the same picture (it finds glibc on the host here).
render(root, f"{tmp}/pruned.png")
digest = lambda f: hashlib.sha256(open(f, "rb").read()).hexdigest()
assert digest(f"{tmp}/full.png") == digest(f"{tmp}/pruned.png"), "pruned bundle renders differently"

size = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(root) for f in fs
           if not os.path.islink(os.path.join(d, f)))
print(f"kept {size >> 20} MiB of {len(loaded)} loaded libraries")
img_mib = int(size * 1.08 / 2**20) + 8  # read-only: no journal, no reserved blocks
if os.path.exists(out):
    os.remove(out)
subprocess.run(["truncate", "-s", f"{img_mib}M", out], check=True)
subprocess.run(["mkfs.ext4", "-q", "-L", "jlpaint", "-O", "^has_journal", "-m", "0", "-d", root, out], check=True)
print(f"{out}: {img_mib} MiB")
