// Write the slides that the runner asks for, and the query of the page.
var out = document.createElement("pre");
out.id = "deck-probe";
out.textContent = window.DECK_PROBE_SLIDES.concat(location.search, window.innerWidth).join(" ");
document.body.appendChild(out);
