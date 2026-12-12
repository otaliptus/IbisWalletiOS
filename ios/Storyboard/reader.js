"use strict";

const byId = id => document.getElementById(id);
const main = byId("content");
const search = byId("query");
const zoom = byId("zoom");
const help = byId("guide-dialog");
const mobile = window.matchMedia("(max-width: 880px)");
const pad = n => String(n).padStart(2, "0");
const label = screen => pad(screen.section.number) + "." + pad(screen.position + 1);
const url = screen => "#screen/" + screen.id;
const symbol = (name, more = "") => '<svg class="' + more + '" aria-hidden="true"><use href="#' + name + '"/></svg>';
const photo = key => "images/" + key + ".png";
const escapeHTML = text => String(text).replace(/[&<>"']/g, char => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
})[char]);

let active, frameIndex = 0;
let returnTo = "#all";
const savedPositions = new Map();
let currentHash = "";
const totalOptions = book.screens.reduce((count, item) => count + item.options.length, 0);

function renderMenu(selected) {
  const link = (href, icon, name, count, current) =>
    '<a href="' + href + '"' + (current ? ' aria-current="page"' : "") + '>' +
    '<span class="index">' + icon + '</span><span>' + escapeHTML(name) + '</span>' +
    '<span class="count">' + count + '</span></a>';
  byId("chapters").innerHTML =
    link("#all", symbol("grid"), "All screens", book.screens.length, !selected) +
    '<div class="nav-caption">Chapters</div>' +
    book.chapters.map(group => link("#chapter/" + group.id, pad(group.number), group.title, group.screens.length, group === selected)).join("");
  const focus = byId("chapters").querySelector('[aria-current]');
  if (focus) {
    const nav = byId("chapters");
    if (focus.offsetTop < nav.scrollTop || focus.offsetTop + focus.offsetHeight > nav.scrollTop + nav.clientHeight) {
      nav.scrollTop = focus.offsetTop - nav.clientHeight / 3;
    }
  }
}

function openMenu(open) {
  document.body.classList.toggle("menu-visible", open);
  byId("shade").hidden = !open;
  byId("menu").setAttribute("aria-expanded", String(open));
  byId("workspace").inert = open;
  byId("sidebar").inert = mobile.matches && !open;
  if (open) byId("chapters").querySelector('[aria-current]').focus();
}

function hero() {
  return '<div class="masthead">' +
    '<div class="cover-art"><div class="sun"></div><img src="assets/ibis_flying.png" alt=""></div>' +
    '<div class="eyebrow"><span class="dot"></span> iOS storyboard</div>' +
    '<h1>Ibis Wallet</h1>' +
    '<p class="intro">Explore a wallet flow or find a specific control.</p>' +
    '<div class="stats"><b>' + book.chapters.length + '</b> chapters <i></i><b>' + book.screens.length +
    '</b> screens <i></i><b>' + totalOptions + '</b> options</div></div>';
}

// A diagram always carries its own label, even outside the screen notes.
function diagram(screen) {
  return '<div class="diagram" aria-hidden="true"><small>Flow diagram</small><strong>' +
    escapeHTML(screen.title) + '</strong>' + screen.options.slice(0, 5).map(([name], i) =>
      '<span><em>' + (i + 1) + '</em>' + escapeHTML(name) + '</span>').join("") +
    (screen.options.length > 5 ? '<small>+' + (screen.options.length - 5) + ' more</small>' : "") + '</div>';
}

function tile(screen) {
  const [first] = screen.images;
  const stack = screen.images.length > 1
    ? '<span class="stack">' + symbol("stack") + screen.images.length + '</span>' : "";
  const picture = first
    ? '<img class="phone" loading="lazy" decoding="async" src="' + photo(first) + '" alt="">' : diagram(screen);
  return '<a class="tile" href="' + url(screen) + '">' +
    '<div class="stage"><span class="sequence">' + label(screen) + '</span>' + stack + picture + '</div>' +
    '<div class="caption"><div><h3>' + escapeHTML(screen.title) + '</h3>' +
    '<span>' + screen.options.length + ' options · ' + evidence(first) + '</span></div>' + symbol("arrow") + '</div></a>';
}

function sectionHeader(group, single) {
  const tag = single ? "h1" : "h2";
  return '<div class="section-header"><div><div class="eyebrow">Chapter ' + pad(group.number) +
    '</div><' + tag + '>' + escapeHTML(group.title) + '</' + tag + '><p>' + escapeHTML(group.intro) +
    '</p></div><a class="action" href="' + url(group.screens[0]) + '">Walk through ' + symbol("arrow") + '</a></div>';
}

