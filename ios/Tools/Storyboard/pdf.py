"""Build the portable, linked PDF from the same checked data as the offline reader."""
from dataclasses import dataclass
import json
from pathlib import Path
import subprocess
import sys

from PIL import Image, ImageOps
from reportlab.lib.colors import HexColor
from reportlab.lib.pagesizes import A4, landscape
from reportlab.lib.utils import ImageReader, simpleSplit
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen.canvas import Canvas

HERE = Path(__file__).resolve().parent
IOS = HERE.parents[1]
ASSETS = IOS / "Storyboard" / "assets"
IMAGES = IOS / "Storyboard" / "images"
PAGE = landscape(A4)
WIDTH, HEIGHT = PAGE
MARGIN = 40
INK = "#16232d"
MUTED = "#495964"
LINE = "#d9dedb"
PAPER = "#fcfbf7"
HONEY = "#f4b65a"
AMBER = "#974708"
WHITE = "#ffffff"


def load_chapters():
    result = subprocess.run(["node", str(HERE / "validate.mjs"), "--json"],
                            check=True, stdout=subprocess.PIPE, text=True)
    return json.loads(result.stdout)


def source(frame):
    if not frame:
        return "Flow diagram"
    return "UI test" if frame.startswith("test-") else "SwiftUI preview"


def tidy(text):
    return text.replace("→", "›").replace("–", "-").replace("—", "-")


@dataclass
class Entry:
    name: str
    caption: str
    group: dict
    screen: dict | None = None
    photos: list | None = None


def plan(chapters):
    """Plan all page numbers before drawing links. Render every distinct capture once."""
    pages = [Entry("cover", "", {}), Entry("index", "", {})]
    primary = {s["images"][0] for group in chapters for s in group["screens"] if s["images"]}
    already = set(primary)
    for n, group in enumerate(chapters, 1):
        group["number"] = f"{n:02}"
        group["id"] = f"chapter-{n}"
        pages.append(Entry(group["id"], group["number"], group))
        extras = []
        for i, screen in enumerate(group["screens"], 1):
            screen["code"] = f"{n:02}.{i:02}"
            pages.append(Entry(screen["id"], screen["code"], group, screen))
            for key in screen["images"][1:]:
                if key not in already:
                    extras.append((screen, key))
                    already.add(key)
        for start in range(0, len(extras), 3):
            plates = extras[start:start + 3]
            pages.append(Entry(f"plates-{n}-{start}", group["number"], group, photos=plates))
    return pages


