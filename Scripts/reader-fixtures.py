#!/usr/bin/env python3
"""Builds small sample books for Reader's self-test: python3 reader-fixtures.py <output-folder>"""
import os, struct, sys, zlib, zipfile

out = sys.argv[1]
os.makedirs(out, exist_ok=True)

def png(w, h, rgb):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")

para = "<p>" + ("The quick brown fox jumps over the lazy dog. " * 40) + "</p>\n"
def chapter(n, title, extra=""):
    body = f"<h1 id='top'>{title}</h1>\n" + "".join(para for _ in range(40)) + extra
    return f"<?xml version='1.0' encoding='utf-8'?><html xmlns='http://www.w3.org/1999/xhtml'><head><title>{title}</title><link rel='stylesheet' href='../style.css'/></head><body>{body}</body></html>"

# EPUB 3 with nav, nested TOC, cover image
with zipfile.ZipFile(os.path.join(out, "sample.epub"), "w") as z:
    z.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
    z.writestr("META-INF/container.xml", "<?xml version='1.0'?><container version='1.0' xmlns='urn:oasis:names:tc:opendocument:xmlns:container'><rootfiles><rootfile full-path='OEBPS/content.opf' media-type='application/oebps-package+xml'/></rootfiles></container>", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("OEBPS/content.opf", """<?xml version='1.0'?><package xmlns='http://www.idpf.org/2007/opf' version='3.0' unique-identifier='id'>
<metadata xmlns:dc='http://purl.org/dc/elements/1.1/'><dc:title>The Sample Book</dc:title><dc:creator>Ada Writer</dc:creator><dc:language>en</dc:language><dc:identifier id='id'>urn:uuid:1</dc:identifier></metadata>
<manifest><item id='nav' href='nav.xhtml' media-type='application/xhtml+xml' properties='nav'/><item id='c1' href='text/ch1.xhtml' media-type='application/xhtml+xml'/><item id='c2' href='text/ch2.xhtml' media-type='application/xhtml+xml'/><item id='c3' href='text/ch3.xhtml' media-type='application/xhtml+xml'/><item id='css' href='style.css' media-type='text/css'/><item id='cover' href='images/cover.png' media-type='image/png' properties='cover-image'/></manifest>
<spine><itemref idref='c1'/><itemref idref='c2'/><itemref idref='c3'/></spine></package>""", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("OEBPS/nav.xhtml", """<?xml version='1.0'?><html xmlns='http://www.w3.org/1999/xhtml' xmlns:epub='http://www.idpf.org/2007/ops'><body><nav epub:type='toc'><ol><li><a href='text/ch1.xhtml'>Chapter One</a></li><li><a href='text/ch2.xhtml'>Chapter Two</a><ol><li><a href='text/ch2.xhtml#top'>Part A</a></li></ol></li><li><a href='text/ch3.xhtml'>Chapter Three</a></li></ol></nav></body></html>""", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("OEBPS/style.css", "body{font-family:serif}", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("OEBPS/images/cover.png", png(120, 180, (200, 60, 60)), compress_type=zipfile.ZIP_STORED)
    z.writestr("OEBPS/text/ch1.xhtml", chapter(1, "Chapter One", "<p>Unique phrase: marmalade sunrise.</p><img src='../images/cover.png' alt='x'/>"), compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("OEBPS/text/ch2.xhtml", chapter(2, "Chapter Two"), compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("OEBPS/text/ch3.xhtml", chapter(3, "Chapter Three", "<script>document.title='hacked'</script><img src='http://example.invalid/pixel.gif'/>"), compress_type=zipfile.ZIP_DEFLATED)

# EPUB 2 with NCX
with zipfile.ZipFile(os.path.join(out, "old.epub"), "w") as z:
    z.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
    z.writestr("META-INF/container.xml", "<?xml version='1.0'?><container version='1.0' xmlns='urn:oasis:names:tc:opendocument:xmlns:container'><rootfiles><rootfile full-path='content.opf' media-type='application/oebps-package+xml'/></rootfiles></container>", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("content.opf", """<?xml version='1.0'?><package xmlns='http://www.idpf.org/2007/opf' version='2.0'><metadata xmlns:dc='http://purl.org/dc/elements/1.1/' xmlns:opf='http://www.idpf.org/2007/opf'><dc:title>Old Style</dc:title><dc:creator>Bob</dc:creator><meta name='cover' content='cov'/></metadata>
<manifest><item id='ncx' href='toc.ncx' media-type='application/x-dtbncx+xml'/><item id='a' href='a.html' media-type='application/xhtml+xml'/><item id='b' href='b.html' media-type='application/xhtml+xml'/><item id='cov' href='cover.png' media-type='image/png'/></manifest><spine toc='ncx'><itemref idref='a'/><itemref idref='b'/></spine></package>""", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("toc.ncx", """<?xml version='1.0'?><ncx xmlns='http://www.daisy.org/z3986/2005/ncx/'><navMap><navPoint id='1'><navLabel><text>Alpha</text></navLabel><content src='a.html'/></navPoint><navPoint id='2'><navLabel><text>Beta</text></navLabel><content src='b.html#x'/><navPoint id='3'><navLabel><text>Beta Child</text></navLabel><content src='b.html#y'/></navPoint></navPoint></navMap></ncx>""", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("a.html", "<html><body><h1>Alpha</h1><p>First.</p></body></html>", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("b.html", "<html><body><h1 id='x'>Beta</h1><p id='y'>Second.</p></body></html>", compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("cover.png", png(60, 90, (20, 90, 200)), compress_type=zipfile.ZIP_STORED)

# CBZ: pages named so natural order differs from alphabetical order
with zipfile.ZipFile(os.path.join(out, "sample.cbz"), "w") as z:
    for n, colour in [(1, (255, 0, 0)), (2, (0, 255, 0)), (10, (0, 0, 255)), (3, (255, 255, 0))]:
        z.writestr(f"page{n}.png", png(200 + n, 300, colour), compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("__MACOSX/._page1.png", b"junk")
    z.writestr("notes.txt", "not an image")
    z.writestr("ComicInfo.xml", "<ComicInfo><Title>Test Issue</Title><Series>Test Series</Series><Number>7</Number><Writer>Cy Writer</Writer><Manga>YesAndRightToLeft</Manga></ComicInfo>", compress_type=zipfile.ZIP_DEFLATED)

# A CBR pretending to be a comic, and a broken zip
open(os.path.join(out, "fake.cbr"), "wb").write(b"Rar!\x1a\x07\x00 not really")
open(os.path.join(out, "broken.epub"), "wb").write(b"PK\x03\x04" + os.urandom(300))
with zipfile.ZipFile(os.path.join(out, "empty-comic.cbz"), "w") as z: z.writestr("readme.txt", "no pages")

# Evil paths inside an epub never reach the disk, but must not resolve either
with zipfile.ZipFile(os.path.join(out, "evil.epub"), "w") as z:
    z.writestr("mimetype", "application/epub+zip")
    z.writestr("META-INF/container.xml", "<container xmlns='urn:oasis:names:tc:opendocument:xmlns:container'><rootfiles><rootfile full-path='../../etc/content.opf'/></rootfiles></container>")

# Minimal 3-page PDF
def pdf(path, pages):
    objs = []
    kids = " ".join(f"{4 + i * 2} 0 R" for i in range(pages))
    objs.append("<< /Type /Catalog /Pages 2 0 R >>")
    objs.append(f"<< /Type /Pages /Kids [{kids}] /Count {pages} >>")
    objs.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    for i in range(pages):
        content = f"BT /F1 24 Tf 72 700 Td (Page {i + 1} of the sample PDF. marmalade) Tj ET"
        objs.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents {5 + i * 2} 0 R /Resources << /Font << /F1 3 0 R >> >> >>")
        objs.append(f"<< /Length {len(content)} >>\nstream\n{content}\nendstream")
    data = b"%PDF-1.4\n"; offsets = []
    for i, o in enumerate(objs):
        offsets.append(len(data)); data += f"{i + 1} 0 obj\n{o}\nendobj\n".encode()
    xref = len(data)
    data += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets: data += f"{off:010d} 00000 n \n".encode()
    data += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    open(path, "wb").write(data)
pdf(os.path.join(out, "sample.pdf"), 3)
print("fixtures in", out)
