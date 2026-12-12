"use strict";

// Each chapter follows the same order as the wallet. A third entry on an
// option points to another screen, including across chapters.
const book = { chapters: [], screens: [], index: new Map() };

function chapter(section) {
  section.number = book.chapters.length + 1;
  book.chapters.push(section);
  section.screens.forEach((screen, position) => {
    if (book.index.has(screen.id)) throw new Error("Duplicate screen " + screen.id);
    screen.section = section;
    screen.position = position;
    screen.number = book.screens.length + 1;
    screen.images ??= [];
    screen.views ??= [];
    book.screens.push(screen);
    book.index.set(screen.id, screen);
  });
}

function evidence(frame) {
  if (!frame) return "Flow diagram";
  return frame.startsWith("test-") ? "UI test" : "SwiftUI preview";
}

function normalize(text) {
  return text.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "").replace(/[^\p{L}\d]+/gu, " ").trim();
}

function findScreens(query) {
  const sourceName = query.trim().toLowerCase();
  const sourceResults = [];
  if (sourceName.startsWith("screen.") || sourceName.includes("_")) {
    const route = name => sourceName.startsWith("screen.") ? "screen." + name.toLowerCase() : androidRoute(name);
    const allNames = Object.keys(androidScreens);
    const exact = allNames.find(name => route(name) === sourceName);
    const names = exact ? [exact] : allNames.filter(name => route(name).startsWith(sourceName));
    const ids = new Set(names.flatMap(name => androidScreens[name]));
    for (const id of ids) sourceResults.push(book.index.get(id));
  } else {
    for (const screen of book.screens) {
      if (screen.views.some(name => name.toLowerCase() === sourceName)) sourceResults.push(screen);
    }
  }
  if (sourceResults.length) return sourceResults.map(screen => ({ screen, rank: 0, index: -1 }));

  const words = normalize(query).split(" ").filter(Boolean);
  return book.screens.flatMap(screen => {
    const title = normalize(screen.title);
    const optionText = screen.options.map(([label, detail]) => normalize(label + " " + detail));
    const text = [title, ...optionText, normalize([screen.section.title, screen.via, screen.note, screen.tags].join(" "))].join(" ");
    if (!words.every(word => text.includes(word))) return [];

    const index = optionText.findIndex(option => words.every(word => option.includes(word)));
    const rank = words.every(word => title.includes(word)) ? 0 : index >= 0 ? 1 : 2;
    return [{ screen, rank, index }];
  }).sort((a, b) => a.rank - b.rank);
}
