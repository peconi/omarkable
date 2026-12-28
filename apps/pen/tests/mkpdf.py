#!/usr/bin/env python3
# mkpdf.py OUT.pdf: a two-page text PDF (public domain text, Helvetica, no embedded fonts) used as
# the sample document for the PDF annotation tests. SPDX-License-Identifier: MIT
import sys, textwrap

TEXT = [
    ("Pride and Prejudice", 22),
    ("Jane Austen, 1813. Chapter 1 (public domain).", 11),
    ("", 11),
    ("It is a truth universally acknowledged, that a single man in possession of a good fortune, "
     "must be in want of a wife.", 13),
    ("However little known the feelings or views of such a man may be on his first entering a "
     "neighbourhood, this truth is so well fixed in the minds of the surrounding families, that he is "
     "considered the rightful property of some one or other of their daughters.", 13),
    ("\"My dear Mr. Bennet,\" said his lady to him one day, \"have you heard that Netherfield Park is "
     "let at last?\"", 13),
    ("Mr. Bennet replied that he had not.", 13),
    ("\"But it is,\" returned she; \"for Mrs. Long has just been here, and she told me all about it.\"", 13),
    ("Mr. Bennet made no answer.", 13),
    ("\"Do you not want to know who has taken it?\" cried his wife impatiently.", 13),
    ("\"You want to tell me, and I have no objection to hearing it.\"", 13),
    ("This was invitation enough.", 13),
]

def esc(s):
    return s.replace('\\', '\\\\').replace('(', '\\(').replace(')', '\\)')

def page_stream(lines):
    out, y = [], 780
    for text, size in lines:
        wrapped = textwrap.wrap(text, int(95 * 11 / size)) or ['']
        for w in wrapped:
            out.append('BT /F1 %d Tf 60 %d Td (%s) Tj ET' % (size, y, esc(w)))
            y -= int(size * 1.6)
        y -= 6
    return '\n'.join(out).encode('latin-1')

pages = [page_stream(TEXT), page_stream([("Notes", 22), ("", 11), ("(blank page for handwriting)", 11)])]
objs = [b'<< /Type /Catalog /Pages 2 0 R >>', None, b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>']
kids = []
for s in pages:
    objs.append(b'<< /Length %d >>\nstream\n' % len(s) + s + b'\nendstream')
    objs.append(None)
    kids.append(len(objs))
    objs[-1] = (b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R >> >> '
                b'/Contents %d 0 R >>' % (len(objs) - 1))
objs[1] = b'<< /Type /Pages /Kids [' + b' '.join(b'%d 0 R' % k for k in kids) + b'] /Count %d >>' % len(kids)
pdf, offs = bytearray(b'%PDF-1.4\n'), []
for i, o in enumerate(objs, 1):
    offs.append(len(pdf))
    pdf += b'%d 0 obj\n' % i + o + b'\nendobj\n'
x = len(pdf)
pdf += b'xref\n0 %d\n0000000000 65535 f \n' % (len(objs) + 1)
pdf += b''.join(b'%010d 00000 n \n' % o for o in offs)
pdf += b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (len(objs) + 1, x)
open(sys.argv[1], 'wb').write(pdf)