function overview(group) {
  const sections = group ? [group] : book.chapters;
  main.innerHTML = (group ? '<a class="back" href="#all">' + symbol("arrow", "reverse") +
    ' All screens</a>' : hero()) + sections.map(section =>
      '<section class="chapter">' + sectionHeader(section, Boolean(group)) +
      '<div class="tiles">' + section.screens.map(tile).join("") + '</div></section>').join("") +
    '<footer>For reference only. Never pay an address or QR code shown here.</footer>';
}

function results(query) {
  const matches = findScreens(query);
  const title = matches.length + (matches.length === 1 ? " screen" : " screens") + " found";
  byId("announce").textContent = title;
  main.innerHTML = '<div class="results"><div class="eyebrow">Search all chapters</div><h1>' + title +
    '</h1><a class="back" href="#all">Clear search ' + symbol("close") + '</a>' +
    (matches.length === 0 ? '<p>Try a screen name, a payment method or a control such as “Coin control”.</p>' :
      matches.map(({ screen, index }) => {
        const match = screen.options[index];
        return '<a class="result" href="' + url(screen) + '"><span class="sequence">' + label(screen) +
          '</span><div><span class="result-section">' + escapeHTML(screen.section.title) + '</span><h2>' +
          escapeHTML(screen.title) + '</h2><p>' + (match ? '<b>' + escapeHTML(match[0]) + '</b> · ' +
          escapeHTML(match[1]) : escapeHTML(screen.via)) + '</p></div>' + symbol("arrow") + '</a>';
      }).join("")) + '</div>';
}

function options(screen, list = screen.options) {
  return '<ol class="options">' + list.map(([name, text, next]) => {
    const destination = book.index.get(next);
    return '<li><div><strong>' + escapeHTML(name) + '</strong><p>' + escapeHTML(text) + '</p>' +
      (destination ? '<a href="' + url(destination) + '">' + escapeHTML(destination.title) + symbol("arrow") +
        '<span class="print-number"> ' + label(destination) + '</span></a>' : "") + '</div></li>';
  }).join("") + '</ol>';
}

function adjacent(direction) {
  const target = book.screens[active.number - 1 + direction];
  const title = direction === -1 ? "Previous" : "Next";
  if (!target) return '<span></span>';
  const content = direction === -1 ? symbol("arrow", "reverse") + title : title + symbol("arrow");
  return '<a class="step" title="' + escapeHTML(target.title) + '" href="' + url(target) + '">' + content + '</a>';
}

function frameControls() {
  const count = active.images.length;
  if (count < 2) return "";
  return '<div class="frame-controls"><button data-frame="-1" aria-label="Previous image">' +
    symbol("chevron", "reverse") + '</button><span aria-live="polite">' + (frameIndex + 1) + " / " + count +
    '</span><button data-frame="1" aria-label="Next image">' + symbol("chevron") + '</button></div>';
}

function frame() {
  const key = active.images[frameIndex];
  const source = key ? '<button id="enlarge" aria-label="Enlarge ' + escapeHTML(active.title) +
    ' image"><img src="' + photo(key) + '" alt="' + escapeHTML(active.title) + ', image ' +
    (frameIndex + 1) + '">' + symbol("expand") + '</button>' : diagram(active);
  const caption = !key ? "See the options for details"
    : active.id === "donate" ? "Project donation address" : "Demonstration data";
  byId("figure").innerHTML = '<div class="frame-stage">' + source + '</div>' + frameControls() +
    '<figcaption>' + evidence(key) + ' · ' + caption + '</figcaption>';
  if (zoom.open) zoomImage();
}

function zoomImage() {
  const key = active.images[frameIndex];
  zoom.innerHTML = '<div class="zoom-bar"><strong>' + escapeHTML(active.title) + '</strong>' + frameControls() +
    '<form method="dialog"><button class="icon-button" aria-label="Close image">' + symbol("close") + '</button></form></div>' +
    '<div class="zoom-scroll"><img src="' + photo(key) + '" alt="' + escapeHTML(active.title) + '"></div>';
}

function sourceNames(screen) {
  const names = items => items.map(item => "<code>" + escapeHTML(item) + "</code>").join(", ");
  const routeNames = screen.android?.map(name => "Screen." + name);
  return '<details class="source"><summary>Find in source</summary>' +
    '<p><strong>SwiftUI</strong> ' + names(screen.views) + '</p>' +
    (routeNames ? '<p><strong>Android</strong> ' + names(routeNames) + '</p>' : "") + '</details>';
}

