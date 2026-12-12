"use strict";

// Printing always includes the full book, even from a search result or detail.
// Keep the browser version lightweight until a print is requested.
const paper = byId("print-book");
const printButton = byId("print");

function printSheet(screen, first, count, part, total) {
  const image = screen.images[Math.min(part, screen.images.length - 1)];
  const picture = image
    ? '<img src="' + photo(image) + '" alt="' + escapeHTML(screen.title) + '">' : diagram(screen);
  const marker = label(screen) + (total > 1 ? ' · ' + (part + 1) + ' of ' + total : '');
  const rows = screen.options.slice(first, first + count).map(([name, text, next], index) => {
    const target = book.index.get(next);
    const jump = target ? ' <a href="#paper-' + target.id + '">See ' + label(target) + '</a>' : '';
    return '<li><b>' + pad(first + index + 1) + '</b><div><strong>' + escapeHTML(name) +
      '</strong><p>' + escapeHTML(text) + jump + '</p></div></li>';
  }).join("");
  return '<article class="sheet"' + (part ? '' : ' id="paper-' + screen.id + '"') + '>' +
    '<header><span>Ibis Wallet · iOS</span><span>' + escapeHTML(screen.section.title) + ' / ' + marker + '</span></header>' +
    '<h1>' + escapeHTML(screen.title) + '</h1><p>' + escapeHTML(screen.via) + '</p>' +
    '<div class="paper-content"><figure>' + picture + '<figcaption>' + evidence(image) + '</figcaption></figure>' +
    '<section>' + (screen.note && !part ? '<aside>' + escapeHTML(screen.note) + '</aside>' : '') +
    '<ol>' + rows + '</ol></section></div>' +
    '<footer>Demonstration data only. Never pay an address or QR code shown here.</footer></article>';
}

function preparePrint() {
  if (paper.childElementCount) return;
  paper.innerHTML = book.screens.map(screen => {
    const total = Math.ceil(screen.options.length / 8);
    const count = Math.ceil(screen.options.length / total);
    return Array.from({ length: total }, (_, part) =>
      printSheet(screen, part * count, count, part, total)).join("");
  }).join("");
}

function imageReady(image) {
  if (image.complete) return Promise.resolve();
  return new Promise(resolve => {
    image.addEventListener("load", resolve, { once: true });
    image.addEventListener("error", resolve, { once: true });
  });
}

window.addEventListener("beforeprint", preparePrint);
printButton.addEventListener("click", async () => {
  printButton.disabled = true;
  try {
    preparePrint();
    const images = Array.from(paper.querySelectorAll("img"), imageReady);
    await Promise.all([document.fonts.ready, ...images]);
    window.print();
  } finally {
    printButton.disabled = false;
  }
});