class Book:
    def __init__(self, path, chapters):
        for style, name in (("Body", "regular"), ("Bold", "bold")):
            pdfmetrics.registerFont(TTFont(style, str(ASSETS / f"atkinson_hyperlegible_{name}.ttf")))
        self.pdf = Canvas(str(path), pagesize=PAGE, pageCompression=1, invariant=1)
        self.pdf.setTitle("Ibis Wallet | iOS storyboard")
        self.pdf.setAuthor("Ibis Wallet")
        self.pdf.setSubject("Screens, options and navigation for iOS 1.0, build 25")
        self.groups = chapters
        self.pages = plan(chapters)
        self.lookup = {entry.name: number for number, entry in enumerate(self.pages, 1)}
        assert len(self.lookup) == len(self.pages)
        self.screens = [s for group in chapters for s in group["screens"]]
        self.photos = {}
        for page in self.pages:
            if page.screen and page.screen["images"]:
                self.photos.setdefault(page.screen["images"][0], page.name)
            for _, key in page.photos or []:
                self.photos[key] = page.name
        self.current = 0

    def fill(self, color):
        self.pdf.setFillColor(HexColor(color))

    def text(self, x, y, value, size=11, color=INK, bold=False, align="left"):
        self.fill(color)
        self.pdf.setFont("Bold" if bold else "Body", size)
        draw = {"left": self.pdf.drawString, "center": self.pdf.drawCentredString,
                "right": self.pdf.drawRightString}[align]
        draw(x, HEIGHT - y, tidy(str(value)))

    def link(self, name, left, top, width, height):
        assert name in self.lookup, name
        self.pdf.linkRect("", name, (left, HEIGHT - top - height, left + width, HEIGHT - top), thickness=0)

    def bar(self, x, y, width, height, color, radius=0):
        self.fill(color)
        self.pdf.roundRect(x, HEIGHT - y - height, width, height, radius, stroke=0, fill=1)

    def photo(self, key, x, top, width, height):
        path = IMAGES / f"{key}.png"
        # Use the displayed orientation and let ReportLab identify images by
        # their pixels. Absolute filenames would vary between checkouts.
        with Image.open(path) as image:
            upright = ImageOps.exif_transpose(image)
            w, h = upright.size
            ratio = min(width / w, height / h)
            dw, dh = ratio * w, ratio * h
            left = x + (width - dw) / 2
            y = HEIGHT - top - (height + dh) / 2
            self.pdf.drawImage(ImageReader(upright), left, y, dw, dh, mask="auto")

    def header(self, chapter=None):
        self.text(MARGIN, 30, "IBIS WALLET     /     iOS STORYBOARD", 10, INK, True)
        if chapter:
            self.text(WIDTH / 2, 30, chapter["number"] + "   " + chapter["title"], 10, AMBER, True, "center")
            self.link(chapter["id"], WIDTH / 2 - 98, 13, 196, 24)
        self.text(WIDTH - MARGIN, 30, "Contents    /    02", 10, AMBER, True, "right")
        self.link("index", WIDTH - MARGIN - 105, 13, 105, 24)
        self.bar(MARGIN, 41, WIDTH - 2 * MARGIN, .8, LINE)

    def footer(self):
        y = HEIGHT - 25
        self.bar(MARGIN, y - 17, WIDTH - 2 * MARGIN, .8, LINE)
        self.text(MARGIN, y, "For reference only. Never pay an address or QR code shown here.", 9.5, MUTED)
        self.text(WIDTH - MARGIN, y, f"{self.current:03}   /   {len(self.pages):03}", 10, INK, True, "right")

    def cover(self):
        self.bar(0, 0, WIDTH, HEIGHT, INK)
        self.text(53, 59, "iOS     /     VERSION 1.0     /     BUILD 25", 12, HONEY, True)
        self.text(52, 209, "Ibis Wallet", 72, WHITE, True)
        self.text(55, 267, "iOS storyboard", 37, HONEY, True)
        self.text(57, 310, "Follow a payment, trace a setting or find a recovery step.", 15, WHITE)
        self.fill(HONEY)
        self.pdf.circle(633, HEIGHT - 221, 110, fill=1, stroke=0)
        self.pdf.setStrokeColor(HexColor("#94744a"))
        self.pdf.circle(633, HEIGHT - 221, 127, fill=0, stroke=1)
        self.pdf.drawImage(ImageReader(str(ASSETS / "ibis_flying.png")), 489, HEIGHT - 362,
                           293, 288, preserveAspectRatio=True, mask="auto")
        self.bar(55, 368, 165, 42, HONEY, 21)
        self.text(137, 395, "Open contents  ›", 14, INK, True, "center")
        self.link("index", 55, 368, 165, 42)
        self.bar(54, 479, WIDTH - 108, .7, "#495a67")
        stats = [(len(self.groups), "chapters"), (len(self.screens), "screens and states"),
                 (sum(len(s["options"]) for s in self.screens), "control entries"), (len(self.photos), "captures")]
        for x, (number, title) in zip((56, 205, 432, 644), stats):
            self.text(x, 524, number, 23, HONEY, True)
            self.text(x, 546, title, 12, WHITE)

    def index(self):
        self.header()
        self.text(MARGIN, 94, "Choose a chapter", 34, INK, True)
        self.text(MARGIN, 122, "Each chapter opens a linked screen list. Select the chapter name on any page to return.", 13, MUTED)
        for pos, group in enumerate(self.groups):
            x = MARGIN + (pos // 7) * 396
            y = 159 + (pos % 7) * 42
            self.bar(x, y, 363, .65, LINE)
            self.text(x, y + 26, group["number"], 11, AMBER, True)
            self.text(x + 33, y + 26, group["title"], 15, INK, True)
            self.text(x + 360, y + 26, f'{self.lookup[group["id"]]:03}  ›', 12, AMBER, True, "right")
            self.link(group["id"], x, y, 362, 42)
        self.bar(MARGIN, 469, WIDTH - 2 * MARGIN, 66, "#f5ebd7", 9)
        self.text(MARGIN + 15, 489, "Reading the evidence", 12, INK, True)
        self.text(MARGIN + 15, 506, "UI tests operate Ibis in a simulator. SwiftUI previews use the app’s actual views with synthetic data.", 11, INK)
        self.text(MARGIN + 15, 522, "Diagrams describe conditional states and private steps. Hardware and live services still need separate testing.", 11, INK)
        self.footer()

    def chapter(self, group):
        self.header()
        self.bar(MARGIN, 69, 245, 455, INK, 15)
        self.text(61, 108, "CHAPTER   /   " + group["number"], 11, HONEY, True)
        y = 159
        for line in simpleSplit(group["title"], "Bold", 29, 205):
            self.text(60, y, line, 29, WHITE, True)
            y += 33
        for line in simpleSplit(tidy(group["intro"]), "Body", 14, 199):
            self.text(61, y + 12, line, 14, WHITE)
            y += 19
        self.text(61, 468, f'{len(group["screens"])} screens and states', 12, HONEY, True)
        self.text(61, 491, "Select a title to open its page.", 11, WHITE)
        rows = group["screens"]
        step = min(43, 456 / len(rows))
        for index, row in enumerate(rows):
            top = 69 + index * step
            y = top + step / 2 + 4
            self.bar(316, top, 484, .65, LINE)
            self.text(316, y, row["code"], 10, AMBER, True)
            self.text(369, y, row["title"], 12.5, INK, True)
            self.text(800, y, f'{self.lookup[row["id"]]:03}  ›', 11, AMBER, True, "right")
            self.link(row["id"], 316, top, 484, step)
        self.footer()

    def gallery(self, entry):
        self.header(entry.group)
        self.text(MARGIN, 79, "Additional views", 24, INK, True)
        n = len(entry.photos)
        space = (WIDTH - MARGIN * 2) / n
        for i, (screen, key) in enumerate(entry.photos):
            x = MARGIN + space * i
            mid = x + space / 2
            self.bar(x + 4, 97, space - 8, 389, "#ecefe9", 10)
            self.photo(key, x + 17, 108, space - 34, 367)
            self.text(mid, 507, screen["code"] + "   " + screen["title"], 10.7, INK, True, "center")
            self.text(mid, 525, f'{source(key)}    /    See page {self.lookup[screen["id"]]}  ›', 10, AMBER, True, "center")
            self.link(screen["id"], x + 4, 97, space - 8, 430)
        self.footer()

    def diagram(self, screen):
        self.bar(MARGIN, 136, 226, 352, INK, 12)
        self.text(57, 166, "FLOW DIAGRAM", 11, HONEY, True)
        labels = [simpleSplit(tidy(action[0]), "Bold", 11, 157) for action in screen["options"]]
        step = min(45, 277 / sum(map(len, labels)))
        top = 188
        for n, lines in enumerate(labels, 1):
            self.bar(57, top - 7, 192, .5, "#4a5760")
            self.text(57, top + 12, f"{n:02}", 10, HONEY, True)
            for i, line in enumerate(lines):
                self.text(83, top + 12 + i * 13, line, 11, WHITE, True)
            top += step * len(lines)

    def format_options(self, screen, size):
        # Reserve room for the destination page alongside the control name.
        rows = []
        for label, detail, *target in screen["options"]:
            heading = simpleSplit(tidy(label), "Bold", size + 1, 396 if target else 452)
            lines = simpleSplit(tidy(detail), "Body", size, 451)
            rows.append((heading, lines, target[0] if target else None))
        note = simpleSplit(tidy(screen.get("note", "")), "Body", size, 462) if screen.get("note") else []
        return rows, note

    def options(self, screen):
        for size in (12, 11.5, 11, 10.5, 10, 9.5, 9):
            rows, note = self.format_options(screen, size)
            leading = size * 1.17
            gap = 2
            note_height = len(note) * leading + 23 if note else 0
            used = note_height + sum((len(head) + len(body)) * leading + gap for head, body, _ in rows)
            pad = min(19, (410 - used) / len(rows))
            if pad >= 6:
                break
        if pad < 4:
            raise ValueError(f'Controls overflow on {screen["id"]}')
        y = 131
        if note:
            self.bar(313, y, 489, note_height - 9, "#f7e9d1", 6)
            for i, line in enumerate(note):
                self.text(325, y + size + 6 + leading * i, line, size, "#673710")
            y += note_height
        for index, (heading, lines, target) in enumerate(rows, 1):
            self.bar(313, y, 489, .6, LINE)
            y += pad / 2
            self.text(313, y + size, f"{index:02}", size - 1, AMBER, True)
            if target:
                self.text(801, y + size, f"p. {self.lookup[target]}  ›", size - 1, AMBER, True, "right")
                self.link(target, 341, y - 2, 462, (len(heading) + len(lines)) * leading + gap + 3)
            for line in heading:
                self.text(341, y + size, line, size + 1, INK, True)
                y += leading
            y += gap
            for line in lines:
                self.text(341, y + size, line, size, MUTED)
                y += leading
            y += pad / 2
        if y > 542:
            raise ValueError(f'Notes overlap footer on {screen["id"]}')

    def screen(self, entry):
        self.header(entry.group)
        screen = entry.screen
        self.text(MARGIN, 85, entry.caption, 17, AMBER, True)
        self.text(111, 85, screen["title"], 27, INK, True)
        self.text(MARGIN, 109, screen["via"], 12, MUTED)
        images = screen["images"]
        if images:
            self.bar(MARGIN, 131, 226, 362, "#ecefe9", 11)
            self.photo(images[0], MARGIN + 9, 140, 208, 344)
            caption = "Project donation address" if screen["id"] == "donate" else "Example data"
            self.text(153, 511, source(images[0]) + "   /   " + caption, 10, MUTED, False, "center")
            extras = sorted({self.lookup[self.photos[key]] for key in images[1:]} - {self.current})
            if extras:
                self.text(55, 532, "More views", 10, AMBER, True)
                for i, page in enumerate(extras):
                    x = 119 + 28 * i
                    self.text(x, 532, page, 10, AMBER, True)
                    self.link(self.pages[page - 1].name, x - 2, 519, 26, 18)
        else:
            self.diagram(screen)
            self.text(153, 510, "Conditional or private step", 10, MUTED, False, "center")
        self.options(screen)
        self.footer()

    def render(self):
        for number, entry in enumerate(self.pages, 1):
            self.current = number
            self.pdf.bookmarkPage(entry.name)
            self.bar(0, 0, WIDTH, HEIGHT, PAPER)
            if entry.name == "cover":
                self.cover()
            elif entry.name == "index":
                self.pdf.addOutlineEntry("Contents", entry.name)
                self.index()
            elif entry.screen:
                self.pdf.addOutlineEntry(entry.caption + "   " + entry.screen["title"], entry.name, level=1)
                self.screen(entry)
            elif entry.photos:
                self.gallery(entry)
            else:
                self.pdf.addOutlineEntry(entry.caption + "   " + entry.group["title"], entry.name, closed=True)
                self.chapter(entry.group)
            self.pdf.showPage()
        self.pdf.save()
        print(f"{len(self.pages)} pages, {len(self.screens)} screens, {len(self.photos)} distinct captures")


if __name__ == "__main__":
    output = Path(sys.argv[1]) if len(sys.argv) > 1 else IOS / "output/pdf/Ibis-Wallet-Storyboard.pdf"
    output.parent.mkdir(parents=True, exist_ok=True)
    Book(output, load_chapters()).render()
    print(output)
