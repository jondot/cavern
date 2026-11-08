"""Checks that an exported Windows .exe carries Cavern's icon and version info (PE resources).
Usage: python3 tools/check_exe_icon.py build/windows/Cavern.exe [branding/icon.ico]
Needs `pip install pefile`. Exits 1 when the icon group or the expected sizes are missing."""
import struct
import sys

import pefile

exe = sys.argv[1]
ico = sys.argv[2] if len(sys.argv) > 2 else "branding/icon.ico"
pe = pefile.PE(exe, fast_load=True)
pe.parse_data_directories(directories=[pefile.DIRECTORY_ENTRY["IMAGE_DIRECTORY_ENTRY_RESOURCE"]])

icons, groups = {}, []
for t in pe.DIRECTORY_ENTRY_RESOURCE.entries:
    for e in t.directory.entries:
        for lang in e.directory.entries:
            data = pe.get_data(lang.data.struct.OffsetToData, lang.data.struct.Size)
            if t.id == pefile.RESOURCE_TYPE["RT_ICON"]:
                icons[e.id] = data
            elif t.id == pefile.RESOURCE_TYPE["RT_GROUP_ICON"]:
                groups.append(data)
            elif t.id == pefile.RESOURCE_TYPE["RT_VERSION"]:
                text = data.decode("utf-16-le", "ignore")
                for key in ("ProductName", "ProductVersion", "FileDescription"):
                    i = text.find(key)
                    if i >= 0:
                        print(f"{key}: {text[i + len(key):].lstrip(chr(0)).split(chr(0))[0]}")

if not groups:
    print("FAIL: no icon group in", exe)
    sys.exit(1)
# group entries: width, height, colours, reserved, planes, bpp, bytes, id  (GRPICONDIRENTRY)
_, _, n = struct.unpack_from("<HHH", groups[0], 0)
sizes = []
for i in range(n):
    w, h, _, _, _, _, size, rid = struct.unpack_from("<BBBBHHIH", groups[0], 6 + i * 14)
    sizes.append((w or 256, size, icons.get(rid, b"")))

# compare the embedded images with the .ico we built (ICONDIRENTRY: same layout, offset instead of id)
want = open(ico, "rb").read()
_, _, m = struct.unpack_from("<HHH", want, 0)
ours = {}
for i in range(m):
    w, h, _, _, _, _, size, off = struct.unpack_from("<BBBBHHII", want, 6 + i * 16)
    ours[w or 256] = want[off:off + size]
same = sum(1 for w, _, img in sizes if ours.get(w) == img)
print("icon sizes in exe:", sorted(w for w, _, _ in sizes), f"- {same}/{len(sizes)} identical to {ico}")
sys.exit(0 if same == len(sizes) and len(sizes) >= len(ours) else 1)