function detail(screen) {
  const backLabel = returnTo.startsWith("#find/") ? "Results" : returnTo === "#all" ? "All screens" : "Chapter";
  const group = screen.section;
  main.innerHTML = '<div class="detail-tools"><a href="' + escapeHTML(returnTo) + '" class="back">' +
    symbol("arrow", "reverse") + backLabel + '</a><div>' + adjacent(-1) + '<span>' +
    label(screen) + '</span>' + adjacent(1) + '</div></div>' +
    '<article class="detail"><figure id="figure"></figure><section><a class="eyebrow" href="#chapter/' +
    group.id + '">' + pad(group.number) + ' · ' + escapeHTML(group.title) + '</a><h1>' +
    escapeHTML(screen.title) + '</h1><p class="via">' + escapeHTML(screen.via) + '</p>' +
    (screen.note ? '<aside class="notice">' + symbol("info-icon") + '<span>' + escapeHTML(screen.note) + '</span></aside>' : "") +
    '<h2 class="eyebrow options-title">Options and outcomes</h2>' + options(screen) + sourceNames(screen) +
    '<div class="end-nav">' + adjacent(-1) + adjacent(1) + '</div></section></article>';
  frame();
}

function render() {
  const hash = location.hash || "#all";
  if (hash === "#content") { main.focus(); return; }
  if (currentHash && currentHash !== hash) savedPositions.set(currentHash, window.scrollY);
  if (help.open) help.close();
  if (zoom.open) zoom.close();
  openMenu(false);
  const [, kind, id] = /^#(screen|chapter|find)\/(.*)$/.exec(hash) || [];
  const screen = kind === "screen" ? book.index.get(id) : null;
  let query = "";
  if (kind === "find") {
    try { query = decodeURIComponent(id); } catch { query = id; }
  }
  if (screen && !active) returnTo = currentHash || "#chapter/" + screen.section.id;
  const group = screen?.section ?? (kind === "chapter" ? book.chapters.find(section => section.id === id) : null);
  active = screen;
  currentHash = hash;
  frameIndex = 0;
  if (search.value.trim() !== query) search.value = query;
  renderMenu(group);
  if (active) detail(active);
  else if (query) results(query);
  else overview(group);
  if (!query) byId("announce").textContent = "";
  document.title = (screen?.title || group?.title || (query ? "Search" : "Storyboard")) + " · Ibis Wallet";
  if (document.activeElement !== search) main.focus({ preventScroll: true });
  window.scrollTo(0, screen ? 0 : savedPositions.get(hash) || 0);
}

function changeFrame(offset) {
  const inDialog = zoom.open;
  const buttons = inDialog ? zoom : byId("figure");
  const count = active.images.length;
  frameIndex = (frameIndex + offset + count) % count;
  frame();
  buttons.querySelector('[data-frame="' + offset + '"]')?.focus({ preventScroll: true });
}

function updateQuery() {
  const value = search.value.trim();
  const hash = value ? "#find/" + encodeURIComponent(value) : "#all";
  if (!currentHash.startsWith("#find/") && value) history.pushState(null, "", hash);
  else history.replaceState(null, "", hash);
  savedPositions.delete(hash);
  render();
}

document.addEventListener("click", event => {
  const target = event.target.closest("a, button");
  if (!target) return;
  if (target.dataset.frame) changeFrame(Number(target.dataset.frame));
  if (target.id === "enlarge") { zoomImage(); zoom.showModal(); }
  if (target.id === "guide") { openMenu(false); help.showModal(); }
  if (target.id === "menu") openMenu(true);
  if (target.id === "shade") { openMenu(false); byId("menu").focus(); }
  if (target.hash === currentHash) { openMenu(false); main.focus(); window.scrollTo(0, 0); }
});

document.addEventListener("keydown", event => {
  if (event.metaKey || event.ctrlKey || event.altKey || event.isComposing || help.open) return;
  const direction = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
  if (zoom.open) {
    if (direction && active.images.length > 1) {
      event.preventDefault();
      changeFrame(direction);
    }
    return;
  }
  if (document.body.classList.contains("menu-visible")) {
    if (event.key === "Escape") { openMenu(false); byId("menu").focus(); }
    return;
  }
  if (event.target === search) {
    if (event.key === "Escape") {
      event.preventDefault();
      search.value = "";
      search.blur();
      updateQuery();
    }
    if (event.key === "Enter") {
      const first = main.querySelector(".result");
      if (first) {
        event.preventDefault();
        search.blur();
        first.click();
      }
    }
    return;
  }
  if (event.key === "/") { event.preventDefault(); search.focus(); search.select(); }
  if (event.key === "Escape") location.hash = active ? returnTo : "#all";
  if (active && direction) {
    const target = book.screens[active.number - 1 + direction];
    if (target) location.hash = url(target);
  }
});

search.addEventListener("input", updateQuery);
window.addEventListener("hashchange", render);
mobile.addEventListener("change", () => openMenu(false));
history.scrollRestoration = "manual";
render();
