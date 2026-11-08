"""Packs the PNG renders of icon.svg into branding/icon.ico and branding/icon.icns (Pillow).
Usage: python3 tools/pack_icons.py DIR_WITH_icon_<px>.png   (called by tools/make_art.sh)"""
import sys

from PIL import Image

d = sys.argv[1]
ico = [Image.open(f"{d}/icon_{s}.png").convert("RGBA") for s in (256, 128, 64, 48, 32, 16)]
# the sizes Godot writes into the exe; each is its own render (crisper than letting Pillow downscale the 256 px one)
ico[0].save("branding/icon.ico", sizes=[i.size for i in ico], append_images=ico[1:])
Image.open(f"{d}/icon_512.png").convert("RGBA").save("branding/icon.icns")
