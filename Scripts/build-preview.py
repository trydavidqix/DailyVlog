"""Bundle the Daily Vlog interactive walkthrough into one offline HTML file."""
import base64
import html
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
folder = root / 'Docs/Preview'


def read(name):
    return (folder / name).read_text(encoding="utf-8")


def bundle():
    doc = read("index.html")
    icon = root / "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    data = base64.b64encode(icon.read_bytes()).decode("ascii")
    css = read("camera.css").replace("../Images/DailyVlog-Icon.png", "data:image/png;base64," + data)
    head = "<title>Daily Vlog · AppCam interativo</title>\n<style>\n" + css + read("studio.css") + read("glass.css") + "</style>"
    doc = doc[:doc.index("<title>")] + head + doc[doc.index("</head>"):]
    doc = doc[:doc.index("<aside>")] + read("studio-nav.html") + doc[doc.index('<main id="phone"'):]
    doc = doc.replace('<main id="phone"', '<main aria-label="Simulador Daily Vlog" id="phone"')
    notices = (root / "Resources/ThirdPartyNotices.txt").read_text(encoding="utf-8")
    scripts = "".join("<script>\n" + re.sub(r"</script", r"<\\/script", read(name), flags=re.I)
                      + "\n</script>\n" for name in ("motion.js", "coast.js", "camera.js", "studio.js"))
    for image in ("selfie", "coast"):
        data = base64.b64encode((folder / (image + ".jpg")).read_bytes()).decode("ascii")
        scripts = scripts.replace("@" + image + "@", "data:image/jpeg;base64," + data)
    doc = doc.replace("</body>", '<template id="notices">' + html.escape(notices + '\n' + read("MOTION-LICENSE.md"))
                      + "</template>\n" + scripts + "</body>")
    assert not re.search(r'<(?:script|link)\b[^>]*\b(?:src|href)=', doc, re.I)
    result = folder / "AppCam.html"
    result.write_text(doc, encoding="utf-8", newline="\n")
    print(f"{result.name} · {result.stat().st_size:,} bytes")


if __name__ == "__main__":
    bundle()
