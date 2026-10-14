"""Exports each slide to PNG using the installed PowerPoint, for visual QA."""
import os
import sys
import glob
import win32com.client

deck = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else 'DishaDoot-MidSem.pptx')
out = os.path.abspath(sys.argv[2] if len(sys.argv) > 2 else 'render')
os.makedirs(out, exist_ok=True)
for f in glob.glob(os.path.join(out, '*.png')):
    os.remove(f)

app = win32com.client.Dispatch('PowerPoint.Application')
pres = app.Presentations.Open(deck, WithWindow=False)
try:
    pres.Export(out, 'png', 1600, 900)
finally:
    pres.Close()
    app.Quit()

files = sorted(glob.glob(os.path.join(out, '*.PNG')) + glob.glob(os.path.join(out, '*.png')))
print(len(files), 'slides')
for f in files:
    print(f)
